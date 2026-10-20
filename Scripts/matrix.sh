#!/usr/bin/env bash
# Real-file matrix: picks up to N real samples per type from Spotlight (read-only, nothing is copied
# into the repo), runs `konvert-cli matrix` on each into a temp dir (every format, then every ⇧⌥ tool as
# `tool:<id>` rows, incl. the OCR tools ocr-copy / ocr-txt / ocr-pdf for images and PDFs), writes a report with
# anonymised names (type + index + size only). Text results (read-qr, ocr-copy) are reported by length only, never
# their content. A tool with nothing to gain (already small, no QR code, no text, already searchable) is a "skip",
# not a failure. T17m outputs need nothing extra: AVIF/WebM/MKV/SDR MP4 slices and the Trim borders / Smaller PNG tools
# are offered (and so run) whenever the installed ffmpeg has their encoders; SDR MP4 runs only for HLG/PQ samples.
# Skips ~/Library, the private space, Arvana, Trash, dev folders.
#   Scripts/matrix.sh [--per-type 3] [--timeout 60] [--max-mb 150] [--report <file>] [--types "png pdf ..."]
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PER=3; TIMEOUT=60; MAXMB=150
REPORT="$HOME/projects/05_automations/sprint/outputs/t17/matrix.md"
TYPES="png jpg heic webp avif tiff gif bmp jp2 ico icns svg pdf docx doc rtf odt txt md html csv json py webarchive mp4 mov m4v webm mp3 m4a wav aiff flac"
while [[ $# -gt 0 ]]; do
  case $1 in
    --per-type) PER=$2; shift 2;; --timeout) TIMEOUT=$2; shift 2;; --max-mb) MAXMB=$2; shift 2;;
    --report) REPORT=$2; shift 2;; --types) TYPES=$2; shift 2;; *) echo "unknown flag $1" >&2; exit 2;;
  esac
done

"$ROOT/Scripts/swift.sh" build -c release --product konvert-cli >&2
CLI="$("$ROOT/Scripts/swift.sh" build -c release --show-bin-path)/konvert-cli"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/konvert-matrix.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
: > "$WORK/rows.jsonl"

# Excluded paths: Library, the private space (Jonas + Private, Zugangsdaten), external volumes, Arvana
# (any case), Trash, dependency/build/worktree folders.
EXCLUDE='/Library/|/Jonas[ ]?P[r]ivate|Zugangs|^/Volumes/|[Aa][Rr][Vv][Aa][Nn][Aa]|/\.Trash|/node_modules/|/\.build/|/_worktrees/|/\.git/|/\.venv/|/site-packages/'

for ext in $TYPES; do
  n=0
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    bytes=$(stat -f %z "$f"); (( bytes > 0 && bytes <= MAXMB * 1048576 )) || continue
    n=$((n + 1)); (( n <= PER )) || break
    echo "  $ext #$n ($bytes bytes)" >&2
    mkdir -p "$WORK/out"
    # stdout = one JSON row per format; exit status 1 just means "some failed".
    "$CLI" matrix "$f" --out "$WORK/out" --timeout "$TIMEOUT" --json 2>/dev/null \
      | python3 -I -c '
import sys, json
ext, idx, size, base = sys.argv[1:5]
for line in sys.stdin:
    try: r = json.loads(line)
    except ValueError: continue
    r.update(ext=ext, idx=int(idx), size=int(size))
    if "error" in r: r["error"] = r["error"].replace(base, "sample." + ext)
    print(json.dumps(r))
' "$ext" "$n" "$bytes" "$(basename "$f")" >> "$WORK/rows.jsonl" || true
    rm -rf "$WORK/out"
  done < <(mdfind -onlyin "$HOME" "kMDItemFSName == '*.$ext'c" 2>/dev/null | grep -Ev "$EXCLUDE" | sort -R | head -40)
done

mkdir -p "$(dirname "$REPORT")"
python3 -I - "$WORK/rows.jsonl" "$REPORT" "$TIMEOUT" <<'PY'
import sys, json, datetime, collections
rows = [json.loads(l) for l in open(sys.argv[1])]
report, timeout = sys.argv[2], sys.argv[3]
by = collections.OrderedDict()
for r in rows: by.setdefault(r["ext"], []).append(r)
def mb(n): return f"{n/1024:.0f} KB" if n < 1048576 else f"{n/1048576:.1f} MB"
out = [f"# T17 real-file matrix ({datetime.date.today()})", "",
       f"Samples from Spotlight (read-only, nothing copied), up to 3 per type, per-conversion timeout {timeout} s. "
       "Paths anonymised: type, sample index, size. Each conversion ran in its own child process.", ""]
files = {(r["ext"], r["idx"]) for r in rows}
oks = sum(1 for r in rows if r["ok"])
skips = sum(1 for r in rows if not r["ok"] and r.get("skipped"))
out += [f"**{len(by)} input types, {len(files)} sample files, {len(rows)} conversions and tool runs: {oks} ok, "
        f"{skips} skipped (nothing to gain), {len(rows)-oks-skips} failed.**", "",
        "| type | sample | in size | format | result | ms | out size / error |", "|---|---|---|---|---|---|---|"]
for ext, rs in by.items():
    for r in rs:
        res = "ok" if r["ok"] else "skip" if r.get("skipped") else "FAIL"
        det = (f"{r['bytes']} chars" if r["format"] in ("tool:read-qr", "tool:ocr-copy") else mb(r["bytes"])) if r["ok"] \
            else r.get("error", "").replace("|", "/")
        out.append(f"| {ext} | #{r['idx']} | {mb(r['size'])} | {r['format']} | {res} | {r['ms']} | {det} |")
fails = [r for r in rows if not r["ok"] and not r.get("skipped")]
out += ["", "## Failures", ""]
if not fails: out.append("None.")
groups = collections.OrderedDict()
for r in fails: groups.setdefault((r["ext"], r["format"], r.get("error", "")), []).append(r["idx"])
for (ext, fmt, err), idxs in groups.items():
    out.append(f"- {ext} to {fmt} (samples {', '.join('#'+str(i) for i in idxs)}): {err}")
open(report, "w").write("\n".join(out) + "\n")
print(f"wrote {report}")
PY
