#!/usr/bin/env bash
# Host driver: reproduces a kernel variant inside Docker. Nothing from the network is executed on the host.
#   kernel-build/build.sh [stock|cgdev|net|netfilter|android|gl|sdk] [--foreground]   (cgdev: the app's default kernel, issue #340; android: a spike of issue #355, never published;
#                                     gl: the guest GL renderer virgl.mjs/virgl.wasm with patches/gl, issue #356, in the image of Dockerfile.gl; run before sdk)
#   kernel-build/build.sh exp <name> [--foreground]   experimental: fragment spike/altkernels/exp-fragments/<name>.config (complete, replaces net.config), output unkernel-exp-<name>-<commit>.wasm; never for publication
# Output: spike/altkernels/kbuild-out/unkernel-<variant>-<commit>.wasm (+ .sha256, config-*, toolchain-versions.txt)
# then copy into vendor/kernels/ by hand (see README). Build tree: named volume dib-kbuild-ad23026 (delete: docker volume rm dib-kbuild-ad23026).
# DIB_VOL=<volume> builds in another volume; DIB_TAG=<word> adds -<word> to the container's name (several builds on one host, each in its own volume).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJ="$(dirname "$HERE")"
OUT="$PROJ/spike/altkernels/kbuild-out"
VARIANT="${1:-stock}"
EXPNAME=""; if [ "$VARIANT" = exp ]; then EXPNAME="${2:?usage: build.sh exp <name> [--foreground] (fragment: spike/altkernels/exp-fragments/<name>.config)}"; shift; fi
FG="${2:-}"; LABEL="$VARIANT${EXPNAME:+-$EXPNAME}"
EXPDIR="$PROJ/spike/altkernels/exp-fragments"; mkdir -p "$EXPDIR"
# One volume per upstream pin (in-container.sh refuses a tree at another commit): dib-kbuild holds the 040e142 trees, dib-kbuild-ad23026 the current pin.
# DIB_NAME names the container (default dib-build-<variant>, plus -<DIB_TAG> when DIB_TAG is set), so that builds of different agents or issues on one host can be told apart.
IMG=dib-kernel-build:1; VOL="${DIB_VOL:-dib-kbuild-ad23026}"; NAME="${DIB_NAME:-dib-build-$LABEL${DIB_TAG:+-$DIB_TAG}}"
mkdir -p "$OUT"
docker image inspect "$IMG" >/dev/null 2>&1 || docker build -t "$IMG" "$HERE"
# gl: the same image plus meson (Dockerfile.gl), tagged apart so the kernel image stays as it is (delete: docker image rm dib-kernel-build-emsdk:1)
if [ "$VARIANT" = gl ]; then
  docker image inspect dib-kernel-build-emsdk:1 >/dev/null 2>&1 || docker build -t dib-kernel-build-emsdk:1 --build-arg BASE="$IMG" -f "$HERE/Dockerfile.gl" "$HERE"
  IMG=dib-kernel-build-emsdk:1
fi
docker volume inspect "$VOL" >/dev/null 2>&1 || docker volume create "$VOL" >/dev/null
# one build per volume at a time (a build in another volume, e.g. another DIB_VOL, may run beside it)
if docker ps -q --filter "volume=$VOL" | grep -q .; then echo "a build is already running in volume $VOL" >&2; exit 1; fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
# Only kernel-build/ (ro), the output dir and the named volume are mounted. No credentials, not privileged.
args=(--name "$NAME" -v "$VOL:/work" -v "$HERE:/kb:ro" -v "$EXPDIR:/expfrag:ro" -v "$OUT:/out" "$IMG" bash -c "/kb/in-container.sh $VARIANT $EXPNAME 2>&1 | tee /out/build-$LABEL.log")
if [ "$FG" = --foreground ]; then docker run --rm "${args[@]}"; else docker run -d "${args[@]}"; echo "started $NAME; tail -f $OUT/build-$LABEL.log"; fi
