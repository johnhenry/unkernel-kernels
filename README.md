# unkernel-kernels

Rebuilt kernels for [unkernel](https://github.com/pithings/unkernel) (Linux compiled to WebAssembly),
with the features containers need that the stock kernel leaves out, and the recipe that builds them.

| Kernel | What it is | Size |
|---|---|---|
| `unkernel-stock-tickfix` | The stock kernel plus one patch that fixes a hang when the guest runs out of memory. Nothing else changed | 10.1 MB |
| `unkernel-net-tickfix` | That fix, plus bridge devices; the `bpf` system call and cgroup BPF; keyrings; cgroup v2 `cpu`, `cpuset` and `memory` controllers. No netfilter, no seccomp | 11.6 MB |
| `unkernel-netfilter-tickfix` | Everything in `unkernel-net-tickfix`, plus netfilter: connection tracking, NAT, iptables (legacy) and nftables, bridge netfilter. No seccomp | 12.1 MB |
| `unkernel-net`, `unkernel-netfilter` (release `v040e142`) | The earlier builds, **without the fix. Superseded: do not use them where memory can run out** | 11.6 / 12.1 MB |
| `unkernel-stock-ad23026`, `unkernel-net-ad23026`, `unkernel-netfilter-ad23026` (release `vad23026`) | **Experimental**, for a newer unkernel: see [the section below](#experimental-kernels-for-a-newer-unkernel-upstream-commit-ad23026). They do not work with the SDK the other rows are for | 12.7 / 12.7 / 12.7 MB |
| `unkernel-stock-ad23026-poll32`, `unkernel-net-ad23026-poll32`, `unkernel-netfilter-ad23026-poll32` (release `vad23026-poll32`) | **Experimental**, the same three builds with one change, and **superseding the `vad23026` files**: see [the section below](#experimental-the-ad23026-kernels-with-the-timer-poll-once-per-32-calls-poll32) | 12.7 / 12.7 / 12.7 MB |
| `unkernel-cgdev-ad23026-poll32-r2`, `unkernel-net-ad23026-poll32-r2`, `unkernel-netfilter-ad23026-poll32-r2` (release `vad23026-poll32-r2`) | **Experimental**, the `-poll32` builds with patch set r2 (keyboard burst buffer, touch mode, framebuffer damage rows, four upstream fixes, general fixes), **superseding the `net`/`netfilter` `-poll32` files**: see [the section below](#experimental-patch-set-r2-on-the-ad23026-poll32-kernels--poll32-r2) | 12.7 / 12.7 / 12.7 MB |

Download them from the [releases](../../releases) (the `-tickfix` files are in `v040e142-tickfix`), or as OCI artifacts from
`ghcr.io/johnhenry/unkernel-kernels` (tags `stock-tickfix-040e142`, `net-tickfix-040e142`, `netfilter-tickfix-040e142`; one
`application/wasm` layer whose digest is the file's sha256). Checksums are in [`SHA256SUMS`](SHA256SUMS).

## Edge builds

An edge build is the stock, net and netfilter kernel built from the head of upstream unkernel, together with an SDK package built from the same commit, by the
[Edge workflow](.github/workflows/edge.yml) on GitHub's hosted runners. It runs weekly (Monday) and on request, and it publishes only when its own checks pass; a failed
scheduled run opens an issue in this repository that names the failed step. The first run of the workflow took about 1 hour 54 minutes for the build (52 minutes of it the patched linker, which is cached afterwards) and later ones about 32 minutes, plus about 3 minutes for the checks.
One run a week is enough because nothing here moves to a new upstream commit without a person choosing it.

**They are untested beyond the checks below and are not supported.** Use a pinned release (below) for anything that matters. An edge kernel is built on a hosted x86-64 runner, not in the arm64 container of the pinned releases, and is not byte-identical to a pinned build of the same commit.

| Kernel | Checks (Node, no browser, 1 CPU) |
|---|---|
| all three | boot; a command runs and its output and exit status come back; a program reads stdin; `uname`; two boots with 128 MiB of memory, each running a process out of memory five times: the offender is killed and the machine still answers |
| `net`, `netfilter` | a bridge and a veth pair can be created; the cgroup v2 controllers `memory`, `cpu`, `cpuset`, `pids` are listed; `memory.max` and `cpu.max` are accepted; a process over `memory.max` is killed twice in one boot and the machine still answers |
| `netfilter` | the legacy iptables tables, the targets `MASQUERADE`, `REDIRECT` and `DNAT`, and connection tracking are present (read from `/proc/net`; no rule is loaded) |

Not checked: browsers, containers, snapshots, anything with two or more CPUs, long-running or adversarial load, network traffic, security. The script is
[`tests/edge-check.mjs`](tests/edge-check.mjs); it needs only Node 24 or later and the SDK package of the same run.

**Which SDK.** An edge kernel works only with the SDK package built in the same run: `unkernel-edge.tgz`, an asset of the prerelease
[`edge`](../../releases/tag/edge) (`edge.json` and `SHA256SUMS` next to it). It is upstream's JavaScript at the same commit with [`recipe/patches/sdk/`](recipe/patches/sdk) applied (the run fails when
that no longer applies): a network backend object for a kernel in a worker, proposed upstream as pull request 23, which was closed without being merged. Its kernel is the stock build of the run, and its guest GL renderer and Vulkan translator are copied from the newest published `unkernel` package, not built here.
The interface between a kernel and its SDK changes between upstream commits, and an edge kernel of one week may not boot with the SDK of another.

**Pulling one.** Every kernel is an OCI artifact with one `application/wasm` layer; the annotation `org.opencontainers.image.revision` is the upstream commit.
Edge kernels also carry `org.opencontainers.image.created` (the upstream commit's date, so a rebuild writes the same manifest), `io.github.johnhenry.unkernel-kernels.abi` (what the kernel's exported `kw_abi_version()` returns) and `io.github.johnhenry.unkernel-kernels.host-interface-sha256` (SHA-256 of its sorted imports, each `module\0name\0kind`, joined by newlines). A client can tell from the manifest alone whether a kernel matches its SDK; `edge.json` carries the same two values per kernel. `node recipe/kernel-abi.mjs <kernel.wasm>` prints them for any file.

```sh
oras pull ghcr.io/johnhenry/unkernel-kernels:edge-net                  # rolling: the latest edge build of the net kernel (edge-stock, edge-netfilter likewise)
oras pull ghcr.io/johnhenry/unkernel-kernels:net-<short commit>-edge   # the same build under a tag that is written once and never moved
curl -LO https://github.com/johnhenry/unkernel-kernels/releases/download/edge/unkernel-edge.tgz
```

**How a pinned release differs.** A release such as `vad23026-poll32` is built by hand from a named upstream commit, its files and checksums are listed in its notes and in
[`SHA256SUMS`](SHA256SUMS), and it never changes. `edge-*` and the `edge` release are replaced by every published run (the `<kind>-<short commit>-edge` tags are not), they are not
listed in `SHA256SUMS`, and nothing is signed. The workflow writes no release or tag except `edge` (and the OCI tags named above).

**The recipe.** [`recipe/`](recipe) builds any upstream commit (`UPSTREAM_COMMIT=<hash> recipe/build.sh fetch|toolchain|variant <kind>|sdk`) with the same fragments and patches as
[`build-ad23026-poll32/`](build-ad23026-poll32), which stays as the record of that release. A patch that no longer applies stops the build and the error names it.

## Experimental: x86-64 programs on the kernel (`x86exp`)

Upstream has an open, unreviewed draft pull request (number 100) that adds a native x86-64 front end to the emulator: one kernel that runs arm64 and x86-64 programs side by side,
chosen per program from the ELF header, with no QEMU registration. The [x86exp workflow](.github/workflows/x86exp.yml) builds the stock, net and netfilter kernels and an SDK package
from the head of that pull request (with upstream pull request 23 merged into the SDK source, as for the edge build) with the unchanged [`recipe/`](recipe), on GitHub's hosted
runners, and then runs two jobs: the [edge checks](tests/edge-check.mjs), and [`x86exp/check.mjs`](x86exp/check.mjs), which runs an x86-64 static busybox and a dynamically linked
glibc shell and times the same commands natively on the kernel, through an aarch64 static `qemu-x86_64` run inside the guest, and with the guest's own arm64 busybox. The Debian
packages it uses are pinned by sha256 in the workflow. It never runs on a schedule, and a pull request run publishes nothing.

Measured by [run 47322225802](../../actions/runs/47322225802) (a hosted 4-CPU runner; the build took 30 minutes with the cached linker; the stock kernel is 13,847,529 bytes, against 12,781,837 for the edge build of upstream's head
at commit 2a585ee, built by the same recipe; medians of 3 runs natively and 2 through QEMU):

| command in the guest | native x86-64 | QEMU user-mode | guest's own arm64 busybox |
|---|---|---|---|
| 50 starts of `busybox true` | 0.07 s | 15.3 s | 0.03 s |
| shell counts to 30000 | 2.13 s | 9.66 s | 1.16 s |
| sha256sum of 4 MiB | 0.35 s | 1.11 s | 0.17 s |
| gzip of 1.3 MB of text, then sha256sum | 3.43 s | 3.47 s | 1.44 s |
| sort -rn of 50000 numbers, then sha256sum | 2.01 s | 6.77 s | 2.08 s |
| dash (glibc, dynamic) counts to 20000 in a chroot | 1.66 s | 6.72 s | not run |

Every native output equalled the QEMU output. The three kernels boot and pass the edge checks (including 5 out-of-memory rounds per boot), and an x86-64 offender is killed
by the out-of-memory killer with the machine still answering (3 of 3 rounds). One run on one runner, no other workloads; JIT warm-up, host noise and the choice of programs
all matter. Not tested: Python, Node, other x86-64 distributions' roots, i386, a browser.

The builds are published, when a run is asked to, only as the rolling tags `x86exp-stock`, `x86exp-net` and `x86exp-netfilter` (and `<kind>-<short commit>-x86exp`) and the
pre-release `x86exp`, never as `edge`, a pinned release or the latest release. They work only with the SDK package of the same run (`unkernel-x86exp.tgz`).

## Experimental: patch set r2 on the ad23026 `-poll32` kernels (`-poll32-r2`)

Release [`vad23026-poll32-r2`](../../releases/tag/vad23026-poll32-r2) and OCI tags `cgdev-ad23026-poll32-r2`, `net-ad23026-poll32-r2`, `netfilter-ad23026-poll32-r2`
hold three kernels built from upstream commit `ad2302694d52105f94d9ea5afeaf92ad22deca12` with the `-poll32` change plus patch set r2. Each kernel's
`patches-<variant>.txt` (in the release and in [`configs/ad23026-poll32-r2/`](configs/ad23026-poll32-r2)) lists every commit on top of upstream, oldest first,
and the sha256 of every patch file. In short:

- `linux-kwinput/0001`: room for a burst of keys in the keyboard's evdev buffer (a fast paste no longer loses keys).
- `linux-kwinput/0002`: `kwinput.touch=1` on the kernel command line makes the tablet a one-finger touchscreen (`INPUT_PROP_DIRECT`, `BTN_TOUCH`). Off by default.
- `linux-kwfb/0001`: the framebuffer reports which rows changed, so the host redraws only those.
- `linux-upstream/0001`–`0004`: upstream unkernel pull requests #206, #207, #208 and #215, merged upstream after `ad23026` and carried here as patches
  (a frozen cgroup can be snapshotted; `MADV_WIPEONFORK` pages are wiped after a restore; a user fault above `TASK_SIZE` is logged; per-CPU memory stays available on SMP when the page cache fills RAM).
- `linux-general/`: park points for kauditd and psimon, arm64's tagged-address ABI, `/proc/config.gz`, and two DRM fence fixes.

| File | What it is | Bytes | sha256 |
|---|---|---|---|
| `unkernel-cgdev-ad23026-poll32-r2.wasm` | Stock plus bpf(2) for cgroup device programs only (`CONFIG_BPF_CGDEV_ONLY`; no maps, no other program types), with r2 (`7.3.4+`) | 12,728,430 | `9c1db7e311c7bc1078b5f4c0daa5f9d6695a0af3ec619247531c6d9023bf6730` |
| `unkernel-net-ad23026-poll32-r2.wasm` | As `unkernel-net-ad23026-poll32.wasm`, with r2 (`7.3.4-dib-net+`) | 12,696,665 | `685656bbc87f39d0dacaeba9d59f5dfb74977de3538b9cf0a06e4390e5bb5331` |
| `unkernel-netfilter-ad23026-poll32-r2.wasm` | As `unkernel-netfilter-ad23026-poll32.wasm`, with r2 (`7.3.4-dib-netfilter+`) | 12,717,251 | `7bd43b45e4a53697480aab4a197e8dc70cac7ff55989c34b1e8f5dc3a8afecbb` |

The recipe is [`build-ad23026-poll32-r2/`](build-ad23026-poll32-r2) (`PATCHSET=r2 build.sh cgdev`, `net`, `netfilter`). The one-CPU configurations are unchanged from
`-poll32`; the SMP ones gain `CONTIG_ALLOC`, `MEMORY_ISOLATION` and `PAGE_BLOCK_MAX_ORDER=6` for #215.

## Experimental: the ad23026 kernels with the timer poll once per 32 calls (`-poll32`)

Release [`vad23026-poll32`](../../releases/tag/vad23026-poll32) and OCI tags `stock-ad23026-poll32`, `net-ad23026-poll32`, `netfilter-ad23026-poll32` hold the three kernels of the next
section again, built from the same upstream commit (`ad2302694d52105f94d9ea5afeaf92ad22deca12`) with the same fragments and patches and **one more patch**:
[`build-ad23026-poll32/patches/linux-poll/`](build-ad23026-poll32/patches/linux-poll) changes `KW_RESCHED_POLL` in `arch/wasm/kernel/irq.c` from 128 to 32, so that the kernel
looks at its timer and host interrupts once per 32 calls of `cond_resched()` instead of once per 128 (the `-tickfix` builds of 040e142 polled once per 32).
**They supersede the `vad23026` files** (`unkernel-{stock,net,netfilter}-ad23026.wasm`, OCI tags `stock-ad23026`, `net-ad23026`, `netfilter-ad23026`), which stay where they are, unchanged: those
could leave a guest that is close to out of memory not answering. In one stress case (a guest with 256 MiB of memory, its page cache filled by reading the files of a Python image through a file
system served by the host, then a process allocating 215 MiB), the host side reported the machine unhealthy after about 7 s in 3 of 128 attempts with the `vad23026` kernel (2 of 40, then 1 of 88) and in
0 of 180 attempts with the `-poll32` kernel, on one machine, one series after the other. That is a small difference; that the poll rate is the cause is a hypothesis these numbers support and do not prove.
The out-of-memory test of the 040e142 generation (five rounds per boot) also passed on them: 9 boots (5 stock, 2 `net`, 2 `netfilter`), 45 rounds, each ended with the offender killed and the machine answering.
Everything else in the compatibility notes below applies to them unchanged. They are experimental.

| File | What it is | Bytes | sha256 |
|---|---|---|---|
| `unkernel-stock-ad23026-poll32.wasm` | Upstream's kernel at that commit with the poll change only (`uname -r`: `7.3.4+`) | 12,691,515 | `a13b680c2a339995fe5d123131e55facb959e2e9e0b57610a0d62dd73338aa74` |
| `unkernel-net-ad23026-poll32.wasm` | As `unkernel-net-ad23026.wasm`, with the poll change (`7.3.4-dib-net+`) | 12,661,303 | `b5467c963fb585ead6691ae3b00b0325b6c3c828c29617b2a17af4c2fe8d6dd5` |
| `unkernel-netfilter-ad23026-poll32.wasm` | As `unkernel-netfilter-ad23026.wasm`, with the poll change (`7.3.4-dib-netfilter+`) | 12,683,125 | `b049a5dd79f95603c75430054005204f052fe57b82fa171a082e5788faae458c` |

The recipe is [`build-ad23026-poll32/`](build-ad23026-poll32) (`build.sh stock`, `net`, `netfilter`; the output names carry `-poll32`), and the final configurations are in
[`configs/ad23026-poll32/`](configs/ad23026-poll32) (identical to those of `configs/ad23026/`, plus the stock ones). Rebuilding the three over an existing tree gave the same sha256 each time (three builds of each).
A build from an empty volume was not repeated for this release.

## Experimental: kernels for a newer unkernel (upstream commit ad23026)

**Superseded by the `-poll32` builds above** (the files and tags of this section stay unchanged).

Release [`vad23026`](../../releases/tag/vad23026) and OCI tags `stock-ad23026`, `net-ad23026`, `netfilter-ad23026` hold three **experimental**
builds of upstream [`pithings/unkernel`](https://github.com/pithings/unkernel) at commit
[`ad2302694d52105f94d9ea5afeaf92ad22deca12`](https://github.com/pithings/unkernel/commit/ad2302694d52105f94d9ea5afeaf92ad22deca12)
(upstream main of 2026-11-30; Linux 7.3.4; the emulator ABI, `KW_ABI_VERSION`, is 4 there, where it was 2 at 040e142). They are additional files:
the 040e142 releases, tags and files above are unchanged.

| File | What it is | Bytes | sha256 |
|---|---|---|---|
| `unkernel-stock-ad23026.wasm` | Upstream's kernel at that commit, unmodified (`uname -r`: `7.3.4+`) | 12,691,517 | `9bec8fc6d6c51a189aea263458f3fcb0dbee3d7de9cfa564d7720c9778558363` |
| `unkernel-net-ad23026.wasm` | Stock plus cgroup v2 `cpu` (with `cpu.max`), `cpuset` and `memory` controllers on the single-CPU kernel, keyrings, and bpf(2) for cgroup device programs only (`7.3.4-dib-net+`) | 12,661,305 | `79c34c0bd0ad38c377b102b86f6489e6a6a616f21f87637a3013ec9a41689180` |
| `unkernel-netfilter-ad23026.wasm` | `net` plus legacy iptables, `REDIRECT` and bridge netfilter (`7.3.4-dib-netfilter+`) | 12,683,127 | `34ca41881d88eb638a1ecc2fcdf9cf160bcd349a5a74cdf4cf3afa59ae31cd7e` |

**Why the `net` and `netfilter` changes are smaller than before.** Upstream's `kw_defconfig` at this commit already has bridge, veth, netfilter, connection
tracking, nf_tables and NAT, and its multi-CPU config (`kw_smp.config`) already has the memory, cpu and cpuset controllers, keyrings and a bpf(2) for cgroup
device filters. The fragments in [`build-ad23026/fragments/`](build-ad23026/fragments) request only what the single-CPU kernel still lacks
(see the comments in them). The complete final configurations are in [`configs/ad23026/`](configs/ad23026) (single-CPU and SMP; there is no `.config` of the stock build here).

**Patches applied** (`net` and `netfilter` only; `stock` has none; see [`build-ad23026/patches/README.md`](build-ad23026/patches/README.md)):

- `linux/0001-kconfig-allow-CPUSETS-on-uniprocessor-kernels.patch`: upstream sets `CPUSETS` only in its multi-CPU config, and `CPUSETS` has `depends on SMP`; the patch drops that dependency so the single-CPU kernel can have the cpuset controller.
- `linux/0002-cpuset-define-the-UP-no-op-dl_rebuild_rd_accounting.patch`: with `CPUSETS` on a single-CPU kernel the code references `dl_rebuild_rd_accounting()`, whose definition sits under `#ifdef CONFIG_SMP`; the patch adds a no-op. An undefined kernel symbol becomes a WebAssembly import that the host has to stub.
- `0001-build-extra-frags.patch`: a two-line hook in upstream's `kernel/build.sh` (`KW_EXTRA_FRAGS`) so the extra fragments are merged into both the single-CPU and the SMP kernel and checked by upstream's own `check_config`.

**No timer-tick patch.** The `-tickfix` builds above add a patch so that the kernel polls its timer from `cond_resched()`. This generation does not carry it: upstream
has its own commit for the same purpose at this commit (`arch_cond_resched_poll()`, polling one call in 128 per CPU). The two were compared by reading and by behaviour:
the out-of-memory workload (five rounds per boot) ended with the offending process killed and the machine still answering in all 25 rounds, on the stock kernel (3 boots)
and on the `net` kernel (2 boots).

**Rebuild.** `build-ad23026/build.sh stock`, then `net` and `netfilter` (same method as [How they are built](#how-they-are-built); volume `dib-kbuild-ad23026`; same Dockerfile and toolchain:
clang and lld 22.1.8, Zig 0.16.0, Node 24.22.3). `net` and `netfilter` build on the tree the `stock` build creates. Rebuilding `net` and `netfilter` over an existing tree gave files
with the same sha256. As with the scripts above, these are copies with paths adjusted for this layout and have not been re-run from here.

**Compatibility, strictly.**

- These kernels work only with an SDK built from upstream at or after commit ad23026. They do **not** work with `unkernel@0.2.0-261119-040e142`: the host interface changed (the new kernels import functions that SDK does not provide).
- The kernels from the 040e142 releases above do not work with an SDK at or after ad23026: their base lacks the `kwbox` binary the newer SDK starts.
- bpf(2) in `net` and `netfilter` is upstream's `BPF_CGDEV_ONLY`: it loads, attaches, detaches and queries cgroup device programs (what runc and crun use), and loads a CGROUP_SKB program that does not touch its context. Every other bpf command, such as creating a map or loading any other program type, fails with `EINVAL`. The 040e142 `net` kernels had a full bpf(2); these do not.

**What was tested.** Under Node: boot, container runtime (crun with its default cgroup manager), network and out-of-memory tests, on the kernels they apply to; the `netfilter` kernel also ran a Kubernetes control plane with its pod-network, Services and NetworkPolicy tests.
In Chromium: a browser test suite, including taking and restoring a snapshot of a 2 GiB machine.
**Not tested:** Firefox or Safari; any long-running or adversarial load; any security review. Experimental means exactly that.

## The out-of-memory hang, and the fix

**What happened.** When the guest ran out of memory, the kernel could spin at 100 % of one core forever instead of killing
the process that used too much. The earlier `net` and `netfilter` builds here did it often, and this README used to say the
stock kernel did not. That was wrong: **the unmodified kernel shipped in the `unkernel` npm package does it too.** On an idle
machine, three boots of the stock kernel and three of the old `net` kernel, five out-of-memory rounds each: none of the six
finished (they hung after 0 to 4 rounds). It was first blamed on the memory controller; a build without it still hung.

**Why.** This port of Linux has no asynchronous interrupt delivery: the timer tick is polled only when a program traps
from user mode back into the kernel, and in the idle loop. A loop that stays inside the kernel never sees the tick, so the
scheduler is never asked to switch tasks. Direct reclaim, retrying an allocation that can only succeed once *another* task
runs (for example the reader of a full pipe), is such a loop. A profile of a hung kernel shows all of its time in
`do_shrink_slab < shrink_slab < shrink_node < do_try_to_free_pages < __alloc_pages_direct_reclaim < __alloc_pages_slowpath`,
and the console never prints `invoked oom-killer`: the kernel does not get as far as the out-of-memory killer.

**The fix.** One patch ([`build/patches/linux-tickfix/`](build/patches/linux-tickfix), also in [`docs/`](docs)): the kernel
polls its pending timer and host interrupts from `cond_resched()`, where it already offers to yield, one call in 32.

| Kernel | Boots that finished the test | Out-of-memory kills |
|---|---|---|
| stock, unmodified (npm package) | 0 of 3 on an idle machine; 1 of 9 under load | — |
| `unkernel-net` (old) | 0 of 3 on an idle machine; 1 of 14 under load | — |
| built without the memory controller, no fix | 2 of 5 | — |
| `unkernel-stock-tickfix` | 4 of 4, and 4 of 4 again in an independent run | 40 |
| `unkernel-net-tickfix` | 12 of 12 global, 4 of 4 memory-cgroup, 3 of 3 with two CPUs; 4 of 4 again in an independent run | 135 |
| `unkernel-netfilter-tickfix` | 12 of 12 global, 4 of 4 memory-cgroup, 3 of 3 with two CPUs; 4 of 4 again in an independent run | 135 |

No measurable cost: boot time and a find / pipe / shell-loop workload are within noise of the unpatched kernels. With the fix,
`memory.max` is enforced and a process that exceeds it is killed while the kernel carries on.

**Reproduce it** with only the npm package: [`docs/oom-hang-repro.mjs`](docs/oom-hang-repro.mjs)
(`npm i unkernel@0.2.0-261119-040e142; node oom-hang-repro.mjs 3 5`; add `KERNEL=/path/to/a-tickfix.wasm` to see it pass).

**What is not established.** Why reclaim keeps retrying instead of giving up was not traced inside the kernel: the explanation
rests on the profile, the missing out-of-memory message, and the patch curing every variant tried. Other kernel-only loops
(writeback throttling, compaction) may need the same treatment. Whether the poll belongs in `cond_resched()` or in the
idle / relax / interrupt-enable primitives is a question for the upstream maintainers.

## Compatibility: one SDK version only

These kernels are built from upstream commit
[`040e142`](https://github.com/pithings/unkernel/commit/040e142cd016da066ac018de60fcdcec3201fd24)
(tag `v0.2.0-261119-040e142`) and work with the npm package **`unkernel@0.2.0-261119-040e142`**.

The interface between an unkernel kernel and its JavaScript SDK is private and changes often. A kernel
from one commit may not boot with the SDK from another. Use these with exactly that SDK version, and
rebuild for any other.

## Using one

```js
import { createKernel } from "unkernel"; // 0.2.0-261119-040e142

const bytes = new Uint8Array(await (await fetch("unkernel-net-tickfix-040e142.wasm")).arrayBuffer());
const vm = await createKernel({ kernel: bytes, memoryMiB: 512 });
const r = await vm.exec("sh", ["-c", "uname -r; ip link add br0 type bridge && ip link show br0"]);
console.log(r.stdout); // 7.3.4-dib-net-tickfix+ …
```

Each file is a complete bundle like the stock `unkernel.wasm`: kernel, initramfs, command line, data-disk
template and the multi-CPU patch.

## What was tested

The feature checks below were made on 2026-11-20 on the earlier builds; the `-tickfix` builds have the same configuration plus the patch, and were re-run on 2026-11-21 against the project's kernel tests (bridge, veth, NAT, containers through an OCI runtime), which pass.

| Check | `net` | `netfilter` |
|---|---|---|
| Boots (about 35 ms); `uname -r` reports `7.3.4-dib-net+` / `7.3.4-dib-netfilter+` | yes | yes |
| Boots with 2 CPUs | yes | yes |
| `ip link add br0 type bridge` | yes | yes |
| Two network namespaces joined by veth pairs on a bridge: ping and a TCP exchange between them | yes | — |
| `cgroup.controllers` lists `cpuset cpu memory pids` | yes | yes |
| `memory.max` and `cpu.max` are accepted; `cpu.max` throttles | yes | — |
| A process exceeding `memory.max` is killed and the kernel carries on | yes with `-tickfix`; unreliable on the old builds | yes with `-tickfix`; unreliable on the old builds |
| `crun run` with its default cgroup manager (the device-cgroup BPF program loads) | yes | yes |
| `/proc/net/netfilter` present; MASQUERADE and DNAT rules load; a DNAT from `127.0.0.1:8080` reaches a server in another namespace across the bridge | no netfilter, by design | yes |
| Repeated NAT + conntrack + bridge traffic (25 rounds on 1 CPU, 15 on 2 CPUs) without a kernel trap | — | yes |

What else this does **not** establish:

- Nothing here was run in a browser. The same kernel binary runs there, but it was not tested there.
- The netfilter load test is short. unkernel's kernel stacks are small (16 KiB shadow stacks with no
  overflow detection); the author of the configuration this is based on left netfilter out for that
  reason. Deep netfilter paths under sustained load may still trap, and a trap ends the session.
- No long-running or adversarial testing, and no security review. There is still no seccomp.

## How they are built

Everything is in [`build/`](build): a Dockerfile and scripts that, inside a Linux container, clone
upstream at the pinned commit, apply the patches, merge a configuration fragment, and run upstream's
own build.

```
build/build.sh stock               # reproduces upstream's kernel (a control)
build/build.sh stock-tickfix       # stock + the out-of-memory fix
build/build.sh net-tickfix
build/build.sh netfilter-tickfix
build/build.sh net                 # the earlier builds, without the fix
build/build.sh netfilter
```

Output goes to `out/`. Needs Docker on arm64 or x86-64, about 6 GB of disk, and 15 to 20 minutes for
the first build (most of it a patched `wasm-ld`). Nothing from the network is executed on the host:
the build runs in a container that mounts only `build/` (read-only), `out/` and a named volume.

Toolchain used for the published binaries: Debian trixie (arm64), clang and lld 22.1.8, Zig 0.16.0,
Node 24.22.3.

> The scripts were run as part of a larger project and copied here with their paths adjusted for this
> layout (`out/` instead of that project's directories). The adjusted copies have not been re-run.
> `build/fragments/*-nomemcg.config` are kept as a documented negative result: a kernel without the
> memory controller still hung.

| Path | What |
|---|---|
| [`build/fragments/net.config`](build/fragments/net.config), [`netfilter.config`](build/fragments/netfilter.config) | The options requested |
| [`build/config-delta/`](build/config-delta) | What actually changed in the final configuration, against stock |
| [`configs/`](configs) | The complete final `.config` of each kernel (single-CPU and SMP), and of the stock rebuild |
| [`build/patches/`](build/patches) | Patches applied, with their origin |
| [`build/guest-tools/`](build/guest-tools) | How the static `ip`, `bridge`, `nft` and `iptables` used for testing were built |

The stock rebuild matched the published upstream kernel: same build banner and identical code
section, differing by 64 bytes overall.

## Credits

- [unkernel](https://github.com/pithings/unkernel) by Pooya Parsa and contributors: the kernel port,
  the emulator and the build system. These are builds of it, not a fork of its ideas.
- [gregbell/linux-wasm-unk8s](https://github.com/gregbell/linux-wasm-unk8s): the configuration this
  started from and two kernel patches, used unmodified (see [`build/patches/README.md`](build/patches/README.md)).
- The Linux kernel developers.

This repository is not affiliated with either project.

## Licence

The kernels are builds of the Linux kernel and of unkernel's kernel-side code, and are distributed
under the **GNU General Public License, version 2** ([`COPYING`](COPYING)). The corresponding source is
upstream unkernel at commit `040e142cd016da066ac018de60fcdcec3201fd24` (which pins its Linux source)
together with the patches, fragments and scripts in [`build/`](build). The scripts and fragments in
this repository are offered under the same licence.
