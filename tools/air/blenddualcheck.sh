#!/bin/bash
# Dual-source blending as arithmetic: a hand-written fragment samples the ordinary
# texture into [[color(0), index(0)]] and writes a fixed second colour at index(1).
# llvm-as assembles the module and air_metal_test runs the same blend table over it.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)

if [ -n "${LLVM_AS:-}" ]; then
	AS=$LLVM_AS
elif command -v llvm-as >/dev/null 2>&1; then
	AS=$(command -v llvm-as)
elif [ -x /opt/homebrew/opt/llvm/bin/llvm-as ]; then
	AS=/opt/homebrew/opt/llvm/bin/llvm-as
elif [ -x /usr/local/opt/llvm/bin/llvm-as ]; then
	AS=/usr/local/opt/llvm/bin/llvm-as
else
	echo "blenddualcheck.sh: no llvm-as" >&2
	exit 1
fi

if [ -n "${AIR_METAL_TEST:-}" ]; then
	TEST=$AIR_METAL_TEST
elif [ -x "$ROOT/build/mesa-host-replay/air_metal_test" ]; then
	TEST=$ROOT/build/mesa-host-replay/air_metal_test
elif [ -x "$ROOT/build/mesa-host/build/src/gallium/drivers/freedreno/air_metal_test" ]; then
	TEST=$ROOT/build/mesa-host/build/src/gallium/drivers/freedreno/air_metal_test
else
	echo "blenddualcheck.sh: no air_metal_test; run tools/air/mk-host.sh first" >&2
	exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
"$AS" -o "$WORK/blend_dualsource_fragment.bc" "$ROOT/tools/air/blend_dualsource_fragment.ll"
"$TEST" --draw-blend-dual "$WORK/blend_dualsource_fragment.bc" blendDualSource
