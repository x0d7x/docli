# docli — DevDocs from the Terminal

Search 810+ documentation sets from [DevDocs.io](https://devdocs.io) directly in your terminal with fuzzy search, interactive browsing, and syntax-highlighted content.

## Requirements

| Tool | Purpose |
|---|---|
| `curl` | HTTP requests |
| `jq` | JSON parsing |
| `python3` | HTML-to-text conversion |
| `fzf` _(optional)_ | Interactive doc/result picker |
| `bat` _(optional)_ | Syntax-highlighted content view |

Install missing deps:

```bash
# Debian/Ubuntu
sudo apt install curl jq fzf bat python3

# macOS
brew install curl jq fzf bat python
```

## Installation

```bash
git clone <url> ~/docli
ln -sf ~/docli/docli.sh ~/.local/bin/docli
```

## Usage

### Interactive mode

```bash
docli
```
Picks a doc set with `fzf`, then prompts for a search query.

### Direct search

```bash
docli <slug> <query>
```

Examples:

```bash
docli python str.split
docli javascript array.map
docli rust~1.84 Option
docli go~1.24 http.Get
docli bash printf
docli css flexbox
```

### List available doc sets

```bash
docli list                 # all 810 docs
docli list python          # filter by name/slug
```

### View full content

```bash
docli view python~3.12 library/stdtypes
```

After a search, pressing Enter on a result automatically opens the content view.

### Query auto-detection

```bash
docli python str.split      # slug + query → direct search
docli python                # resolves to python~3.14 → opens doc
docli str.split             # no slug match → interactive doc picker
```

## Caching

- `~/.cache/docli/docs.json` — doc list (refreshed hourly)
- `~/.cache/docli/<slug>_index.json` — per-doc entry index (cached once)

## How it works

```
                     devdocs.io/docs.json
                           │
                    [list / fuzzy match]
                           │
         documents.devdocs.io/<slug>/index.json
                           │
                 [fzf search / jq filter]
                           │
         documents.devdocs.io/<slug>/<path>.html
                           │
         Python HTML parser → bat (syntax highlight)
```

DevDocs has no official API. This tool uses its public CDN endpoints:
- `devdocs.io/docs.json` — doc set catalog
- `documents.devdocs.io/{slug}/index.json` — entry index
- `documents.devdocs.io/{slug}/{path}.html` — page content

## Language detection

40+ languages auto-detected from the doc slug for `bat` syntax highlighting.

## License

MIT
