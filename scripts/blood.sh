#!/usr/bin/env bash
# Build the Blood tools behind Reader and Copy Page as Markdown (blood/) into build/blood/.
# Needs Blood 0.0.24: ANGL_BLOOD, ~/.local/opt/blood-0.0.24/blood, the installer's ~/.blood/bin/blood, or the PATH.
# package.lock pins every dependency by content hash; the first build downloads them.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
blood=
for found in "${ANGL_BLOOD:-}" "$HOME/.local/opt/blood-0.0.24/blood" "$HOME/.blood/bin/blood" "$(command -v blood || true)"; do
  if [ -x "$found" ]; then blood="$found"; break; fi
done
if [ -z "$blood" ]; then echo "blood.sh: install Blood 0.0.24 (https://blood-lang.org)" >&2; exit 1; fi

mkdir -p "$root/build/blood"
for tool in markdown article; do
  cd "$root/blood/$tool"
  "$blood" pkg fetch
  "$blood" build "$tool.main" --release --opt z -o "$root/build/blood/angl-$tool"
done
