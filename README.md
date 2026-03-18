# codebase-rag

[🇵🇱 Polski](#polski) | [🇬🇧 English](#english)

---

## Polski

Lokalny system semantycznego wyszukiwania kodu dla Claude Code.

### Co to daje

Claude Code zyskuje narzędzia MCP:
- **`semantic_search`** — szukaj kodu po znaczeniu, np. "logika tworzenia faktury"
- **`schema_info`** — definicja tabeli z `db/schema.rb`
- **`routes_search`** — szukaj routesów
- **`file_symbols`** — klasy/metody w pliku bez czytania całości
- **`grep_search`** — grep z kontekstem

### Wymagania

| Narzędzie | Instalacja (macOS) |
|-----------|-------------------|
| Ruby + Bundler | `brew install ruby && gem install bundler` |
| PostgreSQL 16+ | `brew install postgresql@16 && brew services start postgresql@16` |
| pgvector | `brew install pgvector` |
| Ollama | `brew install ollama` lub https://ollama.com |

**Linux (Ubuntu/Debian):**
```bash
# PostgreSQL + pgvector
apt install postgresql postgresql-16-pgvector
# Ollama
curl -fsSL https://ollama.com/install.sh | sh
```

### Instalacja

```bash
chmod +x install.sh
./install.sh
```

Skrypt automatycznie:
1. Sprawdza wymagania
2. Tworzy bazę `claude_rag` z rozszerzeniem pgvector
3. Pobiera model `nomic-embed-text` przez ollama
4. Kopiuje pliki do `~/.claude/mcp/codebase-rag/`
5. Kopiuje skill do `~/.claude/skills/codebase-rag/`
6. Dodaje hook SessionStart do `~/.claude/settings.json`

### Setup projektu (po instalacji)

W każdym projekcie który chcesz zaindeksować — raz:

```
# W Claude Code:
/codebase-rag
```

Skill automatycznie:
- Tworzy `.mcp.json` (lokalny, nie commitowany)
- Instaluje git `post-checkout` hook
- Uruchamia indeksowanie w tle

**Wymagany restart Claude Code** po pierwszym setupie projektu.

### Jak działa

```
Claude Code → MCP server (server.rb) → PostgreSQL claude_rag (pgvector)
                                     ↑
                              index.rb + ollama nomic-embed-text
```

- Pliki indeksowane: `.rb .erb .js .ts .jsx .tsx .yml .yaml .md .haml .slim`
- Chunking: pliki Ruby po granicach klas/metod, reszta po 120 linii z 10-liniowym nakładaniem
- Embeddingi: 768 wymiarów, model `nomic-embed-text`
- Indeksowanie inkrementalne (na podstawie `mtime`)
- Każdy projekt ma osobny schemat: `proj_<sha256>`

### Ręczne operacje

```bash
# Pełne reindeksowanie
bundle exec ruby ~/.claude/mcp/codebase-rag/index.rb --force /sciezka/projektu

# Postęp
tail -f /tmp/rag-index.log

# Usuwanie osieroconych schematów (projekty usunięte z dysku)
bundle exec ruby ~/.claude/mcp/codebase-rag/cleanup.rb

# Tryb podglądu (bez usuwania)
bundle exec ruby ~/.claude/mcp/codebase-rag/cleanup.rb --dry-run --verbose
```

### Czyszczenie bazy (cleanup.rb)

Każdy zaindeksowany projekt zajmuje miejsce w bazie `claude_rag`. Jeśli usuniesz projekt z dysku, jego schemat pozostaje w bazie jako "sierota". `cleanup.rb` usuwa takie schematy automatycznie.

**Co sprawdza:**
- Czy schemat ma zapisany `project_path` w tabeli `meta`
- Czy ten katalog nadal istnieje na dysku
- Czy schemat nie ma aktywnych zapytań (< 30s) — jeśli tak, pomija go

**Bezpieczne usuwanie:**
- Najpierw terminuje stare idle połączenia
- Używa `lock_timeout = 3s` — nie blokuje się na zawsze
- Przy `--dry-run` tylko raportuje, nic nie usuwa

### Żeby Claude używał narzędzi domyślnie

Samo zainstalowanie MCP server nie wystarczy — Claude musi wiedzieć, że ma po te narzędzia sięgać. Dodaj do `CLAUDE.local.md` (lub `CLAUDE.md`) w projekcie:

```markdown
## Hierarchia narzędzi — nawigacja po kodzie

Zawsze stosuj tę kolejność (od najtańszego do najdroższego):

1. **MCP codebase-rag** — PIERWSZE narzędzie do eksploracji kodu. Używaj zawsze gdy dostępne:
   - `mcp__codebase-rag__semantic_search` — szukasz czegoś po znaczeniu/funkcji
   - `mcp__codebase-rag__schema_info` — schemat tabeli DB (zamiast czytać schema.rb)
   - `mcp__codebase-rag__routes_search` — trasy (zamiast grepować routes.rb)
   - `mcp__codebase-rag__file_symbols` — lista metod/klas w pliku (zamiast czytać cały plik)
   - `mcp__codebase-rag__grep_search` — regex po plikach z kontekstem
2. **LSP** — definicje, referencje, symbole
3. **Grep z kontekstem** — gdy znasz lokalizację
4. **Read z offset/limit** — konkretny zakres linii
5. **Read całego pliku** — tylko gdy naprawdę potrzebny pełny kontekst
```

Bez tej instrukcji Claude może ignorować narzędzia RAG i sięgać po `Read`/`Grep` z przyzwyczajenia.

### Żeby Claude nie pytał o pozwolenie przy każdym użyciu

Dodaj narzędzia do listy `allow` w `.claude/settings.local.json` projektu:

```json
{
  "permissions": {
    "allow": [
      "mcp__codebase-rag__semantic_search",
      "mcp__codebase-rag__schema_info",
      "mcp__codebase-rag__routes_search",
      "mcp__codebase-rag__file_symbols",
      "mcp__codebase-rag__grep_search"
    ]
  }
}
```

Plik `.claude/settings.local.json` jest gitignorowany — to ustawienia osobiste, nie trafiają do repo.

### Zmienne środowiskowe (opcjonalne)

| Zmienna | Domyślna | Opis |
|---------|---------|------|
| `OLLAMA_URL` | `http://localhost:11434` | Adres ollama |
| `EMBED_MODEL` | `nomic-embed-text` | Model embeddingów |
| `PG_HOST` | `localhost` | Host PostgreSQL |
| `PG_PORT` | `5432` | Port |
| `PG_DBNAME` | `claude_rag` | Nazwa bazy |
| `PG_USER` | (systemowy) | Użytkownik |
| `PG_PASSWORD` | — | Hasło |

---

## English

Local semantic code search system for Claude Code.

### What it gives you

Claude Code gains MCP tools:
- **`semantic_search`** — search code by meaning, e.g. "invoice creation logic"
- **`schema_info`** — table definition from `db/schema.rb`
- **`routes_search`** — search routes
- **`file_symbols`** — classes/methods in a file without reading the whole thing
- **`grep_search`** — grep with context

### Requirements

| Tool | Installation (macOS) |
|------|---------------------|
| Ruby + Bundler | `brew install ruby && gem install bundler` |
| PostgreSQL 16+ | `brew install postgresql@16 && brew services start postgresql@16` |
| pgvector | `brew install pgvector` |
| Ollama | `brew install ollama` or https://ollama.com |

**Linux (Ubuntu/Debian):**
```bash
# PostgreSQL + pgvector
apt install postgresql postgresql-16-pgvector
# Ollama
curl -fsSL https://ollama.com/install.sh | sh
```

### Installation

```bash
chmod +x install.sh
./install.sh
```

The script automatically:
1. Checks requirements
2. Creates the `claude_rag` database with the pgvector extension
3. Downloads the `nomic-embed-text` model via ollama
4. Copies files to `~/.claude/mcp/codebase-rag/`
5. Copies the skill to `~/.claude/skills/codebase-rag/`
6. Adds a SessionStart hook to `~/.claude/settings.json`

### Project setup (after installation)

In each project you want to index — once:

```
# In Claude Code:
/codebase-rag
```

The skill automatically:
- Creates `.mcp.json` (local, not committed)
- Installs a git `post-checkout` hook
- Starts indexing in the background

**Claude Code restart required** after the first project setup.

### How it works

```
Claude Code → MCP server (server.rb) → PostgreSQL claude_rag (pgvector)
                                     ↑
                              index.rb + ollama nomic-embed-text
```

- Indexed file types: `.rb .erb .js .ts .jsx .tsx .yml .yaml .md .haml .slim`
- Chunking: Ruby files split at class/method boundaries, others in 120-line chunks with 10-line overlap
- Embeddings: 768 dimensions, `nomic-embed-text` model
- Incremental indexing (based on `mtime`)
- Each project gets its own schema: `proj_<sha256>`

### Manual operations

```bash
# Full reindex
bundle exec ruby ~/.claude/mcp/codebase-rag/index.rb --force /path/to/project

# Watch progress
tail -f /tmp/rag-index.log

# Remove orphaned schemas (projects deleted from disk)
bundle exec ruby ~/.claude/mcp/codebase-rag/cleanup.rb

# Preview mode (no deletions)
bundle exec ruby ~/.claude/mcp/codebase-rag/cleanup.rb --dry-run --verbose
```

### Database cleanup (cleanup.rb)

Each indexed project occupies space in the `claude_rag` database. If you delete a project from disk, its schema remains in the database as an "orphan". `cleanup.rb` removes such schemas automatically.

**What it checks:**
- Whether the schema has a saved `project_path` in the `meta` table
- Whether that directory still exists on disk
- Whether the schema has active queries (< 30s) — if so, it skips it

**Safe removal:**
- First terminates old idle connections
- Uses `lock_timeout = 3s` — never blocks indefinitely
- With `--dry-run` only reports, nothing is deleted

### Making Claude use the tools by default

Installing the MCP server alone is not enough — Claude needs to know it should reach for these tools. Add to `CLAUDE.local.md` (or `CLAUDE.md`) in your project:

```markdown
## Tool hierarchy — navigating the codebase

Always follow this order (cheapest to most expensive):

1. **MCP codebase-rag** — FIRST tool for code exploration. Always use when available:
   - `mcp__codebase-rag__semantic_search` — searching by meaning/function
   - `mcp__codebase-rag__schema_info` — DB table schema (instead of reading schema.rb)
   - `mcp__codebase-rag__routes_search` — routes (instead of grepping routes.rb)
   - `mcp__codebase-rag__file_symbols` — list of methods/classes in a file (instead of reading the whole file)
   - `mcp__codebase-rag__grep_search` — regex across files with context
2. **LSP** — definitions, references, symbols
3. **Grep with context** — when you know the location
4. **Read with offset/limit** — specific line range
5. **Read whole file** — only when full context is truly needed
```

Without this instruction Claude may ignore the RAG tools and fall back to `Read`/`Grep` out of habit.

### Preventing Claude from asking permission every time

Add the tools to the `allow` list in `.claude/settings.local.json` in your project:

```json
{
  "permissions": {
    "allow": [
      "mcp__codebase-rag__semantic_search",
      "mcp__codebase-rag__schema_info",
      "mcp__codebase-rag__routes_search",
      "mcp__codebase-rag__file_symbols",
      "mcp__codebase-rag__grep_search"
    ]
  }
}
```

`.claude/settings.local.json` is gitignored — these are personal settings, not committed to the repo.

### Environment variables (optional)

| Variable | Default | Description |
|----------|---------|-------------|
| `OLLAMA_URL` | `http://localhost:11434` | Ollama address |
| `EMBED_MODEL` | `nomic-embed-text` | Embeddings model |
| `PG_HOST` | `localhost` | PostgreSQL host |
| `PG_PORT` | `5432` | Port |
| `PG_DBNAME` | `claude_rag` | Database name |
| `PG_USER` | (system user) | Username |
| `PG_PASSWORD` | — | Password |
