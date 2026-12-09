#!/usr/bin/env bash
# Runs INSIDE the build container (see build.sh). Usage: in-container.sh <stock|cgdev|net|netfilter|android|sdk|exp NAME>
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

if [ "$VARIANT" = gl ]; then
  # The guest GL renderer (virgl.mjs, virgl.wasm; issue #356): upstream's gl/ at $PIN plus patches/gl/ (pithings/unkernel#205's renderer side:
  # the KWGPU1 save and restore of GPU snapshots), built by upstream's own gl/wasm/build.sh in a worktree of its own. That script fetches its pinned
  # Emscripten release (gl/wasm/pins.sh: the archive emsdk installs, checked by sha256) and virglrenderer 1.3.0 (tag checked against its commit),
  # and needs meson, which dib-kernel-build:1 lacks: run it in the image of Dockerfile.gl (build.sh gl does).
  command -v meson >/dev/null || { echo "meson not found: the gl variant runs in the image of kernel-build/Dockerfile.gl (build.sh gl)" >&2; exit 1; }
  GLSRC=/work/gl-src
  if [ ! -e "$GLSRC/.git" ]; then
    log "prepare the renderer tree $GLSRC (upstream $PIN + patches/gl)"
    git -C "$SRC" worktree add -q --detach "$GLSRC" "$PIN"
    for p in "$KB"/patches/gl/*.patch; do
      [ -e "$p" ] || continue
      log "apply $(basename "$p")"
      git -C "$GLSRC" apply "$p"
    done
  fi
  cd "$GLSRC"
  echo "renderer tree: upstream $(git rev-parse HEAD) + $(ls "$KB"/patches/gl/*.patch 2>/dev/null | wc -l) patch(es); files changed: $(git status --porcelain | wc -l)"
  export KW_BUILD=/work/out-gl
  { (. gl/wasm/pins.sh; echo "emscripten $EMSCRIPTEN_VERSION ($EMSCRIPTEN_SHA256)"); echo "meson $(meson --version)"; echo "node $(node -v)"; } | tee /out/gl-toolchain-versions.txt
  gl/wasm/build.sh all
  mkdir -p /out/gl-wasm && cp "$KW_BUILD/gl-wasm/virgl.mjs" "$KW_BUILD/gl-wasm/virgl.wasm" /out/gl-wasm/
  ( cd /out/gl-wasm && sha256sum virgl.mjs virgl.wasm | tee SHA256SUMS; ls -l virgl.mjs virgl.wasm )
  log "DONE gl"; exit 0
fi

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
  # take upstream's release build of them (npm unkernel@0.3.0-261130-3ef745b, checked against the registry's integrity value). The app loads virgl.mjs and virgl.wasm for a
  # container made with --gpu (issue #333, docs/design/display.md section 9); it never uses kwvk-naga.wasm.
  NPMV=0.3.0-261130-3ef745b; NPMINTEGRITY="sha512-ukgZqrvkXCq6Z1vEx1c6lbxme8D87pvbTHEXZ9eAPqklg2GkoA6joi2IBydoV/2Z4MgYwPIJV8uOQY3FwDLIPA=="
  rm -rf /tmp/npmpkg && mkdir /tmp/npmpkg && curl -fsSL -o /tmp/npmpkg/p.tgz "https://registry.npmjs.org/unkernel/-/unkernel-$NPMV.tgz"
  [ "sha512-$(node -p 'require("crypto").createHash("sha512").update(require("fs").readFileSync("/tmp/npmpkg/p.tgz")).digest("base64")')" = "$NPMINTEGRITY" ] || { echo "npm unkernel@$NPMV: integrity mismatch" >&2; exit 1; }
  tar -xzf /tmp/npmpkg/p.tgz -C /tmp/npmpkg
  mkdir -p vendor/build/gl-wasm vendor/build/vk
  if ls "$KB"/patches/gl/*.patch >/dev/null 2>&1; then
    # Since issue #356 the renderer is ours: upstream's gl/ at $PIN plus patches/gl/, built by `build.sh gl` into /out/gl-wasm (its JavaScript
    # side, patches/sdk/0005, needs that renderer's exports). npm's package above still gives kwvk-naga.wasm.
    [ -f /out/gl-wasm/virgl.wasm ] && [ -f /out/gl-wasm/virgl.mjs ] || { echo "no /out/gl-wasm/virgl.{mjs,wasm}: run build.sh gl first" >&2; exit 1; }
    echo "virgl from build.sh gl: $(cd /out/gl-wasm && sha256sum virgl.mjs virgl.wasm | tr '\n' ' ')"
    cp /out/gl-wasm/virgl.mjs /out/gl-wasm/virgl.wasm vendor/build/gl-wasm/
  else
    cp /tmp/npmpkg/package/dist/virgl.mjs /tmp/npmpkg/package/dist/virgl.wasm vendor/build/gl-wasm/
  fi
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
  net|netfilter|cgdev|android)
    # fragments, merged in this order after kw_defconfig (and kw_smp.config): net.config [netfilter.config]; cgdev (the default kernel, issue #340): cgdev.config alone;
    # android (issue #355, a spike, never published): wasmdroid's android.config alone, over its kernel patches (patches/linux-android/)
    # No tick fix at this pin: upstream's own arch_cond_resched_poll() (sched-let-an-arch-poll-its-pending-interrupts-in-con.patch,
    # arch/wasm kw_cond_resched_poll) replaces our patches/linux-tickfix/0003 (kernel-build/patches/README.md).
    case "$VARIANT" in
      net)                FRAGS="net.config" ;;
      cgdev)              FRAGS="cgdev.config" ;;
      netfilter)          FRAGS="net.config netfilter.config" ;;
      android)            FRAGS="android.config" ;;
    esac
    export KW_BUILD=/work/out-$VARIANT KSRC=/work/ksrc-$VARIANT
    if [ ! -e "$KSRC/.git" ]; then
      log "prepare kernel tree $KSRC"
      git -C "$SRC/vendor/src/linux-wasm-kernel" worktree add -q -b "dib-$VARIANT" "$KSRC" kw-arm64-user
      # patches/linux/ (CPUSETS on one CPU) is for net and netfilter only: cgdev is upstream's tree plus its fragment (and linux-poll, below);
      # android takes patches/linux-android/ (wasmdroid's kernel changes ported to this pin) instead
      case "$VARIANT" in cgdev) PDIR= ;; android) PDIR=linux-android ;; *) PDIR=linux ;; esac
      [ -z "$PDIR" ] || for p in "$KB/patches/$PDIR"/*.patch; do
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

# apply_once TREE PATCH: `git am` PATCH onto TREE unless one of TREE's last 50 commits has its subject (the first line of it; a wrapped subject is
# matched by that line, a numbered `[PATCH 06/16]` as well): a volume that already holds the variant's tree is reused, and a change that a
# variant's own series already carries (android's linux-android/0006 is linux-kwinput/0002, the same file) is not applied twice.
apply_once() {
  local tree="$1" p="$2" subj recent
  subj="$(sed -n 's/^Subject: \[PATCH[^]]*\] //p' "$p" | head -1)"
  [ -n "$subj" ] || { echo "no subject in $p" >&2; exit 1; }
  recent="$(git -C "$tree" log --format=%s -n 50)"   # (not a pipe into grep -q: SIGPIPE fails the pipeline under pipefail)
  if printf '%s\n' "$recent" | grep -qF "$subj"; then
    echo "already applied in $tree: $subj"
  else
    log "apply $(basename "$(dirname "$p")")/$(basename "$p") to $tree"
    git -C "$tree" -c user.name=dib -c user.email=dib@localhost am "$p"
  fi
}

# Patches of the tree of EVERY variant (stock included), applied once (idempotent: by subject): patches/linux-poll/ (KW_RESCHED_POLL 128 -> 32;
# docs/design/kernel-sdk-upgrade.md section 14). The tree is the variant's worktree ($KSRC) or upstream's patched kernel tree.
POLLTREE="${KSRC:-$SRC/vendor/src/linux-wasm-kernel}"
if [ ! -d "$POLLTREE" ]; then   # `stock` in a volume that has no tree yet (the other variants made it above): upstream's own build creates it, the patch is applied on top and only what it touches is rebuilt
  log "no kernel tree yet: upstream's UP build first (creates vendor/src/linux-wasm-kernel and the toolchain)"
  KW_BUILD=$SRC/vendor/build kernel/build.sh kernel || true
fi
for p in "$KB"/patches/linux-poll/*.patch; do if [ -e "$p" ]; then apply_once "$POLLTREE" "$p"; fi; done
SUFFIX="${PIN:0:7}-poll32"

# Every variant but `stock` (which stays upstream's tree plus linux-poll: it is what the SDK package carries) takes, in this order, each patch once
# (by subject) onto its own tree:
#   patches/linux-kwinput/  (0001 issue #350: the keyboard's evdev buffer holds a burst; 0002 issue #366: `kwinput.touch=1` makes the tablet a
#                            one-finger touchscreen, wasmdroid's linux-android/0006 unchanged, so android skips it by subject)
#   patches/linux-kwfb/     (issue #359: kwfb reports the rows programs write)
#   patches/linux-upstream/ (issue #337: upstream fixes merged after the pin, #206 #207 #208 #215). `android` takes only 0004 (#215 as merged):
#                            its linux-android/0002 to 0004 are 0001 to 0003, and its first version of #215 was dropped for 0004 (issue #369)
#   patches/linux-general/  (issue #369: wasmdroid's general kernel patches, linux-android/0001 0005 0007 0014 0015 unchanged; not for `android`,
#                            whose linux-android/ has them already)
# The file name is `<variant>-ad23026-poll32-<PATCHSET>` (docs/KERNEL-BUILD.md section 18), not a suffix per patch directory: PATCHSET names this
# set of directories and is raised whenever a directory a published variant takes gains, loses or changes a patch. /out/patches-<name>.txt
# records what the tree holds (its commits on top of upstream's patched tree) and the sha256 of every patch file the variant took.
PATCHSET=r2
if [ "$VARIANT" != stock ]; then
  for p in "$KB"/patches/linux-kwinput/*.patch; do if [ -e "$p" ]; then apply_once "$KSRC" "$p"; fi; done
  for p in "$KB"/patches/linux-kwfb/*.patch; do if [ -e "$p" ]; then apply_once "$KSRC" "$p"; fi; done
  for p in "$KB"/patches/linux-upstream/*.patch; do
    [ -e "$p" ] || continue
    if [ "$VARIANT" = android ]; then case "$(basename "$p")" in 0004-*) ;; *) continue ;; esac; fi
    apply_once "$KSRC" "$p"
  done
  if [ "$VARIANT" != android ]; then
    for p in "$KB"/patches/linux-general/*.patch; do if [ -e "$p" ]; then apply_once "$KSRC" "$p"; fi; done
  fi
  SUFFIX="$SUFFIX-$PATCHSET"
fi
PATCHLIST="/out/patches-$VARIANT-$SUFFIX.txt"
{ echo "# unkernel-$VARIANT-$SUFFIX: upstream pithings/unkernel $PIN"
  echo "# commits of the kernel tree on top of upstream's patched tree (kw-arm64-user), oldest first:"
  git -C "$POLLTREE" log --reverse --format='%s' kw-arm64-user..HEAD 2>/dev/null || git -C "$POLLTREE" log --format='%s' -n 1
  echo "# patch files (kernel-build/patches/), sha256:"
  case "$VARIANT" in
    stock) dirs="linux-poll" ;;
    cgdev) dirs="linux-poll linux-kwinput linux-kwfb linux-upstream linux-general" ;;
    android) dirs="linux-android linux-poll linux-kwinput linux-kwfb linux-upstream" ;;
    *) dirs="linux linux-poll linux-kwinput linux-kwfb linux-upstream linux-general" ;;
  esac
  for d in $dirs; do ( cd "$KB/patches" && for f in "$d"/*.patch; do [ -e "$f" ] && sha256sum "$f"; done ); done
} > "$PATCHLIST"
cat "$PATCHLIST"

log "kernel/build.sh kernel (UP)"; kernel/build.sh kernel || echo "(bundle refresh deferred: the SMP kernel is built next; a real failure of the UP build stops the bundle below)"
log "kernel/build.sh smp";          kernel/build.sh smp
log "kernel/build.sh datadisk";     kernel/build.sh datadisk
log "kernel/build.sh base";         KW_BASE_OUT= kernel/build.sh base

OUT_WASM="$KW_BUILD/bundle/unkernel.wasm"
ls -l "$OUT_WASM"
cp "$OUT_WASM" "/out/unkernel-$VARIANT-$SUFFIX.wasm"
for k in kernel kernel-smp; do
  if [ -f "$KW_BUILD/$k/.config" ]; then cp "$KW_BUILD/$k/.config" "/out/config-$VARIANT-$SUFFIX-$k"; fi
done
( cd /out && sha256sum "unkernel-$VARIANT-$SUFFIX.wasm" | tee "unkernel-$VARIANT-$SUFFIX.wasm.sha256" )
log "DONE $VARIANT"
