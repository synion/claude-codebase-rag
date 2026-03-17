#!/usr/bin/env bash
set -e

# ─── codebase-rag installer ───────────────────────────────────────────────────
# Instaluje globalną infrastrukturę semantycznego wyszukiwania kodu dla Claude Code.
# Po instalacji uruchom /codebase-rag w projekcie żeby go skonfigurować.

CLAUDE_DIR="${CLAUDE_DIR:-$HOME/.claude}"
MCP_DIR="$CLAUDE_DIR/mcp/codebase-rag"
SKILL_DIR="$CLAUDE_DIR/skills/codebase-rag"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
ok()   { echo -e "${GREEN}✓${NC} $*"; }
warn() { echo -e "${YELLOW}⚠${NC}  $*"; }
err()  { echo -e "${RED}✗${NC} $*"; }

echo "=== codebase-rag installer ==="
echo "Cel: $CLAUDE_DIR"
echo

# ── 1. Sprawdź wymagania ───────────────────────────────────────────────────────

echo "--- Sprawdzam wymagania ---"

check_req() {
  if command -v "$1" &>/dev/null; then
    ok "$1 dostępny"
  else
    err "$1 nie znaleziony — $2"
    MISSING=1
  fi
}

check_req ruby    "zainstaluj Ruby (brew install ruby)"
check_req bundle  "zainstaluj Bundler (gem install bundler)"
check_req psql    "zainstaluj PostgreSQL (brew install postgresql@16)"
check_req ollama  "zainstaluj Ollama (brew install ollama lub https://ollama.com)"

if [ "${MISSING}" = "1" ]; then
  echo
  err "Brakuje wymaganych narzędzi. Zainstaluj je i uruchom skrypt ponownie."
  exit 1
fi

# Sprawdź PostgreSQL
if psql -d claude_rag -c "SELECT 1" &>/dev/null 2>&1; then
  ok "Baza claude_rag dostępna"
else
  warn "Baza claude_rag nie istnieje — próbuję utworzyć..."
  if createdb claude_rag 2>/dev/null; then
    ok "Baza claude_rag utworzona"
  else
    err "Nie udało się utworzyć bazy claude_rag. Utwórz ją ręcznie: createdb claude_rag"
    exit 1
  fi
fi

# Sprawdź pgvector
if psql -d claude_rag -c "CREATE EXTENSION IF NOT EXISTS vector;" &>/dev/null 2>&1; then
  ok "Rozszerzenie pgvector dostępne"
else
  err "pgvector niedostępny. Zainstaluj: brew install pgvector (macOS) lub apt install postgresql-16-pgvector (Linux)"
  exit 1
fi

# Sprawdź ollama
if curl -sf http://localhost:11434/api/tags &>/dev/null; then
  ok "Ollama działa"
else
  warn "Ollama nie odpowiada na localhost:11434"
  warn "Uruchom: ollama serve &"
  warn "Kontynuuję — możesz uruchomić ollama później"
fi

# Sprawdź model embeddingów
if curl -sf http://localhost:11434/api/tags 2>/dev/null | grep -q "nomic-embed-text"; then
  ok "Model nomic-embed-text dostępny"
else
  warn "Model nomic-embed-text nie pobrany"
  echo "  Pobieranie modelu (może chwilę potrwać)..."
  if ollama pull nomic-embed-text; then
    ok "Model nomic-embed-text pobrany"
  else
    warn "Nie udało się pobrać modelu. Pobierz ręcznie: ollama pull nomic-embed-text"
  fi
fi

echo

# ── 2. Kopiuj pliki infrastruktury ────────────────────────────────────────────

echo "--- Instaluję pliki ---"

mkdir -p "$MCP_DIR"
mkdir -p "$SKILL_DIR"

cp "$(dirname "$0")/mcp/codebase-rag/server.rb"   "$MCP_DIR/"
cp "$(dirname "$0")/mcp/codebase-rag/index.rb"    "$MCP_DIR/"
cp "$(dirname "$0")/mcp/codebase-rag/Gemfile"     "$MCP_DIR/"
[ -f "$(dirname "$0")/mcp/codebase-rag/Gemfile.lock" ] && \
  cp "$(dirname "$0")/mcp/codebase-rag/Gemfile.lock" "$MCP_DIR/"

cp "$(dirname "$0")/skills/codebase-rag/SKILL.md" "$SKILL_DIR/"

ok "Pliki skopiowane do $MCP_DIR"
ok "Skill skopiowany do $SKILL_DIR"

# ── 3. Bundle install ──────────────────────────────────────────────────────────

echo
echo "--- Instaluję gemy Ruby ---"
(cd "$MCP_DIR" && bundle install)
ok "Gemy zainstalowane"

# ── 4. Hook SessionStart w settings.json ──────────────────────────────────────

echo
echo "--- Konfiguracja hooka SessionStart ---"

SETTINGS_FILE="$CLAUDE_DIR/settings.json"

if [ ! -f "$SETTINGS_FILE" ]; then
  echo '{}' > "$SETTINGS_FILE"
fi

# Sprawdź czy hook już istnieje
if grep -q "codebase-rag" "$SETTINGS_FILE" 2>/dev/null; then
  ok "Hook SessionStart już skonfigurowany w settings.json"
else
  # Użyj node/python/ruby do bezpiecznej edycji JSON
  if command -v ruby &>/dev/null; then
    ruby - "$SETTINGS_FILE" <<'RUBY'
require 'json'
path = ARGV[0]
settings = JSON.parse(File.read(path)) rescue {}
settings["hooks"] ||= {}
settings["hooks"]["SessionStart"] ||= []

hook = {
  "matcher" => "",
  "hooks" => [{
    "type" => "command",
    "command" => 'PROJECT=$(pwd); [ -f .mcp.json ] && grep -q "codebase-rag" .mcp.json && (cd ~/.claude/mcp/codebase-rag && bundle exec ruby index.rb "$PROJECT" >> /tmp/rag-index.log 2>&1 &) || true',
    "async" => true,
    "timeout" => 5
  }]
}

# Nie dodawaj jeśli już jest
unless settings["hooks"]["SessionStart"].any? { |h| h.to_s.include?("codebase-rag") }
  settings["hooks"]["SessionStart"] << hook
  File.write(path, JSON.pretty_generate(settings))
end
RUBY
    ok "Hook SessionStart dodany do $SETTINGS_FILE"
  else
    warn "Nie udało się automatycznie dodać hooka — dodaj ręcznie do $SETTINGS_FILE:"
    cat <<'JSON'
{
  "hooks": {
    "SessionStart": [{
      "matcher": "",
      "hooks": [{
        "type": "command",
        "command": "PROJECT=$(pwd); [ -f .mcp.json ] && grep -q \"codebase-rag\" .mcp.json && (cd ~/.claude/mcp/codebase-rag && bundle exec ruby index.rb \"$PROJECT\" >> /tmp/rag-index.log 2>&1 &) || true",
        "async": true,
        "timeout": 5
      }]
    }]
  }
}
JSON
  fi
fi

# ── 5. Gotowe ─────────────────────────────────────────────────────────────────

echo
echo "════════════════════════════════════════"
ok "codebase-rag zainstalowany pomyślnie!"
echo "════════════════════════════════════════"
echo
echo "Następne kroki:"
echo "  1. Przejdź do projektu który chcesz zaindeksować"
echo "  2. Uruchom Claude Code i wpisz: /codebase-rag"
echo "  3. Zrestartuj Claude Code (wymagane dla MCP)"
echo
echo "Ręczne indeksowanie:"
echo "  bundle exec ruby $MCP_DIR/index.rb /sciezka/do/projektu"
echo
echo "Postęp indeksowania:"
echo "  tail -f /tmp/rag-index.log"
