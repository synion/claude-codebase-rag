# codebase-rag

Lokalny system semantycznego wyszukiwania kodu dla Claude Code.

## Co to daje

Claude Code zyskuje narzędzia MCP:
- **`semantic_search`** — szukaj kodu po znaczeniu, np. "logika tworzenia faktury"
- **`schema_info`** — definicja tabeli z `db/schema.rb`
- **`routes_search`** — szukaj routesów
- **`file_symbols`** — klasy/metody w pliku bez czytania całości
- **`grep_search`** — grep z kontekstem

## Wymagania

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

## Instalacja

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

## Setup projektu (po instalacji)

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

## Jak działa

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

## Ręczne operacje

```bash
# Pełne reindeksowanie
bundle exec ruby ~/.claude/mcp/codebase-rag/index.rb --force /sciezka/projektu

# Postęp
tail -f /tmp/rag-index.log
```

## Zmienne środowiskowe (opcjonalne)

| Zmienna | Domyślna | Opis |
|---------|---------|------|
| `OLLAMA_URL` | `http://localhost:11434` | Adres ollama |
| `EMBED_MODEL` | `nomic-embed-text` | Model embeddingów |
| `PG_HOST` | `localhost` | Host PostgreSQL |
| `PG_PORT` | `5432` | Port |
| `PG_DBNAME` | `claude_rag` | Nazwa bazy |
| `PG_USER` | (systemowy) | Użytkownik |
| `PG_PASSWORD` | — | Hasło |
