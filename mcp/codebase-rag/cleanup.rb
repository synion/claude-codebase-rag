#!/usr/bin/env ruby
# Usuwa osieroconye schematy z bazy claude_rag.
# Schemat jest "osierocony" jeśli:
#   - ma zapisany project_path w meta
#   - ten katalog już nie istnieje na dysku
#
# Użycie: ruby cleanup.rb [--dry-run] [--verbose]

require "bundler/setup"
require "pg"

DRY_RUN = ARGV.include?("--dry-run")
VERBOSE = ARGV.include?("--verbose") || ARGV.include?("-v")

LOCK_TIMEOUT    = "3s"   # max czas czekania na locka przed DROP SCHEMA
IDLE_TIMEOUT    = 300    # sekundy — połączenia idle dłużej niż to będą terminowane
ACTIVE_SKIP_AGE = 30     # sekundy — pomijamy schemat jeśli ma aktywne query < N s

def log(msg)
  puts "[#{Time.now.strftime("%H:%M:%S")}] #{msg}"
end

def verbose(msg)
  puts "  #{msg}" if VERBOSE
end

def db
  @db ||= PG.connect(
    host:     ENV.fetch("PG_HOST", "localhost"),
    port:     ENV.fetch("PG_PORT", "5432").to_i,
    dbname:   ENV.fetch("PG_DBNAME", "claude_rag"),
    user:     ENV["PG_USER"],
    password: ENV["PG_PASSWORD"]
  )
end

# Zwraca { schema_name => project_path } dla wszystkich proj_* schematów
def orphan_candidates
  schemas = db.exec(<<~SQL).map { |r| r["schema_name"] }
    SELECT schema_name FROM information_schema.schemata
    WHERE schema_name LIKE 'proj_%'
    ORDER BY schema_name
  SQL

  result = {}
  schemas.each do |schema|
    row = db.exec_params(
      "SELECT value FROM #{schema}.meta WHERE key = 'project_path'",
    ).first rescue nil

    unless row
      verbose "#{schema}: brak project_path w meta — pomijam (nie wiem czy sierota)"
      next
    end

    path = row["value"]
    unless File.directory?(path)
      result[schema] = path
    else
      verbose "#{schema}: #{path} — istnieje, pomijam"
    end
  end

  result
end

# Sprawdza czy schemat ma aktywne (nie-idle) zapytania krócej niż ACTIVE_SKIP_AGE sekund
def has_active_queries?(schema)
  result = db.exec_params(<<~SQL, [schema, ACTIVE_SKIP_AGE])
    SELECT pid, state, query_start,
           EXTRACT(EPOCH FROM (NOW() - query_start)) AS age_seconds,
           LEFT(query, 80) AS query_snippet
    FROM pg_stat_activity
    WHERE datname = current_database()
      AND state NOT IN ('idle', 'idle in transaction (aborted)')
      AND query ILIKE $1
      AND EXTRACT(EPOCH FROM (NOW() - query_start)) < $2
      AND pid <> pg_backend_pid()
  SQL

  if result.ntuples > 0 && VERBOSE
    result.each do |r|
      verbose "  Aktywne query (pid #{r["pid"]}, #{r["age_seconds"].to_f.round(1)}s): #{r["query_snippet"]}"
    end
  end

  result.ntuples > 0
end

# Terminuje idle połączenia dotyczące tego schematu (starsze niż IDLE_TIMEOUT sekund)
def terminate_idle_connections!(schema)
  result = db.exec_params(<<~SQL, [schema, IDLE_TIMEOUT])
    SELECT pg_terminate_backend(pid), pid
    FROM pg_stat_activity
    WHERE datname = current_database()
      AND state IN ('idle', 'idle in transaction', 'idle in transaction (aborted)')
      AND query ILIKE $1
      AND EXTRACT(EPOCH FROM (NOW() - state_change)) > $2
      AND pid <> pg_backend_pid()
  SQL

  if result.ntuples > 0
    pids = result.map { |r| r["pid"] }.join(", ")
    verbose "#{schema}: Zakończono #{result.ntuples} idle połączeń (pid: #{pids})"
  end
end

def drop_schema!(schema, path)
  log "DROP: #{schema} (#{path})"
  return if DRY_RUN

  # Terminuj stare idle połączenia przed lockowaniem
  terminate_idle_connections!(schema)

  begin
    db.exec("SET lock_timeout = '#{LOCK_TIMEOUT}'")
    db.exec("DROP SCHEMA #{schema} CASCADE")
    log "  OK: usunięto #{schema}"
  rescue PG::LockNotAvailable
    log "  SKIP: #{schema} — lock timeout (#{LOCK_TIMEOUT}), spróbuję następnym razem"
  rescue PG::Error => e
    log "  ERROR: #{schema} — #{e.message.lines.first.strip}"
  ensure
    db.exec("RESET lock_timeout")
  end
end

# ── Main ──────────────────────────────────────────────────────────────────────

log "=== codebase-rag cleanup #{DRY_RUN ? "(dry-run)" : ""} ==="

candidates = orphan_candidates

if candidates.empty?
  log "Brak osieroconych schematów."
  exit 0
end

log "Znaleziono #{candidates.size} osieroconych schematów:"
candidates.each { |schema, path| log "  #{schema} → #{path}" }

candidates.each do |schema, path|
  if has_active_queries?(schema)
    log "SKIP: #{schema} — ma aktywne zapytania (< #{ACTIVE_SKIP_AGE}s), pominięto"
    next
  end

  drop_schema!(schema, path)
end

log "Gotowe."
