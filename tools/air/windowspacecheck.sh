#!/bin/bash
# The disabled viewport transform as a pixel contract: no homogeneous divide, framebuffer
# pixel coordinates, no clip-space clipping, and the viewport rectangle still clipping x/y.
# This needs no corpus. The two .ll files are beside this script; llvm-as assembles them
# and air_metal_test draws them once in each mode on softpipe.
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
	echo "windowspacecheck.sh: no llvm-as" >&2
	exit 1
fi

if [ -n "${AIR_METAL_TEST:-}" ]; then
	TEST=$AIR_METAL_TEST
elif [ -x "$ROOT/build/mesa-host-replay/air_metal_test" ]; then
	TEST=$ROOT/build/mesa-host-replay/air_metal_test
elif [ -x "$ROOT/build/mesa-host/build/src/gallium/drivers/freedreno/air_metal_test" ]; then
	TEST=$ROOT/build/mesa-host/build/src/gallium/drivers/freedreno/air_metal_test
else
	echo "windowspacecheck.sh: no air_metal_test; run tools/air/mk-host.sh first" >&2
	exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
"$AS" -o "$WORK/windowspace_vertex.bc" "$ROOT/tools/air/windowspace_vertex.ll"
"$AS" -o "$WORK/windowspace_red_fragment.bc" "$ROOT/tools/air/windowspace_red_fragment.ll"
"$TEST" --draw-windowspace "$WORK/windowspace_vertex.bc" "$WORK/windowspace_red_fragment.bc"
