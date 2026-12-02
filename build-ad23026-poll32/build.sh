#!/usr/bin/env bash
# Host driver: reproduces a kernel variant inside Docker. Nothing from the network is executed on the host.
#   build-ad23026-poll32/build.sh [stock|net|netfilter] [--foreground]
# Output: out/unkernel-<variant>-ad23026-poll32.wasm (+ .sha256, config-*, toolchain-versions.txt)
# Build tree: named volume dib-kbuild-ad23026 (delete: docker volume rm dib-kbuild-ad23026).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJ="$(dirname "$HERE")"
OUT="$PROJ/out"
VARIANT="${1:-stock}"
FG="${2:-}"; LABEL="$VARIANT"
# One volume per upstream commit: in-container.sh refuses a tree at another commit.
IMG=dib-kernel-build:1; VOL="${DIB_VOL:-dib-kbuild-ad23026}"; NAME="dib-build-$LABEL"
mkdir -p "$OUT"
docker image inspect "$IMG" >/dev/null 2>&1 || docker build -t "$IMG" "$HERE"
docker volume create "$VOL" >/dev/null
if docker ps -q --filter name=dib-build- | grep -q .; then echo "a build is already running" >&2; exit 1; fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
# Only build-ad23026-poll32/ (ro), the output dir and the named volume are mounted. No credentials, not privileged.
args=(--name "$NAME" -v "$VOL:/work" -v "$HERE:/kb:ro" -v "$OUT:/out" "$IMG" bash -c "/kb/in-container.sh $VARIANT 2>&1 | tee /out/build-$LABEL.log")
if [ "$FG" = --foreground ]; then docker run --rm "${args[@]}"; else docker run -d "${args[@]}"; echo "started $NAME; tail -f $OUT/build-$LABEL.log"; fi
