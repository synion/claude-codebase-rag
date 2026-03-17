---
name: codebase-rag
description: >
  Indeksuje projekt do pgvector i konfiguruje lokalny MCP server z semantycznym wyszukiwaniem kodu.
  Uruchamiaj gdy: chcesz zaindeksować projekt, dodać semantic search, skonfigurować codebase-rag MCP,
  albo gdy mówisz "/index-codebase", "zaindeksuj projekt", "zindeksuj repo", "skonfiguruj RAG".
user_invocable: true
---

# codebase-rag — setup semantycznego wyszukiwania kodu

Jednorazowy setup per-projekt. Infrastruktura (`~/.claude/mcp/codebase-rag/`) i globalny hook SessionStart są już zainstalowane — skill tylko konfiguruje bieżący projekt.

## Co robi

1. Tworzy `.mcp.json` z konfiguracją MCP server dla tego projektu
2. Dodaje `.mcp.json` do `.gitignore`
3. Instaluje git `post-checkout` hook (automatyczne reindeksowanie przy zmianie brancha)
4. Uruchamia indekser w tle
5. Informuje o konieczności restartu Claude Code

## Kroki wykonania

### 1. Ustal ścieżkę projektu

```bash
pwd
```

Zapisz wynik jako PROJECT_PATH.

### 2. Utwórz `.mcp.json`

Sprawdź czy plik już istnieje. Jeśli tak — zaktualizuj tylko sekcję `codebase-rag`, zachowaj resztę. Jeśli nie — utwórz:

```json
{
  "mcpServers": {
    "codebase-rag": {
      "command": "bundle",
      "args": ["exec", "ruby", "/Users/szymonlach/.claude/mcp/codebase-rag/server.rb"],
      "cwd": "/Users/szymonlach/.claude/mcp/codebase-rag",
      "env": {
        "PROJECT_PATH": "<BEZWZGLĘDNA_ŚCIEŻKA_PROJEKTU>"
      }
    }
  }
}
```

### 3. Dodaj `.mcp.json` do `.gitignore`

Sprawdź `.gitignore` — jeśli nie ma wpisu `.mcp.json`, dodaj:

```
# Lokalny MCP config (per-developer, nie commitować)
.mcp.json
```

### 4. Zainstaluj git post-checkout hook

Sprawdź `.git/hooks/post-checkout`:

**Jeśli plik nie istnieje** — utwórz:
```bash
#!/bin/bash
# codebase-rag: reindeksuj po zmianie brancha
if [ "${3}" = "1" ] && [ -f .mcp.json ] && grep -q "codebase-rag" .mcp.json; then
  PROJECT=$(git rev-parse --show-toplevel)
  echo "[codebase-rag] reindeksowanie w tle po zmianie brancha..."
  (cd ~/.claude/mcp/codebase-rag && bundle exec ruby index.rb "$PROJECT" >> /tmp/rag-index.log 2>&1 &)
fi
```
Następnie: `chmod +x .git/hooks/post-checkout`

**Jeśli plik istnieje** — dopisz na końcu (przed ostatnim `exit 0` jeśli jest, albo na sam koniec):
```bash

# codebase-rag: reindeksuj po zmianie brancha
if [ "${3}" = "1" ] && [ -f .mcp.json ] && grep -q "codebase-rag" .mcp.json; then
  PROJECT=$(git rev-parse --show-toplevel)
  echo "[codebase-rag] reindeksowanie w tle po zmianie brancha..."
  (cd ~/.claude/mcp/codebase-rag && bundle exec ruby index.rb "$PROJECT" >> /tmp/rag-index.log 2>&1 &)
fi
```

Sprawdź czy blok już istnieje (grep `codebase-rag`) — jeśli tak, nie dodawaj ponownie.

### 5. Uruchom indekser w tle

```bash
cd ~/.claude/mcp/codebase-rag && bundle exec ruby index.rb <PROJECT_PATH> >> /tmp/rag-index.log 2>&1 &
echo "Indeksowanie w tle (PID $!). Log: tail -f /tmp/rag-index.log"
```

### 6. Poinformuj użytkownika

```
Gotowe! Skonfigurowano codebase-rag dla [nazwa projektu].

**Wymagany restart Claude Code** — MCP server startuje przy inicjalizacji sesji.

Po restarcie dostępne narzędzia:
- `semantic_search` — szukaj kodu po znaczeniu
- `schema_info` — info o tabeli z schema.rb
- `routes_search` — szukaj routes
- `file_symbols` — lista metod/klas w pliku
- `grep_search` — szukaj z kontekstem

Indeksowanie w tle — gotowe za kilka/kilkanaście minut.
Postęp: tail -f /tmp/rag-index.log

Automatyczne odświeżanie:
- przy starcie Claude Code (globalny hook)
- po każdym git checkout / git switch
```

## Uwagi

- Infrastruktura globalna: `~/.claude/mcp/codebase-rag/`
- Baza: `claude_rag` na localhost:5432, schemat per-projekt (`proj_<hash>`)
- Model embeddingów: `nomic-embed-text` via ollama (localhost:11434)
- Pełne reindeksowanie: `bundle exec ruby ~/.claude/mcp/codebase-rag/index.rb --force`
- Ręczne odświeżenie: `/index-codebase` (uruchamia indekser, nie rekonfiguruje)
