#!/usr/bin/env ruby
# MCP server — semantyczne przeszukiwanie kodu projektu
# Uruchamiany per-projekt via .claude/settings.local.json

require "bundler/setup"
require "json"
require "pg"
require "net/http"
require "uri"
require "digest"

PROJECT_PATH = ENV.fetch("PROJECT_PATH") { abort "Brak PROJECT_PATH" }
PG_SCHEMA    = "proj_" + Digest::SHA256.hexdigest(PROJECT_PATH)[0..15]
OLLAMA_URL   = ENV.fetch("OLLAMA_URL", "http://localhost:11434")
EMBED_MODEL  = ENV.fetch("EMBED_MODEL", "nomic-embed-text")
EMBED_DIM    = 768

$stderr.puts "[codebase-rag] start: #{PROJECT_PATH} schema=#{PG_SCHEMA}"

def db
  @db ||= PG.connect(
    host: ENV.fetch("PG_HOST", "localhost"),
    port: ENV.fetch("PG_PORT", "5432").to_i,
    dbname: ENV.fetch("PG_DBNAME", "claude_rag"),
    user: ENV["PG_USER"],
    password: ENV["PG_PASSWORD"]
  )
end

def embed(text)
  uri = URI("#{OLLAMA_URL}/api/embeddings")
  body = JSON.generate(model: EMBED_MODEL, prompt: text.slice(0, 4096))
  resp = Net::HTTP.post(uri, body, "Content-Type" => "application/json")
  JSON.parse(resp.body)["embedding"]
end

# ── Narzędzia ────────────────────────────────────────────────────────────────

def semantic_search(query, limit: 5)
  vec = embed(query)
  return "Błąd: nie udało się wygenerować embeddingu" unless vec

  vec_str = "[#{vec.join(",")}]"
  rows = db.exec_params(
    "SELECT file_path, start_line, end_line, content,
            1 - (embedding <=> $1::vector) AS similarity
     FROM #{PG_SCHEMA}.code_chunks
     ORDER BY embedding <=> $1::vector
     LIMIT $2",
    [vec_str, limit]
  )

  if rows.ntuples.zero?
    return "Brak wyników. Uruchom /index-codebase aby zaindeksować projekt."
  end

  rows.map do |r|
    sim = r["similarity"].to_f.round(3)
    "### #{r["file_path"]}:#{r["start_line"]}-#{r["end_line"]} (#{sim})\n```\n#{r["content"].strip}\n```"
  end.join("\n\n")
end

def schema_info(table_name)
  schema_rb = File.join(PROJECT_PATH, "db", "schema.rb")
  return "Brak pliku db/schema.rb" unless File.exist?(schema_rb)

  content = File.read(schema_rb)
  # Wyciągnij blok create_table "table_name" ... end
  pattern = /create_table\s+"#{Regexp.escape(table_name)}".*?^  end/m
  match = content.match(pattern)
  return "Tabela '#{table_name}' nie znaleziona w schema.rb" unless match

  match[0]
end

def routes_search(pattern)
  routes_files = Dir.glob(File.join(PROJECT_PATH, "config", "routes", "**", "*.rb")) +
                 [File.join(PROJECT_PATH, "config", "routes.rb")]
  results = []

  routes_files.each do |f|
    next unless File.exist?(f)
    File.readlines(f).each_with_index do |line, i|
      next unless line.match?(/#{pattern}/i)
      results << "#{f.sub(PROJECT_PATH + "/", "")}:#{i + 1}: #{line.rstrip}"
    end
  end

  results.empty? ? "Brak wyników dla '#{pattern}'" : results.join("\n")
end

def file_symbols(file_path)
  full_path = File.join(PROJECT_PATH, file_path)
  full_path = file_path if File.exist?(file_path) && !File.exist?(full_path)
  return "Plik nie istnieje: #{file_path}" unless File.exist?(full_path)

  symbols = []
  File.readlines(full_path).each_with_index do |line, i|
    case line
    when /^\s*(class|module)\s+(\S+)/
      symbols << "#{i + 1}: #{$1} #{$2}"
    when /^\s*def\s+(self\.)?(\w+[?!]?)/
      symbols << "#{i + 1}: def #{$1}#{$2}"
    when /^\s*(scope|has_many|has_one|belongs_to|has_and_belongs_to_many|validates|before_|after_|around_)\s*[:\(](\w+)/
      symbols << "#{i + 1}: #{$1} :#{$2}"
    end
  end

  symbols.empty? ? "Brak symboli" : symbols.join("\n")
end

def grep_search(query, path_pattern: nil, context_lines: 5)
  dir = path_pattern ? File.join(PROJECT_PATH, path_pattern) : PROJECT_PATH
  results = []
  pattern = /#{query}/i

  search_files = Dir.glob(File.join(PROJECT_PATH, "**", "*.{rb,erb,js,ts,yml,md}"))
                    .reject { |f| f.match?(%r{/(node_modules|tmp|log|vendor|\.git)/}) }

  search_files.select! { |f| f.match?(/#{path_pattern}/i) } if path_pattern

  search_files.each do |f|
    lines = File.readlines(f)
    lines.each_with_index do |line, i|
      next unless line.match?(pattern)
      start_l = [0, i - context_lines].max
      end_l   = [lines.size - 1, i + context_lines].min
      snippet = lines[start_l..end_l].each_with_index
                  .map { |l, j| "#{start_l + j + 1}#{(start_l + j) == i ? ' >>>' : '    '} #{l.rstrip}" }
                  .join("\n")
      results << "### #{f.sub(PROJECT_PATH + "/", "")}:#{i + 1}\n#{snippet}"
      break if results.size >= 10
    end
    break if results.size >= 10
  end

  results.empty? ? "Brak wyników" : results.join("\n\n---\n\n")
end

# ── Definicje narzędzi MCP ────────────────────────────────────────────────────

TOOLS = [
  {
    name: "semantic_search",
    description: "Semantyczne wyszukiwanie kodu po znaczeniu (np. 'logika tworzenia faktury', 'obsługa split payment'). Używaj jako PIERWSZE narzędzie do szukania kodu.",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "Zapytanie po polsku lub angielsku" },
        limit: { type: "integer", description: "Liczba wyników (domyślnie 5)", default: 5 }
      },
      required: ["query"]
    }
  },
  {
    name: "schema_info",
    description: "Zwraca definicję tabeli z db/schema.rb. Używaj zamiast czytania całego schema.rb.",
    inputSchema: {
      type: "object",
      properties: {
        table_name: { type: "string", description: "Nazwa tabeli (np. 'invoices', 'users')" }
      },
      required: ["table_name"]
    }
  },
  {
    name: "routes_search",
    description: "Szuka tras (routes) po wzorcu. Używaj zamiast grep na routes.rb.",
    inputSchema: {
      type: "object",
      properties: {
        pattern: { type: "string", description: "Wzorzec (np. 'invoices', 'api/v2')" }
      },
      required: ["pattern"]
    }
  },
  {
    name: "file_symbols",
    description: "Lista klas, metod i asocjacji w pliku Ruby. Używaj zamiast czytania całego pliku.",
    inputSchema: {
      type: "object",
      properties: {
        file_path: { type: "string", description: "Ścieżka względem root projektu (np. 'app/models/invoice.rb')" }
      },
      required: ["file_path"]
    }
  },
  {
    name: "grep_search",
    description: "Szuka wzorca w plikach projektu z kontekstem (lepsze niż Grep dla złożonych zapytań).",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "Wzorzec (regex)" },
        path_pattern: { type: "string", description: "Ogranicz do plików pasujących do wzorca (opcjonalne)" },
        context_lines: { type: "integer", description: "Linii kontekstu (domyślnie 5)", default: 5 }
      },
      required: ["query"]
    }
  }
].freeze

# ── JSON-RPC MCP protocol ─────────────────────────────────────────────────────

def handle(req)
  method = req["method"]
  id     = req["id"]

  case method
  when "initialize"
    {
      jsonrpc: "2.0", id: id,
      result: {
        protocolVersion: "2024-11-05",
        capabilities: { tools: {} },
        serverInfo: { name: "codebase-rag", version: "1.0" }
      }
    }
  when "notifications/initialized"
    nil
  when "tools/list"
    { jsonrpc: "2.0", id: id, result: { tools: TOOLS } }
  when "tools/call"
    name = req.dig("params", "name")
    args = req.dig("params", "arguments") || {}

    text = case name
           when "semantic_search"
             semantic_search(args["query"], limit: (args["limit"] || 5).to_i)
           when "schema_info"
             schema_info(args["table_name"])
           when "routes_search"
             routes_search(args["pattern"])
           when "file_symbols"
             file_symbols(args["file_path"])
           when "grep_search"
             grep_search(args["query"],
                         path_pattern: args["path_pattern"],
                         context_lines: (args["context_lines"] || 5).to_i)
           else
             "Nieznane narzędzie: #{name}"
           end

    { jsonrpc: "2.0", id: id, result: { content: [{ type: "text", text: text.to_s }] } }
  else
    return nil unless id
    { jsonrpc: "2.0", id: id, error: { code: -32_601, message: "Method not found: #{method}" } }
  end
end

$stdin.each_line do |line|
  line = line.strip
  next if line.empty?

  begin
    req  = JSON.parse(line)
    resp = handle(req)
    next unless resp

    $stdout.puts(JSON.generate(resp))
    $stdout.flush
  rescue => e
    $stderr.puts "[codebase-rag] błąd: #{e.class}: #{e.message}"
    $stderr.puts e.backtrace.first(3).join("\n")
  end
end
