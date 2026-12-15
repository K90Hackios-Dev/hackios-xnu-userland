#!/bin/bash
# Multisample resolve orientation as a pixel contract. An ordinary resolve preserves
# the memory row order of a coordinate probe; resolve_yinvert_mask reverses it. This
# needs no corpus. The two .ll files are beside this script, llvm-as assembles them,
# and air_metal_test draws them on llvmpipe because softpipe has no multisample resolve.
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
	echo "resolvecheck.sh: no llvm-as" >&2
	exit 1
fi

if [ -n "${AIR_METAL_TEST:-}" ]; then
	TEST=$AIR_METAL_TEST
elif [ -x "$ROOT/build/mesa-host-replay/air_metal_test" ]; then
	TEST=$ROOT/build/mesa-host-replay/air_metal_test
elif [ -x "$ROOT/build/mesa-host/build/src/gallium/drivers/freedreno/air_metal_test" ]; then
	TEST=$ROOT/build/mesa-host/build/src/gallium/drivers/freedreno/air_metal_test
else
	echo "resolvecheck.sh: no air_metal_test; run tools/air/mk-host.sh first" >&2
	exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
"$AS" -o "$WORK/resolve_probe_vertex.bc" "$ROOT/tools/air/resolve_probe_vertex.ll"
"$AS" -o "$WORK/resolve_probe_fragment.bc" "$ROOT/tools/air/resolve_probe_fragment.ll"
"$TEST" --draw-resolve-yinvert "$WORK/resolve_probe_vertex.bc" "$WORK/resolve_probe_fragment.bc"
