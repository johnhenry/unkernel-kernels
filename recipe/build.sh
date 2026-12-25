#!/usr/bin/env bash
# Build recipe parameterised by the upstream commit (pithings/unkernel). Runs directly on a Linux host (the Edge workflow's
# runner), not in a container; the frozen per-commit recipes (build/, build-ad23026/, build-ad23026-poll32/) are unchanged.
#
#   UPSTREAM_COMMIT=<40 hex> recipe/build.sh <step> [variant]
#     fetch                     clone upstream at that commit into $WORK/unkernel
#     toolchain                 prerequisite check, then the patched wasm-ld (skipped when it is already there, e.g. restored from a cache)
#     variant stock|net|netfilter
#                               build one kernel (UP and SMP, bundled) and copy it to $OUT/unkernel-<variant>-<short>-edge.wasm
#     sdk-source                the SDK source only: upstream plus what SDK_PR names (fails when that does not apply or merge)
#     sdk                       build the SDK package (upstream's JavaScript at that commit, plus what SDK_PR names) into $OUT/unkernel-edge.tgz;
#                               needs the stock bundle, so `variant stock` first
#
# Environment: WORK (default ./work), OUT (default ./out), JOBS, UPSTREAM_REPO, and SDK_PR, what is added to upstream's JavaScript:
#   "patches" (patches/sdk/*.patch), the number of an upstream pull request to merge, or empty (nothing).
# Needs: clang/lld/llvm 22, Zig 0.16, Node >= 24, cmake, ninja, flex, bison, bc, m4, e2fsprogs, patch, perl, python3, git, gcc.
#
# What is applied to upstream, and what happens when it no longer applies:
#   patches/0001-build-extra-frags.patch   a two-line hook in kernel/build.sh (KW_EXTRA_FRAGS)
#   patches/linux-poll/*.patch             Linux tree, every variant
#   patches/linux/*.patch                  Linux tree, net and netfilter
#   patches/sdk/*.patch                    upstream's JavaScript, for the SDK package (SDK_PR=patches)
#   busybox_pin (below)                    the Alpine package in guest/base/pins.sh, when upstream's is no longer on the mirror
#   fragments/*.config                     merged after upstream's own configuration; upstream's check_config fails when an option is dropped
# A patch that does not apply stops the build with exit status 3 and an error annotation that names the patch and the tree.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
STEP="${1:?usage: recipe/build.sh fetch|toolchain|variant <stock|net|netfilter>|sdk}"
PIN="${UPSTREAM_COMMIT:?set UPSTREAM_COMMIT to the full commit hash}"
case "$PIN" in [0-9a-f]*) [ "${#PIN}" = 40 ] || { echo "UPSTREAM_COMMIT must be 40 hex digits" >&2; exit 2; } ;; *) echo "UPSTREAM_COMMIT must be 40 hex digits" >&2; exit 2 ;; esac
SHORT="${PIN:0:7}"
REPO="${UPSTREAM_REPO:-https://github.com/pithings/unkernel.git}"
WORK="$(mkdir -p "${WORK:-work}" && cd "${WORK:-work}" && pwd)"
OUT="$(mkdir -p "${OUT:-out}" && cd "${OUT:-out}" && pwd)"
SRC="$WORK/unkernel"
export JOBS="${JOBS:-$(nproc)}"
GITID=(-c user.name=edge-build -c user.email=edge-build@localhost)
log() { printf '\n=== [%s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
df_note() { printf 'disk: %s\n' "$(df -h --output=avail,used / | tail -1 | awk '{print $1" free, "$2" used on /"}')"; }

# apply_patches TREE LABEL PATCH...: git am each patch on TREE, naming the patch that fails. AM_FLAGS: further flags for git am.
apply_patches() {
  local tree="$1" label="$2" p
  shift 2
  for p in "$@"; do
    [ -e "$p" ] || continue
    if ! git -C "$tree" "${GITID[@]}" am -q ${AM_FLAGS:-} "$p" >/tmp/am.out 2>&1; then
      git -C "$tree" am --abort >/dev/null 2>&1 || true
      cat /tmp/am.out >&2
      echo "::error title=Patch no longer applies::${p#"$HERE"/} ($label) does not apply to $tree at upstream $PIN"
      exit 3
    fi
    echo "applied ${p#"$HERE"/} to $tree"
  done
}

fetch() {
  log "fetch upstream $PIN"
  rm -rf "$SRC"
  mkdir -p "$SRC" && cd "$SRC" && git init -q && git remote add origin "$REPO"
  git fetch -q --depth 1 origin "$PIN"
  git checkout -q --detach FETCH_HEAD
  [ "$(git rev-parse HEAD)" = "$PIN" ] || { echo "fetched $(git rev-parse HEAD), not $PIN" >&2; exit 1; }
  echo "upstream commit: $PIN ($(git log -1 --format=%cd --date=short))"
  echo "LINUX_BASE=$(sed -n 's/^LINUX_BASE=//p' kernel/build.sh)"
  echo "LLVM_COMMIT=$(sed -n 's/^LLVM_COMMIT=//p' kernel/build.sh)"
}

hook() {
  cd "$SRC"
  if grep -q KW_EXTRA_FRAGS kernel/build.sh; then return 0; fi
  if ! patch -p1 --dry-run -s <"$HERE/patches/0001-build-extra-frags.patch" >/tmp/hook.out 2>&1; then
    cat /tmp/hook.out >&2
    echo "::error title=Patch no longer applies::patches/0001-build-extra-frags.patch (the KW_EXTRA_FRAGS hook in kernel/build.sh) does not apply at upstream $PIN"
    exit 3
  fi
  patch -p1 -s <"$HERE/patches/0001-build-extra-frags.patch"
  echo "applied patches/0001-build-extra-frags.patch to kernel/build.sh"
}

# busybox_pin: Alpine keeps only the newest build of a package, so the file that upstream's guest/base/pins.sh names can be gone.
# This is the build that replaced it, used only while upstream still pins the old one. When Alpine moves on again, the
# download in `kernel/build.sh base` fails with a 404: update the three values (or drop this when upstream's pin works).
BUSYBOX_GONE=busybox-static-1.37.0-r32.apk
BUSYBOX_APK=busybox-static-1.37.0-r35.apk
BUSYBOX_SHA256=dccb891593802ade9f50584c5f88f1e7f3899e34bb13b4c5d9c56ee37441b0f8
busybox_pin() {
  cd "$SRC"
  grep -qxF "BUSYBOX_STATIC_APK=\"$BUSYBOX_GONE\"" guest/base/pins.sh || return 0
  sed -i -e "s/^BUSYBOX_STATIC_APK=.*/BUSYBOX_STATIC_APK=\"$BUSYBOX_APK\"/" \
    -e "s/^BUSYBOX_STATIC_SHA256=.*/BUSYBOX_STATIC_SHA256=$BUSYBOX_SHA256/" guest/base/pins.sh
  echo "guest/base/pins.sh: $BUSYBOX_APK instead of $BUSYBOX_GONE"
}

toolchain() {
  cd "$SRC"
  log "toolchain versions"
  { clang --version | head -1; ld.lld --version; zig version; node -v; cmake --version | head -1; ninja --version; gcc --version | head -1; } | tee "$OUT/toolchain-versions.txt"
  ./setup.sh --check
  if [ -x vendor/toolchain/bin/wasm-ld ]; then
    echo "patched wasm-ld present: $(ls -l vendor/toolchain/bin/wasm-ld)"
  else
    log "build the patched wasm-ld (kernel/build.sh toolchain)"
    kernel/build.sh toolchain
  fi
  df_note
}

kwemu() {
  cd "$SRC"
  if [ ! -f zig-out/lib/libkwemu.a ]; then
    log "zig build kwemu (UP) and kwemu-smp"
    zig build -Dkwemu-jit=true -Dcpu=baseline
    zig build -Dkwemu-jit=true -Dkwemu-atomics=true -Dcpu=baseline --prefix vendor/build/kwemu-smp
  fi
  export KWEMU="$SRC/zig-out/lib/libkwemu.a" KWEMU_SMP="$SRC/vendor/build/kwemu-smp/lib/libkwemu.a"
}

variant() {
  local V="$1" FRAGS="" TREE
  case "$V" in
    stock) ;;
    net) FRAGS="net.config" ;;
    netfilter) FRAGS="net.config netfilter.config" ;;
    *) echo "unknown variant $V" >&2; exit 2 ;;
  esac
  hook
  busybox_pin
  cd "$SRC"
  kwemu
  export KW_RELEASE=1 KW_SMP=1
  local BASE_TREE="$SRC/vendor/src/linux-wasm-kernel"
  if [ ! -d "$BASE_TREE" ]; then
    # upstream's tree (Linux plus its series) and everything the variants branch from is made by the first kernel build
    log "no kernel tree yet: upstream's UP build first"
    KW_SMP=0 KW_BUILD="$SRC/vendor/build" kernel/build.sh kernel
  fi
  if [ "$V" = stock ]; then
    export KW_BUILD="$SRC/vendor/build"
    TREE="$BASE_TREE"
  else
    export KW_BUILD="$WORK/out-$V" KSRC="$WORK/ksrc-$V"
    TREE="$KSRC"
    if [ ! -e "$KSRC/.git" ]; then
      log "prepare kernel tree for $V"
      git -C "$BASE_TREE" worktree add -q -b "edge-$V" "$KSRC" kw-arm64-user
      apply_patches "$KSRC" "$V kernel tree" "$HERE"/patches/linux/*.patch
      local f
      for f in $FRAGS; do cp "$HERE/fragments/$f" "$KSRC/arch/wasm/configs/$f"; done
      git -C "$KSRC" add arch/wasm/configs
      git -C "$KSRC" "${GITID[@]}" commit -q -m "edge: $V config fragments"
    fi
    export KW_EXTRA_FRAGS="$FRAGS"
  fi
  # the poll patch goes onto the tree of every variant, once (by subject: the variants branch from a base tree that may carry it already)
  local p subj recent
  for p in "$HERE"/patches/linux-poll/*.patch; do
    [ -e "$p" ] || continue
    subj="$(sed -n 's/^Subject: \[PATCH\] //p' "$p" | head -1)"
    recent="$(git -C "$TREE" log --format=%s -n 60)"
    if printf '%s\n' "$recent" | grep -qxF "$subj"; then
      echo "already applied in $TREE: $subj"
    else
      apply_patches "$TREE" "$V kernel tree" "$p"
    fi
  done
  log "kernel/build.sh kernel ($V, UP)";  kernel/build.sh kernel
  log "kernel/build.sh smp ($V)";         kernel/build.sh smp
  log "kernel/build.sh datadisk ($V)";    kernel/build.sh datadisk
  log "kernel/build.sh base ($V)";        KW_BASE_OUT= kernel/build.sh base
  local wasm="$KW_BUILD/bundle/unkernel.wasm" name="unkernel-$V-$SHORT-edge.wasm" k
  ls -l "$wasm"
  cp "$wasm" "$OUT/$name"
  for k in kernel kernel-smp; do
    [ -f "$KW_BUILD/$k/.config" ] && cp "$KW_BUILD/$k/.config" "$OUT/config-$V-$k"
  done
  (cd "$OUT" && sha256sum "$name" | tee "$name.sha256")
  df_note
  if [ "$V" != stock ]; then
    # only the output is kept: free the variant's build directory and tree before the next one
    git -C "$BASE_TREE" worktree remove --force "$KSRC"
    rm -rf "$KW_BUILD"
    df_note
  fi
  log "DONE $V"
}

# the SDK source: upstream at $PIN plus what SDK_PR names; done early, so that a patch or pull request that no longer fits fails the run in minutes
sdk_source() {
  local D="$WORK/sdk"
  cd "$SRC"
  rm -rf "$D"
  git worktree add -q --detach "$D" "$PIN"
  cd "$D"
  if [ "${SDK_PR:-}" = patches ]; then
    log "apply patches/sdk to the SDK source"
    # the history has the files the patches were written against, so that a patch whose surroundings moved can still be merged (-3)
    git fetch -q --unshallow origin 2>/dev/null || true
    AM_FLAGS=-3 apply_patches "$D" "SDK source" "$HERE"/patches/sdk/*.patch
  elif [ -n "${SDK_PR:-}" ]; then
    log "merge upstream pull request $SDK_PR into the SDK source"
    git fetch -q --unshallow origin
    git fetch -q origin "refs/pull/$SDK_PR/head"
    local PRHEAD
    PRHEAD="$(git rev-parse FETCH_HEAD)"
    echo "pull request $SDK_PR head: $PRHEAD"
    if ! git "${GITID[@]}" merge -q --no-edit "$PRHEAD" >/tmp/merge.out 2>&1; then
      local files
      files="$(git diff --name-only --diff-filter=U | tr '\n' ' ')"
      cat /tmp/merge.out >&2
      git merge --abort >/dev/null 2>&1 || true
      echo "::error title=SDK source does not merge::upstream pull request $SDK_PR (head ${PRHEAD:0:12}) does not merge onto upstream $PIN. Conflicts in: ${files:-none listed}"
      exit 4
    fi
    echo "files that differ from upstream $PIN outside js/ test/ docs README .agents web/ package.json:"
    git diff --name-only "$PIN" HEAD | grep -Ev '^(js/|test/|\.agents/|docs/|README\.md$|package\.json$|web/)' || echo "  (none)"
  fi
}

sdk() {
  local BUNDLE="$SRC/vendor/build/bundle/unkernel.wasm" D="$WORK/sdk"
  [ -f "$BUNDLE" ] || { echo "no stock bundle $BUNDLE: build the stock variant first" >&2; exit 1; }
  [ -d "$D" ] || sdk_source
  cd "$D"
  mkdir -p vendor/build/bundle && cp "$BUNDLE" vendor/build/bundle/unkernel.wasm
  # The guest GL renderer and the Vulkan translator need Emscripten and Rust: take the ones of the newest published unkernel package.
  log "guest GL renderer and Vulkan translator from the published package"
  local NPMV
  NPMV="$(npm view unkernel version)"
  rm -rf "$WORK/npmpkg" && mkdir -p "$WORK/npmpkg" && (cd "$WORK/npmpkg" && npm pack --silent "unkernel@$NPMV" >/dev/null && tar -xzf unkernel-*.tgz)
  mkdir -p vendor/build/gl-wasm vendor/build/vk
  cp "$WORK/npmpkg/package/dist/virgl.mjs" "$WORK/npmpkg/package/dist/virgl.wasm" vendor/build/gl-wasm/
  cp "$WORK/npmpkg/package/dist/kwvk-naga.wasm" vendor/build/vk/
  echo "gl-vk-from: unkernel@$NPMV" | tee "$OUT/sdk-gl-vk-from.txt"
  log "pnpm install and build"
  local PM
  PM="$(node -p "require('./package.json').packageManager || ''")"
  if [ -n "$PM" ]; then npm install -g --silent "${PM%%+*}" >/dev/null; fi
  pnpm --version
  pnpm install --frozen-lockfile
  local BASEV
  BASEV="$(node -p "require('./package.json').version")"
  npm pkg set "version=$BASEV-edge-$SHORT" >/dev/null
  pnpm build
  ls -l dist
  cmp dist/unkernel.wasm "$BUNDLE"
  rm -f "$OUT"/unkernel-*.tgz
  local T
  T="$(npm pack --silent --pack-destination "$OUT" | tail -1)"
  mv "$OUT/$T" "$OUT/unkernel-edge.tgz"
  { node -v; npm -v; pnpm --version; echo "package version: $BASEV-edge-$SHORT"; echo "added to upstream's JavaScript: ${SDK_PR:-nothing}"; } | tee "$OUT/sdk-toolchain-versions.txt"
  (cd "$OUT" && sha256sum unkernel-edge.tgz | tee unkernel-edge.tgz.sha256 && ls -l unkernel-edge.tgz)
  df_note
  log "DONE sdk"
}

case "$STEP" in
  fetch) fetch ;;
  toolchain) toolchain ;;
  variant) variant "${2:?variant}" ;;
  sdk-source) sdk_source ;;
  sdk) sdk ;;
  *) echo "unknown step $STEP" >&2; exit 2 ;;
esac
