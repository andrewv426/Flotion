#!/bin/bash
# Renders one .flow file or a folder of .flow files to PNGs in an off-screen WKWebView,
# every step, light and dark, at 708 pt and 390 pt wide.
# Shows nothing on screen and never opens the user's database.
# With --motion it renders what plays between steps instead: frames through every change of step, light, 708 pt.
# With --point it renders rest plus one PNG per interactive lens part, light and dark.
# With --check it runs FigureChecks against comma-separated files/folders/markdown docs instead of rendering PNGs.
# Usage: Scripts/figures.sh [--motion | --point | --check] <file.flow or folder> [out folder]
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=render
APPEARANCES="light dark"
if [[ ${1:-} == --motion ]]; then
  export FLOTION_FIGURES_MOTION=1
  APPEARANCES=light
  shift
elif [[ ${1:-} == --point ]]; then
  export FLOTION_FIGURES_POINT=1
  shift
elif [[ ${1:-} == --check ]]; then
  MODE=check
  shift
fi

APP=.build/xcode/Build/Products/Debug/Flotion.app/Contents/MacOS/Flotion
[[ -x "$APP" ]] || { echo "build the app first (Scripts/verify.sh)" >&2; exit 2; }

if [[ $MODE == check ]]; then
  if [[ $# -ne 1 ]]; then
    echo "usage: Scripts/figures.sh --check <path[,path...]>" >&2
    exit 2
  fi
  FLOTION_CHECKS="$1" "$APP" -ApplePersistenceIgnoreState YES
  exit $?
fi

if [[ $# -ne 2 ]]; then
  echo "usage: Scripts/figures.sh [--motion | --point] <file.flow or folder> <out folder>" >&2
  exit 2
fi

IN=$1
OUT=$2
[[ -e "$IN" ]] || { echo "input not found: $IN" >&2; exit 2; }

mkdir -p "$OUT"
ABS_IN=$(cd "$(dirname "$IN")" && pwd)/$(basename "$IN")
ABS_OUT=$(cd "$OUT" && pwd)

for APPEARANCE in $APPEARANCES; do
  FLOTION_FIGURES="$ABS_IN" FLOTION_FIGURES_OUT="$ABS_OUT" FLOTION_APPEARANCE="$APPEARANCE" \
    "$APP" -ApplePersistenceIgnoreState YES >/dev/null 2>"$ABS_OUT/.figures-$APPEARANCE.log" || {
      cat "$ABS_OUT/.figures-$APPEARANCE.log" >&2
      rm -f "$ABS_OUT/.figures-$APPEARANCE.log"
      exit 1
    }
  rm -f "$ABS_OUT/.figures-$APPEARANCE.log"
done

ls -1 "$ABS_OUT"/*.png | wc -l | xargs -I{} echo "figures: wrote {} PNG(s) to $OUT"
