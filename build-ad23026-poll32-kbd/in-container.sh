#!/usr/bin/env bash
# Runs INSIDE the build container (see build.sh). Usage: in-container.sh <stock|cgdev|net|netfilter|sdk|exp NAME>
# Build tree lives in the named volume mounted at /work; artifacts go to /out.
set -euo pipefail
VARIANT="${1:?variant}"
EXPNAME="${2:-}"                         # for variant "exp": name of /expfrag/<name>.config (experimental, never published)
KB=/kb                                   # kernel-build/ mounted read-only
PIN=ad2302694d52105f94d9ea5afeaf92ad22deca12   # upstream main of 2026-11-30 (3ef745b = release v0.3.0-261130-3ef745b, plus one web/-only commit); ABI 4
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

if [ "$VARIANT" = sdk ]; then
  # The SDK package the app installs (vendor/unkernel-sdk/): upstream's JavaScript at $PIN plus pithings/unkernel#23 (NetBackend over a
  # MessagePort), i.e. branch js-worker-net-backend of the fork, which is upstream main merged with the PR. Built here, in the container, with
  # the exact tool versions below; dist/unkernel.wasm is the stock kernel bundle of THIS volume (run `build.sh stock` first), so that the
  # package carries a kernel built from the same commit.
  SDK_FORK=https://github.com/johnhenry/unkernel.git
  SDK_COMMIT=419779d874593437a39f8a6bef824f0c4a56296c      # app-sdk-ad23026-134: app-sdk-ad23026 (js-worker-net-backend at 9eb4504 = upstream main ad23026 merged into the PR 23 branch, plus the per-mount msize commit) plus upstream PR 134's snapshot() commit
  SDKDIR=/work/sdk
  BUNDLE="$SRC/vendor/build/bundle/unkernel.wasm"
  # The kernel the package carries as dist/unkernel.wasm (the app never boots it): the stock bundle of this volume, or, when the output directory holds
  # sdk-bundle.wasm, that file. The app's SDK carries the previous default's bytes (src/assets.ts SDK_BUNDLED_KERNEL), and a stock build on another host
  # is not bit for bit the same (vendor/unkernel/README.md), so a rebuild of the SDK alone copies the installed package's dist/unkernel.wasm there.
  if [ -f /out/sdk-bundle.wasm ]; then BUNDLE=/out/sdk-bundle.wasm; fi
  [ -f "$BUNDLE" ] || { echo "no stock bundle $BUNDLE: run build.sh stock first (or put the kernel to pack at spike/altkernels/kbuild-out/sdk-bundle.wasm)" >&2; exit 1; }
  echo "dist/unkernel.wasm will be: $(sha256sum "$BUNDLE")"
  if [ ! -d "$SDKDIR/.git" ]; then
    mkdir -p "$SDKDIR" && cd "$SDKDIR" && git init -q && git remote add origin "$SDK_FORK"
  fi
  cd "$SDKDIR"
  # a volume that holds an earlier SDK commit (or this one with patches applied) starts again from the commit (git fetch, no history needed beyond 50)
  git cat-file -e "$SDK_COMMIT^{commit}" 2>/dev/null || git fetch --depth 50 origin "$SDK_COMMIT"
  git checkout -q -f --detach "$SDK_COMMIT" && git clean -qfdx -e node_modules
  [ "$(git rev-parse HEAD)" = "$SDK_COMMIT" ] || { echo "SDK HEAD is not $SDK_COMMIT" >&2; exit 1; }
  # Our patches of the SDK's JavaScript (patches/sdk/, kernel-build/patches/README.md), on top of the fork commit; nothing is pushed anywhere.
  for p in "$KB"/patches/sdk/*.patch; do
    [ -e "$p" ] || continue
    log "apply $(basename "$p") to the SDK"
    git -c user.name=dib -c user.email=dib@localhost am -q "$p"
  done
  # the merged branch must differ from upstream main's kernel side by nothing: only js/, test/, docs, package.json
  git fetch -q --depth 50 "$REPO" "$PIN"
  echo "files that differ from upstream $PIN outside js/ test/ docs README .agents web/ package.json (fork commit plus patches/sdk):"
  git diff --name-only "$PIN" HEAD | grep -Ev '^(js/|test/|\.agents/|README\.md$|package\.json$)' || echo "  (none)"
  mkdir -p vendor/build/bundle && cp "$BUNDLE" vendor/build/bundle/unkernel.wasm
  # The guest GL renderer (virgl.mjs, virgl.wasm) and the Vulkan translator (kwvk-naga.wasm) need Emscripten and Rust, which this image does not have:
  # take upstream's release build of them (npm unkernel@0.3.0-261130-3ef745b, checked against the registry's integrity value). The app never uses them.
  NPMV=0.3.0-261130-3ef745b; NPMINTEGRITY="sha512-ukgZqrvkXCq6Z1vEx1c6lbxme8D87pvbTHEXZ9eAPqklg2GkoA6joi2IBydoV/2Z4MgYwPIJV8uOQY3FwDLIPA=="
  rm -rf /tmp/npmpkg && mkdir /tmp/npmpkg && curl -fsSL -o /tmp/npmpkg/p.tgz "https://registry.npmjs.org/unkernel/-/unkernel-$NPMV.tgz"
  [ "sha512-$(node -p 'require("crypto").createHash("sha512").update(require("fs").readFileSync("/tmp/npmpkg/p.tgz")).digest("base64")')" = "$NPMINTEGRITY" ] || { echo "npm unkernel@$NPMV: integrity mismatch" >&2; exit 1; }
  tar -xzf /tmp/npmpkg/p.tgz -C /tmp/npmpkg
  mkdir -p vendor/build/gl-wasm vendor/build/vk
  cp /tmp/npmpkg/package/dist/virgl.mjs /tmp/npmpkg/package/dist/virgl.wasm vendor/build/gl-wasm/
  cp /tmp/npmpkg/package/dist/kwvk-naga.wasm vendor/build/vk/
  export npm_config_update_notifier=false npm_config_fund=false npm_config_audit=false
  rm -rf node_modules dist
  npm install --no-save --no-package-lock --ignore-scripts obuild@0.4.45 typescript@7.0.2 @types/node@24.19.4 2>&1 | tail -3
  { node -v; npm -v; node_modules/.bin/tsc --version; echo "obuild $(node -p "require('./node_modules/obuild/package.json').version")"; } | tee /out/sdk-toolchain-versions.txt
  node_modules/.bin/tsc -p . 2>&1 | tail -5 || true
  node_modules/.bin/obuild 2>&1 | tail -25
  ls -l dist
  rm -f /out/unkernel-*.tgz
  npm pack --pack-destination /out 2>&1 | tail -3
  ( cd /out && for f in unkernel-*.tgz; do sha256sum "$f" | tee "$f.sha256"; ls -l "$f"; done )
  log "DONE sdk"; exit 0
fi

# Hook for extra config fragments (see patches/0001-build-extra-frags.patch); idempotent.
if ! grep -q KW_EXTRA_FRAGS kernel/build.sh; then
  perl -0pi -e 's/(\t\tfrags\+=\(kw_smp\.config\)\n\tfi\n)/$1\t# dib: extra fragments for both kernels (KW_EXTRA_FRAGS)\n\tfrags+=(\${KW_EXTRA_FRAGS:-})\n/' kernel/build.sh
  grep -q 'frags+=(${KW_EXTRA_FRAGS' kernel/build.sh
  git diff kernel/build.sh > /out/0001-build-extra-frags.patch
fi

# Upstream's base initramfs pins Alpine's busybox-static-1.37.0-r31.apk by sha256 at dl-cdn.alpinelinux.org, which has replaced it with -r32 (404 since about
# 2026-12; found by the build of issue #340). Seed vendor/downloads/ from a mirror that still has it; upstream's fetch_verified() then finds the file and checks the
# same pinned sha256, so the bytes are exactly upstream's pin or the build stops.
( . guest/base/pins.sh
  f="vendor/downloads/$BUSYBOX_STATIC_APK"
  if ! { [ -f "$f" ] && echo "$BUSYBOX_STATIC_SHA256  $f" | sha256sum -c --status; }; then
    mkdir -p vendor/downloads
    for m in "$BUSYBOX_STATIC_URL" "https://mirrors.edge.kernel.org/alpine/v$BUSYBOX_ALPINE/main/aarch64/$BUSYBOX_STATIC_APK"; do
      curl -fsSL -o "$f.part" "$m" && echo "$BUSYBOX_STATIC_SHA256  $f.part" | sha256sum -c --status && mv "$f.part" "$f" && echo "busybox-static from $m" && break
      rm -f "$f.part"
    done
  fi )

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
    export KW_BUILD=$SRC/vendor/build ;;   # default tree
  net|netfilter|cgdev)
    # fragments, merged in this order after kw_defconfig (and kw_smp.config): net.config [netfilter.config]; cgdev (the default kernel, issue #340): cgdev.config alone
    # No tick fix at this pin: upstream's own arch_cond_resched_poll() (sched-let-an-arch-poll-its-pending-interrupts-in-con.patch,
    # arch/wasm kw_cond_resched_poll) replaces our patches/linux-tickfix/0003 (kernel-build/patches/README.md).
    case "$VARIANT" in
      net)                FRAGS="net.config" ;;
      cgdev)              FRAGS="cgdev.config" ;;
      netfilter)          FRAGS="net.config netfilter.config" ;;
    esac
    export KW_BUILD=/work/out-$VARIANT KSRC=/work/ksrc-$VARIANT
    if [ ! -e "$KSRC/.git" ]; then
      log "prepare kernel tree $KSRC"
      git -C "$SRC/vendor/src/linux-wasm-kernel" worktree add -q -b "dib-$VARIANT" "$KSRC" kw-arm64-user
      # patches/linux/ (CPUSETS on one CPU) is for net and netfilter only: cgdev is upstream's tree plus its fragment (and linux-poll, below)
      [ "$VARIANT" = cgdev ] || for p in "$KB"/patches/linux/*.patch; do
        [ -e "$p" ] || continue
        git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost am "$p"
      done
      for f in $FRAGS; do cp "$KB/fragments/$f" "$KSRC/arch/wasm/configs/$f"; done
      git -C "$KSRC" add arch/wasm/configs
      git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost commit -q -m "dib: $VARIANT config fragments" || true
    fi
    export KW_EXTRA_FRAGS="$FRAGS" ;;
  exp)
    [ -n "$EXPNAME" ] && [ -f "/expfrag/$EXPNAME.config" ] || { echo "exp needs /expfrag/<name>.config" >&2; exit 2; }
    VARIANT="exp-$EXPNAME"
    export KW_BUILD=/work/out-$VARIANT KSRC=/work/ksrc-$VARIANT
    if [ ! -e "$KSRC/.git" ]; then
      log "prepare kernel tree $KSRC"
      git -C "$SRC/vendor/src/linux-wasm-kernel" worktree add -q -b "dib-$VARIANT" "$KSRC" kw-arm64-user
      for p in "$KB"/patches/linux/*.patch; do
        [ -e "$p" ] || continue
        git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost am "$p"
      done
      cp "/expfrag/$EXPNAME.config" "$KSRC/arch/wasm/configs/$VARIANT.config"
      git -C "$KSRC" add arch/wasm/configs
      git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost commit -q -m "dib: $VARIANT config fragment"
    fi
    export KW_EXTRA_FRAGS="$VARIANT.config" ;;
  *) echo "unknown variant $VARIANT" >&2; exit 2 ;;
esac

# Patches of the tree of EVERY variant (stock included), applied once (idempotent: by subject): patches/linux-poll/ (KW_RESCHED_POLL 128 -> 32;
# docs/design/kernel-sdk-upgrade.md section 14). The tree is the variant's worktree ($KSRC) or upstream's patched kernel tree.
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

# patches/linux-kwinput/ (issue #350: the kwinput keyboard's evdev buffer holds a burst): every variant but `stock`, which stays upstream's tree plus
# linux-poll (it is what the SDK package carries). Applied once (by subject) to the variant's own tree; the variant's files are named `...-poll32-kbd`.
if [ "$VARIANT" != stock ]; then
  for p in "$KB"/patches/linux-kwinput/*.patch; do
    [ -e "$p" ] || continue
    subj="$(sed -n 's/^Subject: \[PATCH\] //p' "$p" | head -1)"
    recent="$(git -C "$KSRC" log --format=%s -n 50)"
    if printf '%s\n' "$recent" | grep -qF "$subj"; then
      echo "already applied in $KSRC: $subj"
    else
      log "apply $(basename "$p") to $KSRC"
      git -C "$KSRC" -c user.name=dib -c user.email=dib@localhost am "$p"
    fi
  done
  SUFFIX="$SUFFIX-kbd"
fi

log "kernel/build.sh kernel (UP)"; kernel/build.sh kernel || echo "(bundle refresh deferred: the SMP kernel is built next; a real failure of the UP build stops the bundle below)"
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
