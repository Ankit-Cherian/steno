#!/usr/bin/env bash
# Draws every picture in README.md and docs/guide.md again, from the app's own views and made-up
# sample data, and puts them in assets/1.2. Run it after a change to a screen they show.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

usage() {
  cat <<'USAGE'
Usage: scripts/draw-page-pictures.sh [folder]
       scripts/draw-page-pictures.sh --website folder

  folder     Where the pictures go. The default is assets/1.2.
  --website  Draw a set for other pages instead: every window, the menu bar panel and the
             overlay alone on a transparent background, at full quality. A list of them goes in
             the folder's README.md. These are large, so keep them out of the repository.

Set STENO_DERIVED_DATA to reuse a build folder. Needs Xcode and XcodeGen.
USAGE
}

SUITE=PagePictureTests VARIABLE=STENO_PAGE_PICTURES
case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  --website) [[ $# -eq 2 ]] || { usage >&2; exit 2; }; SUITE=WebsitePictureTests VARIABLE=STENO_WEBSITE_PICTURES; shift ;;
esac
case "${1:-}" in -*) usage >&2; exit 2 ;; esac
[[ $# -le 1 ]] || { usage >&2; exit 2; }
[[ "$(uname -s)" == Darwin ]] || { echo 'Error: the pictures can only be drawn on a Mac.' >&2; exit 1; }
cd "$ROOT"

mkdir -p "${1:-assets/1.2}"
OUTPUT="$(cd "${1:-assets/1.2}" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/steno-page-pictures.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/pictures"
# Test hosts can fail to launch from protected folders such as Desktop.
DERIVED_DATA="${STENO_DERIVED_DATA:-/private/tmp/steno-check-$(printf '%s' "$ROOT" | shasum -a 256 | cut -c1-12)/DerivedData}"
# The drawing copy has its own identity, so it is never taken for an installed Steno.
# shellcheck disable=SC2016
echo 'PRODUCT_BUNDLE_IDENTIFIER = io.stenoapp.steno.pictures.$(TARGET_NAME:rfc1034identifier)' > "$WORK/identity.xcconfig"

xcodegen generate --quiet
echo 'Building Steno and drawing the pictures…'
if ! env "TEST_RUNNER_$VARIABLE=$WORK/pictures" xcodebuild test -project Steno.xcodeproj -scheme Steno \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath "$DERIVED_DATA" -xcconfig "$WORK/identity.xcconfig" \
  -resultBundlePath "$WORK/result.xcresult" "-only-testing:StenoTests/$SUITE" \
  CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO > "$WORK/log" 2>&1; then
  grep -E 'error:|✘|failed' "$WORK/log" | head -40 >&2 || true
  echo 'Error: the pictures were not drawn. Nothing was changed.' >&2
  exit 1
fi
shopt -s nullglob
pictures=("$WORK"/pictures/*.png)
[[ ${#pictures[@]} -gt 0 ]] || { echo 'Error: the test ran but drew no pictures. Nothing was changed.' >&2; exit 1; }
cp "${pictures[@]}" "$OUTPUT/"
echo "Drew ${#pictures[@]} pictures in $OUTPUT:"
for picture in "${pictures[@]}"; do
  name="$(basename "$picture")"
  printf '  %-34s %s × %s, %s KB\n' "$name" "$(sips -g pixelWidth "$picture" | awk '/pixelWidth/ {print $2}')" \
    "$(sips -g pixelHeight "$picture" | awk '/pixelHeight/ {print $2}')" "$(( $(stat -f %z "$picture") / 1024 ))"
done

# The list in the folder's README, between two markers so the rest of it is kept.
if [[ "$SUITE" == WebsitePictureTests ]]; then
  python3 - "$OUTPUT" "$WORK/pictures/pictures.tsv" <<'PYTHON'
import pathlib, struct, sys
folder, notes = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").splitlines()
rows = []
for name, note in sorted(line.split("\t") for line in notes):
    data = (folder / name).read_bytes()
    width, height = struct.unpack(">II", data[16:24])
    rows.append(f"| `{name}` | {note} | {width} × {height} | {len(data) / 1e6:.1f} MB |")
start, end = "<!-- pictures: start -->", "<!-- pictures: end -->"
table = "\n".join([start, "| Picture | What it shows | Pixels | Size |", "| --- | --- | --- | --- |", *rows, end])
readme = folder / "README.md"
text = readme.read_text(encoding="utf-8") if readme.exists() else "# Pictures\n"
if start in text and end in text:
    text = text[:text.index(start)] + table + text[text.index(end) + len(end):]
else:
    text = text.rstrip() + "\n\n## The pictures\n\n" + table + "\n"
readme.write_text(text, encoding="utf-8")
PYTHON
fi
