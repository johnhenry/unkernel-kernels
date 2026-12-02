#!/usr/bin/env bash
# Runs INSIDE the build container (see build.sh). Usage: in-container.sh <stock|net|netfilter>
# Build tree lives in the named volume mounted at /work; artifacts go to /out.
set -euo pipefail
VARIANT="${1:?variant}"
KB=/kb                                   # build-ad23026-poll32/ mounted read-only
PIN=ad2302694d52105f94d9ea5afeaf92ad22deca12   # upstream main of 2026-11-30 (release v0.3.0-261130-3ef745b plus one commit that touches web/ only)
REPO=https://github.com/pithings/unkernel.git
SRC=/work/unkernel
JOBS="${JOBS:-$(nproc)}"
export JOBS
log() { printf '\n=== [%s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }

log "toolchain versions"
{ clang --version | head -1; ld.lld --version; zig version; node -v; cmake --version | head -1; ninja --version
  gcc --version | head -1; mke2fs -V 2>&1 | head -1 || true; } | tee /out/toolchain-versions.txt

if [ ! -d "$SRC/.git" ]; then
  log "clone upstream"
  mkdir -p "$SRC" && cd "$SRC" && git init -q && git remote add origin "$REPO"
  git fetch --depth 1 origin "$PIN"
  git checkout -q --detach FETCH_HEAD
fi
cd "$SRC"
[ "$(git rev-parse HEAD)" = "$PIN" ] || { echo "upstream HEAD is not $PIN" >&2; exit 1; }
echo "upstream commit: $(git rev-parse HEAD)"

# Hook for extra config fragments (see patches/0001-build-extra-frags.patch); idempotent.
if ! grep -q KW_EXTRA_FRAGS kernel/build.sh; then
  perl -0pi -e 's/(\t\tfrags\+=\(kw_smp\.config\)\n\tfi\n)/$1\t# dib: extra fragments for both kernels (KW_EXTRA_FRAGS)\n\tfrags+=(\${KW_EXTRA_FRAGS:-})\n/' kernel/build.sh
  grep -q 'frags+=(${KW_EXTRA_FRAGS' kernel/build.sh
  git diff kernel/build.sh > /out/0001-build-extra-frags.patch
fi

log "setup.sh --check"
./setup.sh --check

if [ ! -f zig-out/lib/libkwemu.a ]; then
  log "zig build kwemu (UP) + kwemu-smp"
  zig build -Dkwemu-jit=true -Dcpu=baseline
  zig build -Dkwemu-jit=true -Dkwemu-atomics=true -Dcpu=baseline --prefix vendor/build/kwemu-smp
fi
export KWEMU="$SRC/zig-out/lib/libkwemu.a" KWEMU_SMP="$SRC/vendor/build/kwemu-smp/lib/libkwemu.a"
export KW_RELEASE=1 KW_SMP=1

if [ "$VARIANT" != stock ] && [ ! -d "$SRC/vendor/src/linux-wasm-kernel" ]; then
  # the variants branch from upstream's patched kernel tree, which the first (stock UP) build creates together with the patched toolchain
  log "no kernel tree yet: stock UP build first (creates vendor/src/linux-wasm-kernel and the toolchain)"
  KW_BUILD=$SRC/vendor/build kernel/build.sh kernel
fi
case "$VARIANT" in
  stock)
    export KW_BUILD=$SRC/vendor/build ;;   # upstream's tree, unmodified
  net|netfilter)
    # fragments, merged in this order after kw_defconfig (and kw_smp.config): net.config [netfilter.config]
    # Upstream's own arch_cond_resched_poll() polls once per 128 calls; patches/linux-poll (applied to every variant below) makes it once per 32 (see patches/README.md).
    case "$VARIANT" in
      net)                FRAGS="net.config" ;;
      netfilter)          FRAGS="net.config netfilter.config" ;;
    esac
    export KW_BUILD=/work/out-$VARIANT KSRC=/work/ksrc-$VARIANT
    if [ ! -e "$KSRC/.git" ]; then
      log "prepare kernel tree $KSRC"
      git -C "$SRC/vendor/src/linux-wasm-kernel" worktree add -q -b "dib-$VARIANT" "$KSRC" kw-arm64-user
      for p in "$KB"/patches/linux/*.patch; do
        [ -e "$p" ] || continue
        git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost am "$p"
      done
      for f in $FRAGS; do cp "$KB/fragments/$f" "$KSRC/arch/wasm/configs/$f"; done
      git -C "$KSRC" add arch/wasm/configs
      git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost commit -q -m "dib: $VARIANT config fragments" || true
    fi
    export KW_EXTRA_FRAGS="$FRAGS" ;;
  *) echo "unknown variant $VARIANT" >&2; exit 2 ;;
esac

# Patches of the tree of EVERY variant (stock included), applied once (idempotent: by subject): patches/linux-poll/ (KW_RESCHED_POLL 128 -> 32).
# The tree is the variant's worktree ($KSRC) or upstream's patched kernel tree.
POLLTREE="${KSRC:-$SRC/vendor/src/linux-wasm-kernel}"
if [ ! -d "$POLLTREE" ]; then   # `stock` in a volume that has no tree yet (the other variants made it above): upstream's own build creates it, the patch is applied on top and only what it touches is rebuilt
  log "no kernel tree yet: upstream's UP build first (creates vendor/src/linux-wasm-kernel and the toolchain)"
  KW_BUILD=$SRC/vendor/build kernel/build.sh kernel || true
fi
for p in "$KB"/patches/linux-poll/*.patch; do
  [ -e "$p" ] || continue
  subj="$(sed -n 's/^Subject: \[PATCH\] //p' "$p" | head -1)"
  recent="$(git -C "$POLLTREE" log --format=%s -n 50)"   # (not a pipe into grep -q: SIGPIPE fails the pipeline under pipefail)
  if printf '%s\n' "$recent" | grep -qxF "$subj"; then
    echo "already applied in $POLLTREE: $subj"
  else
    log "apply $(basename "$p") to $POLLTREE"
    git -C "$POLLTREE" -c user.name=dib -c user.email=dib@localhost am "$p"
  fi
done
SUFFIX="${PIN:0:7}-poll32"

log "kernel/build.sh kernel (UP)";  kernel/build.sh kernel || echo "(bundle refresh deferred: the SMP kernel is built next; a real failure of the UP build stops the bundle below)"
log "kernel/build.sh smp";          kernel/build.sh smp
log "kernel/build.sh datadisk";     kernel/build.sh datadisk
log "kernel/build.sh base";         KW_BASE_OUT= kernel/build.sh base

OUT_WASM="$KW_BUILD/bundle/unkernel.wasm"
ls -l "$OUT_WASM"
cp "$OUT_WASM" "/out/unkernel-$VARIANT-$SUFFIX.wasm"
for k in kernel kernel-smp; do
  [ -f "$KW_BUILD/$k/.config" ] && cp "$KW_BUILD/$k/.config" "/out/config-$VARIANT-$SUFFIX-$k"
done
( cd /out && sha256sum "unkernel-$VARIANT-$SUFFIX.wasm" | tee "unkernel-$VARIANT-$SUFFIX.wasm.sha256" )
log "DONE $VARIANT"
