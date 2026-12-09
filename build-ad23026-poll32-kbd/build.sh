#!/usr/bin/env bash
# Host driver: reproduces a kernel variant inside Docker. Nothing from the network is executed on the host.
#   kernel-build/build.sh [stock|cgdev|net|netfilter|sdk] [--foreground]   (cgdev: the app's default kernel, issue #340)
#   kernel-build/build.sh exp <name> [--foreground]   experimental: fragment spike/altkernels/exp-fragments/<name>.config (complete, replaces net.config), output unkernel-exp-<name>-<commit>.wasm; never for publication
# Output: spike/altkernels/kbuild-out/unkernel-<variant>-<commit>.wasm (+ .sha256, config-*, toolchain-versions.txt)
# then copy into vendor/kernels/ by hand (see README). Build tree: named volume dib-kbuild-ad23026 (delete: docker volume rm dib-kbuild-ad23026).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJ="$(dirname "$HERE")"
OUT="$PROJ/spike/altkernels/kbuild-out"
VARIANT="${1:-stock}"
EXPNAME=""; if [ "$VARIANT" = exp ]; then EXPNAME="${2:?usage: build.sh exp <name> [--foreground] (fragment: spike/altkernels/exp-fragments/<name>.config)}"; shift; fi
FG="${2:-}"; LABEL="$VARIANT${EXPNAME:+-$EXPNAME}"
EXPDIR="$PROJ/spike/altkernels/exp-fragments"; mkdir -p "$EXPDIR"
# One volume per upstream pin (in-container.sh refuses a tree at another commit): dib-kbuild holds the 040e142 trees, dib-kbuild-ad23026 the current pin.
IMG=dib-kernel-build:1; VOL="${DIB_VOL:-dib-kbuild-ad23026}"; NAME="dib-build-$LABEL"
mkdir -p "$OUT"
docker image inspect "$IMG" >/dev/null 2>&1 || docker build -t "$IMG" "$HERE"
docker volume inspect "$VOL" >/dev/null 2>&1 || docker volume create "$VOL" >/dev/null
if docker ps -q --filter name=dib-build- | grep -q .; then echo "a build is already running" >&2; exit 1; fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
# Only kernel-build/ (ro), the output dir and the named volume are mounted. No credentials, not privileged.
args=(--name "$NAME" -v "$VOL:/work" -v "$HERE:/kb:ro" -v "$EXPDIR:/expfrag:ro" -v "$OUT:/out" "$IMG" bash -c "/kb/in-container.sh $VARIANT $EXPNAME 2>&1 | tee /out/build-$LABEL.log")
if [ "$FG" = --foreground ]; then docker run --rm "${args[@]}"; else docker run -d "${args[@]}"; echo "started $NAME; tail -f $OUT/build-$LABEL.log"; fi
