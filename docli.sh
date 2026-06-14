#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'

NAME="docli"
VERSION="1.0.0"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/$NAME"
CACHE_FILE="$CACHE_DIR/docs.json"
CACHE_TTL=3600

API_DOCS="https://devdocs.io/docs.json"
API_INDEX="https://documents.devdocs.io"
API_CONTENT="https://documents.devdocs.io"
WEB_BASE="https://devdocs.io"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

err() { echo -e "${RED}error:${NC} $*" >&2; }
warn() { echo -e "${YELLOW}warning:${NC} $*" >&2; }
info() { echo -e "${BLUE}::${NC} $*" >&2; }
ok() { echo -e "${GREEN}✓${NC} $*" >&2; }

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

has() { command -v "$1" &>/dev/null; }
die() {
  err "$@"
  exit 1
}

# Show help text
usage() {
  cat <<EOF
$NAME — DevDocs search from the terminal

Usage:
  $NAME                          Interactive mode (pick doc, type query)
  $NAME <slug> <query>           Search directly in a documentation set
  $NAME <query>                  Auto-detect: tries doc slug, else interactive
  $NAME list [filter]            List available documentation sets
  $NAME view <slug> <path>       View full content of a specific entry
  $NAME -h, --help               Show this help

Examples:
  $NAME python str.split
  $NAME javascript array.map
  $NAME list python
  $NAME view python~3.12 library/functions

Cache: $CACHE_DIR
EOF
}

# Fetch and cache docs.json (refreshed hourly)
ensure_cache() {
  mkdir -p "$CACHE_DIR"
  local age=99999
  [[ -f "$CACHE_FILE" ]] && age=$(($(date +%s) - $(stat -c %Y "$CACHE_FILE" 2>/dev/null || echo 0)))
  if [[ ! -f "$CACHE_FILE" ]] || [[ $age -gt $CACHE_TTL ]]; then
    info "Fetching docs list..."
    if ! curl -sSfL "$API_DOCS" -o "$CACHE_FILE.tmp" 2>/dev/null; then
      [[ -f "$CACHE_FILE" ]] && {
        warn "Failed to refresh, using cached list"
        return 0
      }
      die "Failed to fetch docs list from $API_DOCS"
    fi
    mv "$CACHE_FILE.tmp" "$CACHE_FILE"
    ok "Docs list cached ($(jq length "$CACHE_FILE") docs)"
  fi
}

# List docs, optionally filtered by name or slug
list_docs() {
  ensure_cache
  local filter="${1:-}"
  if [[ -n "$filter" ]]; then
    jq -r --arg f "$filter" '
      [.[] | select((.name | test($f; "i")) or (.slug | test($f; "i")))]
      | sort_by(.name | ascii_downcase)
      | .[]
      | "\(.name)\(if .version != "" and .version != null then " \(.version)" else "" end)\t\(.slug)"
    ' "$CACHE_FILE"
  else
    jq -r '
      sort_by(.name | ascii_downcase)
      | .[]
      | "\(.name)\(if .version != "" and .version != null then " \(.version)" else "" end)\t\(.slug)"
    ' "$CACHE_FILE"
  fi
}

# Try to resolve any input (slug, alias, name substring) to a canonical slug
resolve_slug() {
  local input="$1"
  ensure_cache
  jq -r --arg s "$input" '
    (
      (.[] | select(.slug == $s) | .slug),
      (.[] | select(.alias != null and .alias == $s) | .slug),
      (.[] | select(.slug | startswith($s)) | .slug),
      (.[] | select(.name | ascii_downcase | contains($s | ascii_downcase)) | .slug)
    )
    | select(. != null)
  ' "$CACHE_FILE" | head -1
}

# Fetch and cache a doc's entry index
fetch_index() {
  local slug="$1"
  local safe=${slug//\~/_}
  local index_file="$CACHE_DIR/${safe}_index.json"
  if [[ ! -f "$index_file" ]]; then
    info "Fetching index for ${BLUE}$slug${NC}..."
    if ! curl -sSfL "$API_INDEX/$slug/index.json" -o "$index_file.tmp" 2>/dev/null; then
      die "Failed to fetch index for '$slug'"
    fi
    mv "$index_file.tmp" "$index_file"
    ok "Index cached ($(jq '.entries | length' "$index_file") entries)"
  fi
  echo "$index_file"
}

# Display filtered doc list in a pager
list_mode() {
  local filter="${1:-}"
  list_docs "$filter" | column -t -s $'\t' | less -RFX
}

pick_doc_interactive() {
  ensure_cache
  list_docs "" | fzf \
    --height=80% --layout=reverse --border \
    --header='Select a doc set (type to filter, Enter to confirm, Esc to cancel)' \
    --with-nth=1 --delimiter=$'\t' \
    2>/dev/null | cut -f2
}

search_and_display() {
  local slug="$1" query="$2"
  local index_file
  index_file=$(fetch_index "$slug")
  local results
  results=$(jq -r --arg q "$query" '
    [.entries[] | select(.name | test($q; "i"))]
    | if length == 0 then
        [.entries[] | select((.path // "") | test($q; "i"))]
      else . end
    | .[:80][]
    | "\(.name)\t\(.path)\t\(.type // "doc")"
  ' "$index_file")

  if [[ -z "$results" ]]; then
    warn "No results for '${YELLOW}$query${NC}' in ${BLUE}$slug${NC}"
    return
  fi

  local count
  count=$(echo "$results" | wc -l)
  ok "Found ${BOLD}$count${NC} result(s) in ${BLUE}$slug${NC}"

  if has fzf && [[ -t 1 ]]; then
    local selected
    selected=$(echo "$results" | fzf \
      --height=80% --layout=reverse --border \
      --header="Results for '$query' in $slug (Enter=view, Esc=cancel)" \
      --delimiter=$'\t' --with-nth=1 \
      --preview="echo -e 'Name:  {1}\nPath:  {2}\nType:  {3}\nURL:   $WEB_BASE/$slug/{2}'" \
      --preview-window=up:5:wrap \
      2>/dev/null)
    if [[ -n "$selected" ]]; then
      local path
      path=$(echo "$selected" | cut -f2)
      view_entry "$slug" "$path"
    fi
  else
    echo "$results" | while IFS=$'\t' read -r name path type; do
      echo -e "  ${CYAN}$name${NC}"
      echo -e "    path: ${YELLOW}$path${NC}"
      echo -e "    url:  ${BLUE}$WEB_BASE/$slug/$path${NC}"
      echo
    done | less -RFX
  fi
}

# Map devdocs slug to bat language for syntax highlighting
slug_lang() {
  local slug="$1"
  local base="${slug%%~*}"
  case "$base" in
  python | python3) echo "python" ;;
  javascript | js) echo "javascript" ;;
  typescript | ts) echo "typescript" ;;
  ruby) echo "ruby" ;;
  rust) echo "rust" ;;
  go) echo "go" ;;
  java) echo "java" ;;
  cpp | cplusplus) echo "cpp" ;;
  c) echo "c" ;;
  bash) echo "bash" ;;
  sh) echo "shell" ;;
  html) echo "html" ;;
  css) echo "css" ;;
  scala) echo "scala" ;;
  kotlin) echo "kotlin" ;;
  swift) echo "swift" ;;
  php) echo "php" ;;
  perl) echo "perl" ;;
  lua) echo "lua" ;;
  r) echo "r" ;;
  sql) echo "sql" ;;
  vue) echo "vue" ;;
  react) echo "jsx" ;;
  svelte) echo "svelte" ;;
  elixir) echo "elixir" ;;
  erlang) echo "erlang" ;;
  haskell) echo "haskell" ;;
  clojure) echo "clojure" ;;
  julia) echo "julia" ;;
  zig) echo "zig" ;;
  nim) echo "nim" ;;
  dlang | d) echo "d" ;;
  lisp) echo "lisp" ;;
  fortran) echo "fortran" ;;
  cobol) echo "cobol" ;;
  yaml) echo "yaml" ;;
  markdown | md) echo "markdown" ;;
  json) echo "json" ;;
  xml) echo "xml" ;;
  docker) echo "dockerfile" ;;
  nginx) echo "nginx" ;;
  *) echo "" ;;
  esac
}

view_entry() {
  local slug="$1" raw_path="$2"
  local path="${raw_path%%#*}"
  local content_file="$TMPDIR/$(echo "$slug-$path" | tr '/' '_' | tr '~' '_').html"
  local py_script="$TMPDIR/docparser.py"
  local lang
  lang=$(slug_lang "$slug")

  info "Fetching content for ${CYAN}$slug/$path${NC}..."
  if ! curl -sSfL "$API_CONTENT/$slug/$path.html" -o "$content_file" 2>/dev/null; then
    die "Failed to fetch content for '$slug/$path'"
  fi

  cat >"$py_script" <<'PYEOF'
import sys, html, re
from html.parser import HTMLParser

class DocParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.lines = ['']
        self.in_pre = False
        self.in_code_inline = False
        self.code_buf = []
        self.skip_tags = {'script', 'style', 'nav', 'footer', 'header', 'aside'}
        self.skip_depth = 0
        self.list_depth = 0

    def handle_starttag(self, tag, attrs):
        if tag in self.skip_tags:
            self.skip_depth += 1
            return
        if self.skip_depth:
            return
        al = dict(attrs)
        if tag == 'pre':
            self.in_pre = True
            self.code_buf = []
        elif tag == 'code' and self.in_pre:
            pass
        elif tag == 'code':
            self.in_code_inline = True
            self.code_buf = []
        elif tag in ('h1','h2','h3','h4','h5','h6'):
            self._newline()
        elif tag in ('ul','ol'):
            self._newline()
            self.list_depth += 1
        elif tag == 'li':
            self.lines.append('  ' * max(0, self.list_depth - 1) + '- ')
        elif tag == 'p':
            self._newline()
        elif tag in ('dt','th'):
            self._newline()
        elif tag in ('dd','td'):
            self._newline()
            self.lines.append('  ')
        elif tag == 'br':
            self._newline()
        elif tag == 'hr':
            self._newline()
            self.lines.append('---')
            self._newline()
        elif tag == 'a':
            self.lines[-1] += '['
        elif tag == 'img':
            alt = al.get('alt', '')
            self.lines[-1] += '[Image: ' + alt + ']'
        elif tag in ('b','strong'):
            self.lines[-1] += '**'
        elif tag in ('i','em'):
            self.lines[-1] += '*'

    def handle_endtag(self, tag):
        if tag in self.skip_tags:
            self.skip_depth -= 1
            return
        if self.skip_depth:
            return
        if tag == 'pre' and self.in_pre:
            self.in_pre = False
            code = ''.join(self.code_buf)
            code = html.unescape(code)
            code = re.sub(r'^\s*\n', '', code)
            code = re.sub(r'\s*$', '', code)
            self.lines.append('```')
            self.lines.append(code)
            self.lines.append('```')
            self.code_buf = []
        elif tag == 'code' and self.in_code_inline:
            self.in_code_inline = False
            code = ''.join(self.code_buf)
            code = html.unescape(code)
            self.lines[-1] += '`' + code + '`'
            self.code_buf = []
        elif tag == 'p':
            pass
        elif tag in ('ul','ol'):
            self.list_depth = max(0, self.list_depth - 1)
        elif tag == 'a':
            self.lines[-1] += ']'
        elif tag in ('b','strong'):
            self.lines[-1] += '**'
        elif tag in ('i','em'):
            self.lines[-1] += '*'

    def handle_data(self, data):
        if self.skip_depth:
            return
        if self.in_pre or self.in_code_inline:
            self.code_buf.append(data)
        elif self.lines:
            self.lines[-1] += data

    def _newline(self):
        if not self.lines or self.lines[-1] != '':
            self.lines.append('')

    def get_text(self):
        return '\n'.join(self.lines)

parser = DocParser()
with open(sys.argv[1]) as f:
    parser.feed(f.read())
result = parser.get_text()
result = re.sub(r'\n{4,}', '\n\n\n', result)
result = re.sub(r'[ \t]+\n', '\n', result)
result = re.sub(r'\n[ \t]+', '\n', result)
result = re.sub(r'^[ \t]+', '', result, flags=re.MULTILINE)
print(result.strip())
PYEOF

  python3 "$py_script" "$content_file" >"$TMPDIR/docview.txt"

  if [[ -s "$TMPDIR/docview.txt" ]]; then
    if has bat; then
      if [[ -n "$lang" ]]; then
        bat --language="$lang" --paging=always "$TMPDIR/docview.txt"
      else
        bat --language=md --paging=always "$TMPDIR/docview.txt"
      fi
    else
      less -RFX "$TMPDIR/docview.txt"
    fi
  else
    warn "No readable content extracted"
  fi
}

interactive_mode() {
  local slug
  slug=$(pick_doc_interactive)
  [[ -z "$slug" ]] && die "No doc selected"
  echo -e "${GREEN}Selected:${NC} $slug"
  echo -n -e "${BLUE}Query:${NC} "
  read -r query
  [[ -z "$query" ]] && die "No query entered"
  search_and_display "$slug" "$query"
}

main() {
  # check deps
  has curl || die "curl is required"
  has jq || die "jq is required (apt install jq / brew install jq)"

  local cmd="${1:-}"

  case "$cmd" in
  -h | --help | help)
    usage
    exit 0
    ;;
  -v | --version | version)
    echo "$NAME v$VERSION"
    exit 0
    ;;
  list | ls)
    shift
    list_mode "$@"
    ;;
  view | open)
    [[ $# -lt 3 ]] && die "Usage: $NAME view <slug> <path>"
    view_entry "$2" "$3"
    ;;
  search | s)
    [[ $# -lt 3 ]] && die "Usage: $NAME search <slug> <query>"
    search_and_display "$2" "$3"
    ;;
  "")
    interactive_mode
    ;;
  *)
    if [[ $# -eq 1 ]]; then
      local resolved
      resolved=$(resolve_slug "$1")
      if [[ -n "$resolved" ]]; then
        search_and_display "$resolved" ""
      else
        # treat as search query — pick a doc interactively
        local slug
        slug=$(pick_doc_interactive)
        [[ -n "$slug" ]] && search_and_display "$slug" "$1"
      fi
    elif [[ $# -eq 2 ]]; then
      local resolved
      resolved=$(resolve_slug "$1")
      if [[ -n "$resolved" ]]; then
        search_and_display "$resolved" "$2"
      else
        die "Unknown doc slug: '$1'. Run '$NAME list' to see available docs."
      fi
    else
      usage
      exit 1
    fi
    ;;
  esac
}

main "$@"
