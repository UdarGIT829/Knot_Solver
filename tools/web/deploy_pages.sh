#!/usr/bin/env bash
# Build Knot Solver's web version and publish it, with the project page, to the
# gh-pages branch. GitHub Pages serves the page (web/site/) at
# https://udargit829.github.io/Knot_Solver/ and the demo at .../Knot_Solver/demo/.
#
#   tools/web/deploy_pages.sh            # build, verify, publish
#   tools/web/deploy_pages.sh --no-push  # build and verify only (needs a clean, pushed main)
#   tools/web/deploy_pages.sh --local    # build and verify the working tree; no git checks, no publish
#
# gh-pages always holds a single commit (replaced on each deploy).
#
# Environment:
#   GODOT   path to a Godot 4.4 binary (default: ~/Applications/godot)
set -euo pipefail

PUSH=1; LOCAL=0
for arg in "$@"; do
  case "$arg" in
    --no-push) PUSH=0 ;;
    --local) LOCAL=1; PUSH=0 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
GODOT=${GODOT:-$HOME/Applications/godot}
REMOTE=origin
BRANCH=gh-pages
OUT=build/web
DEMO=$OUT/demo
WORKTREE=build/gh-pages

say() { printf '\n== %s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# 1. Preconditions
SOURCE_SHA=local
if [ "$LOCAL" = 0 ]; then
  say "Checking the repository"
  [ -z "$(git status --porcelain)" ] || fail "uncommitted changes; commit (or stash) them first so the deploy matches a commit"
  git fetch -q "$REMOTE"
  [ "$(git rev-parse HEAD)" = "$(git rev-parse "$REMOTE/main")" ] || fail "HEAD is not $REMOTE/main; push or pull main first"
  SOURCE_SHA=$(git rev-parse --short HEAD)
fi
[ -x "$GODOT" ] || fail "Godot not found at $GODOT (set GODOT=/path/to/godot)"
"$GODOT" --version | grep -q '^4\.4\.' || fail "need Godot 4.4.x, found $("$GODOT" --version)"

# 2. Build
say "Exporting the Web preset to demo/"
rm -rf "$OUT"; mkdir -p "$DEMO"
"$GODOT" --headless --path . --export-release "Web" "$DEMO/index.html" > build/web-export.log 2>&1 \
  || { tail -20 build/web-export.log; fail "Godot export failed (full log: build/web-export.log)"; }
[ -s "$DEMO/index.pck" ] && [ -s "$DEMO/index.wasm" ] || fail "export produced no index.pck/index.wasm"

say "Adding the project page"
[ -s web/site/index.html ] || fail "web/site/index.html is missing"
cp -a web/site/. "$OUT/"
touch "$OUT/.nojekyll"

# 3. Verify
say "Verifying the build"
python3 -I - "$OUT" <<'PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
key = re.compile(rb"sk-proj-|sk-ant-|sk-[A-Za-z0-9_-]{20,}")
problems = []
for p in root.rglob("*"):
    if p.is_file():
        data = p.read_bytes()
        if key.search(data): problems.append(f"possible API key in {p}")
        if len(data) > 100 * 1024 * 1024: problems.append(f"{p} is over GitHub's 100 MB file limit")
for page in ("index.html", "demo/index.html", "demo/index.pck", "demo/index.wasm"):
    if not (root / page).is_file(): problems.append(f"missing {page}")
pck = (root / "demo" / "index.pck").read_bytes()
if b"recordings/knot_" in pck: problems.append("a recording ended up in index.pck")
if problems: print("\n".join(problems)); sys.exit(1)
print(f"index.pck: {len(pck)/1048576:.1f} MB; ok: no API keys, no recordings, all files under 100 MB")
PY

if [ "$PUSH" = 0 ]; then
  say "Built and verified in $OUT (nothing published). Preview: python3 -m http.server -d $OUT 8000"
  exit 0
fi

# 4. Commit to gh-pages and publish
say "Publishing to $REMOTE/$BRANCH"
cleanup() { git worktree remove --force "$WORKTREE" >/dev/null 2>&1 || true; git branch -D deploy-tmp >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
REMOTE_PAGES=$(git ls-remote "$REMOTE" "refs/heads/$BRANCH" | cut -f1)
git worktree add -q --detach "$WORKTREE"
(
  cd "$WORKTREE"
  git checkout -q --orphan deploy-tmp
  git rm -rq --cached . >/dev/null 2>&1 || true
  find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  cp -a "$ROOT/$OUT/." .
  git add -A
  git commit -q -m "Deploy Knot Solver web build ($SOURCE_SHA)"
)
git -C "$WORKTREE" push -q --force-with-lease="$BRANCH:${REMOTE_PAGES}" "$REMOTE" "HEAD:refs/heads/$BRANCH"
say "Deployed $SOURCE_SHA. GitHub Pages will update in a minute or two:"
echo "   https://udargit829.github.io/Knot_Solver/       (project page)"
echo "   https://udargit829.github.io/Knot_Solver/demo/  (demo)"
