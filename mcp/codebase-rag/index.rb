#!/usr/bin/env ruby
# Indeksuje projekt do pgvector.
# Użycie: ruby index.rb [--force] [ścieżka_projektu]
# --force  pełne reindeksowanie (ignoruje mtime)

require "bundler/setup"
require "json"
require "pg"
require "net/http"
require "uri"
require "digest"

PROJECT_PATH = ARGV.reject { |a| a.start_with?("-") }.first ||
               ENV["PROJECT_PATH"] ||
               Dir.pwd
FORCE        = ARGV.include?("--force")
PG_SCHEMA    = "proj_" + Digest::SHA256.hexdigest(PROJECT_PATH)[0..15]
OLLAMA_URL   = ENV.fetch("OLLAMA_URL", "http://localhost:11434")
EMBED_MODEL  = ENV.fetch("EMBED_MODEL", "nomic-embed-text")
EMBED_DIM    = 768

SKIP_DIRS    = %w[node_modules tmp log vendor .git public/assets coverage].freeze
INDEX_EXTS   = %w[.rb .erb .js .ts .jsx .tsx .yml .yaml .md .haml .slim].freeze
MAX_CHUNK    = 120  # linii w jednym chunku
OVERLAP      = 10   # linie nakładania między chunkami

puts "=== Codebase RAG Indexer ==="
puts "Projekt:  #{PROJECT_PATH}"
puts "Schema:   #{PG_SCHEMA}"
puts "Tryb:     #{FORCE ? "pełne reindeksowanie" : "inkrementalny"}"
puts

def db
  @db ||= PG.connect(
    host: ENV.fetch("PG_HOST", "localhost"),
    port: ENV.fetch("PG_PORT", "5432").to_i,
    dbname: ENV.fetch("PG_DBNAME", "claude_rag"),
    user: ENV["PG_USER"],
    password: ENV["PG_PASSWORD"]
  )
end

def setup_schema!
  db.exec(<<~SQL)
    CREATE SCHEMA IF NOT EXISTS #{PG_SCHEMA};
    CREATE TABLE IF NOT EXISTS #{PG_SCHEMA}.code_chunks (
      id          SERIAL PRIMARY KEY,
      file_path   TEXT NOT NULL,
      start_line  INTEGER,
      end_line    INTEGER,
      content     TEXT NOT NULL,
      file_mtime  BIGINT,
      embedding   vector(#{EMBED_DIM})
    );
    CREATE TABLE IF NOT EXISTS #{PG_SCHEMA}.indexed_files (
      file_path  TEXT PRIMARY KEY,
      mtime      BIGINT NOT NULL,
      indexed_at TIMESTAMP DEFAULT NOW()
    );
    CREATE TABLE IF NOT EXISTS #{PG_SCHEMA}.meta (
      key   TEXT PRIMARY KEY,
      value TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS code_chunks_emb_idx
      ON #{PG_SCHEMA}.code_chunks
      USING ivfflat (embedding vector_cosine_ops)
      WITH (lists = 100);
  SQL
  puts "Schema #{PG_SCHEMA} gotowy."
end

def embed(text)
  uri  = URI("#{OLLAMA_URL}/api/embeddings")
  body = JSON.generate(model: EMBED_MODEL, prompt: text.slice(0, 4096))
  resp = Net::HTTP.post(uri, body, "Content-Type" => "application/json")
  JSON.parse(resp.body)["embedding"]
rescue => e
  $stderr.puts "  ! Błąd embedingu: #{e.message}"
  nil
end

def file_mtime(path)
  File.mtime(path).to_i
rescue
  0
end

def indexed_mtime(file_path)
  r = db.exec_params(
    "SELECT mtime FROM #{PG_SCHEMA}.indexed_files WHERE file_path = $1",
    [file_path]
  )
  r.ntuples > 0 ? r[0]["mtime"].to_i : nil
end

def mark_indexed(file_path, mtime)
  db.exec_params(
    "INSERT INTO #{PG_SCHEMA}.indexed_files (file_path, mtime)
     VALUES ($1, $2)
     ON CONFLICT (file_path) DO UPDATE SET mtime = $2, indexed_at = NOW()",
    [file_path, mtime]
  )
end

def delete_file_chunks(file_path)
  db.exec_params("DELETE FROM #{PG_SCHEMA}.code_chunks WHERE file_path = $1", [file_path])
end

def git_head
  `git -C #{PROJECT_PATH} rev-parse HEAD 2>/dev/null`.strip
rescue
  nil
end

def saved_head
  r = db.exec("SELECT value FROM #{PG_SCHEMA}.meta WHERE key = 'git_head'")
  r.ntuples > 0 ? r[0]["value"] : nil
end

def save_head(sha)
  db.exec_params(
    "INSERT INTO #{PG_SCHEMA}.meta (key, value) VALUES ('git_head', $1)
     ON CONFLICT (key) DO UPDATE SET value = $1",
    [sha]
  )
end

# Usuń z indeksu pliki których już nie ma na dysku
def cleanup_stale_files!(current_files_set)
  indexed = db.exec("SELECT file_path FROM #{PG_SCHEMA}.indexed_files").map { |r| r["file_path"] }
  stale   = indexed.reject { |f| current_files_set.include?(f) }
  return if stale.empty?

  puts "\nUsuwam #{stale.size} nieaktualnych plików z indeksu..."
  stale.each do |rel_path|
    delete_file_chunks(rel_path)
    db.exec_params("DELETE FROM #{PG_SCHEMA}.indexed_files WHERE file_path = $1", [rel_path])
  end
end

# ── Chunking ──────────────────────────────────────────────────────────────────

# Dla plików Ruby: chunk po granicach klas/metod
def chunk_ruby(lines)
  chunks = []
  current = []
  current_start = 1
  indent_stack = []

  lines.each_with_index do |line, i|
    lineno = i + 1
    current << line

    # Wykryj granicę: def/class/module na poziomie 0-1 indent
    is_boundary = line.match?(/^\s{0,4}(def |class |module |describe |context |shared_examples)/) ||
                  line.match?(/^\s{0,2}end\s*$/)

    if is_boundary && current.size >= 15
      chunks << { content: current.join, start: current_start, end: lineno }
      current_start = [lineno - OVERLAP, lineno].max + 1
      current = lines[[lineno - OVERLAP, 0].max...lineno].dup
    elsif current.size >= MAX_CHUNK
      chunks << { content: current.join, start: current_start, end: lineno }
      current_start = [lineno - OVERLAP, lineno].max + 1
      current = lines[[lineno - OVERLAP, 0].max...lineno].dup
    end
  end

  chunks << { content: current.join, start: current_start, end: lines.size } unless current.empty?
  chunks
end

# Dla pozostałych plików: chunk po rozmiarze z nakładaniem
def chunk_generic(lines)
  chunks = []
  i = 0
  while i < lines.size
    chunk_lines = lines[i, MAX_CHUNK]
    chunks << { content: chunk_lines.join, start: i + 1, end: i + chunk_lines.size }
    i += MAX_CHUNK - OVERLAP
  end
  chunks
end

def chunks_for(file_path, lines)
  case File.extname(file_path)
  when ".rb" then chunk_ruby(lines)
  else            chunk_generic(lines)
  end
end

# ── Indeksowanie ──────────────────────────────────────────────────────────────

def index_file(abs_path)
  rel_path = abs_path.sub(PROJECT_PATH.chomp("/") + "/", "")
  mtime    = file_mtime(abs_path)
  cached   = indexed_mtime(rel_path)

  if !FORCE && !$FORCE_REINDEX && cached == mtime
    print "."
    return :skipped
  end

  lines  = File.readlines(abs_path, encoding: "utf-8:utf-8", invalid: :replace)
  chunks = chunks_for(rel_path, lines)

  delete_file_chunks(rel_path)

  chunks.each do |chunk|
    vec = embed(chunk[:content])
    next unless vec

    vec_str = "[#{vec.join(",")}]"
    db.exec_params(
      "INSERT INTO #{PG_SCHEMA}.code_chunks
         (file_path, start_line, end_line, content, file_mtime, embedding)
       VALUES ($1, $2, $3, $4, $5, $6::vector)",
      [rel_path, chunk[:start], chunk[:end], chunk[:content], mtime, vec_str]
    )
  end

  mark_indexed(rel_path, mtime)
  print "+"
  :indexed
rescue => e
  print "E"
  $stderr.puts "\n  ! #{rel_path}: #{e.message}"
  :error
end

def all_files
  Dir.glob(File.join(PROJECT_PATH, "**", "*"))
     .select { |f| File.file?(f) }
     .reject { |f| SKIP_DIRS.any? { |d| f.include?("/#{d}/") } }
     .select { |f| INDEX_EXTS.include?(File.extname(f)) }
end

# ── Main ──────────────────────────────────────────────────────────────────────

setup_schema!

# Zapisz ścieżkę projektu w meta — używana przez cleanup.rb do wykrywania sierot
db.exec_params(
  "INSERT INTO #{PG_SCHEMA}.meta (key, value) VALUES ('project_path', $1)
   ON CONFLICT (key) DO UPDATE SET value = $1",
  [PROJECT_PATH]
)

# Wykryj zmianę brancha — jeśli HEAD się zmienił, wymuś pełne reindeksowanie
current_head = git_head
if current_head && !FORCE
  old_head = saved_head
  if old_head && old_head != current_head
    puts "Wykryto zmianę brancha (#{old_head[0..7]} → #{current_head[0..7]}) — pełne reindeksowanie."
    $FORCE_REINDEX = true
  end
end

files     = all_files
files_set = files.map { |f| f.sub(PROJECT_PATH.chomp("/") + "/", "") }.to_set

# Usuń pliki których już nie ma (np. usunięte na nowym branchu)
cleanup_stale_files!(files_set)

puts "Znaleziono #{files.size} plików do sprawdzenia."
puts "(+ = zaindeksowano, . = pominięto, E = błąd)\n"

stats = Hash.new(0)
files.each { |f| stats[index_file(f)] += 1 }

puts "\n"
puts "Gotowe! Zaindeksowano: #{stats[:indexed]}, pominięto: #{stats[:skipped]}, błędy: #{stats[:error]}"

total = db.exec("SELECT COUNT(*) FROM #{PG_SCHEMA}.code_chunks")[0]["count"]
puts "Łącznie chunków w bazie: #{total}"

save_head(current_head) if current_head
