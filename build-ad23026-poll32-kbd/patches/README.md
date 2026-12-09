# patches/

At the current pin (upstream `ad23026`, ticket #294) every variant carries `linux-poll/` (the tick poll, `stock` included); every variant but `stock` carries `linux-kwinput/` (issue #350); only `net` and `netfilter` carry `linux/`. `sdk/` patches the SDK's JavaScript (`build.sh sdk`), not a kernel.

| file | applies to | origin | licence |
|---|---|---|---|
| `linux/0001-kconfig-allow-CPUSETS-on-uniprocessor-kernels.patch` | Linux tree (arch/wasm UP) | https://github.com/gregbell/linux-wasm-unk8s commit 44faf65f (fetched as `.../commit/44faf65f.patch`), unmodified. Upstream sets `CPUSETS` in `kw_smp.config` only; the UP `net` kernel needs this | GPL-2.0 (Linux kernel) |
| `linux/0002-cpuset-define-the-UP-no-op-dl_rebuild_rd_accounting.patch` | Linux tree | the FIRST HALF of the same fork's commit e0b28909, hunk unmodified, message shortened: a UP no-op `dl_rebuild_rd_accounting()` (CPUSETS on UP). The second half (a `get_vm_area()` stub for the BPF arena) is dropped: upstream's "bpf: leave arena maps out with a flat vmalloc" removes the arena, and the `net` kernels no longer set `BPF_SYSCALL` | GPL-2.0 |
| `linux-poll/0001-wasm-poll-the-timer-tick-once-per-32-calls-of-cond_resched.patch` | Linux tree, every variant | this repo (ticket #294; docs/design/kernel-sdk-upgrade.md section 14): upstream's `KW_RESCHED_POLL` 128 becomes 32 | GPL-2.0 |
| `linux-kwinput/0001-wasm-kwinput-room-for-a-burst-of-keys-in-the-keyboard-s-evdev-buffer.patch` | Linux tree (upstream's `drivers/input/kwinput.c`), every variant but `stock`; the output name gets `-kbd` | this repo (issue #350, 2026-12-08): `input_set_events_per_packet(kbd, 256)` in `kwinput_init()`, so each evdev reader of kwinput's keyboard gets 2048 events (8 packets) instead of the minimum 64; a burst of 16 key presses sent at once overflowed the old buffer and evdev dropped every unread event. One call and a comment; the mouse and the tablet keep the estimate (128 events each). Applied once (by subject) by `in-container.sh`. Not proposed upstream yet | GPL-2.0 |
| `sdk/0001-sdk-worker-mode-skips-a-frame-whose-pixels-did-not-change.patch` | the SDK's JavaScript at the fork commit `build.sh sdk` clones (`js/core/display.ts`, `worker-shared.ts`, `worker-serve.ts`) | this repo (issue #349, 2026-12-08): the worker compares each frame with the last one it sent (`samePicture()`, every 32-bit pixel) and skips an equal one, on the shared transport (against the last published slot) and with messages (against a kept copy), so `frameSeq` counts frames with new pixels. Applied with `git am` on top of the fork commit at every `sdk` build; nothing is pushed to the fork. Not proposed upstream yet | MIT (the SDK's licence) |
| `0001-build-extra-frags.patch` (generated at build time by `in-container.sh`, copy kept here) | `pithings/unkernel` `kernel/build.sh` | this repo: adds `KW_EXTRA_FRAGS` so extra fragments are merged into BOTH the UP and SMP kernels and checked by upstream's `check_config`. Still applies unchanged at ad23026 (the same two-line hook) | GPL-2.0-or-later (upstream's licence for the script) |

`guest-tools/iproute2-static-linkutil.pl` is a test-tool patch (static `ip` cannot `dlsym` its built-in link types); not part of any kernel.

## Removed at the ad23026 pin

`linux-tickfix/0003-wasm-poll-the-timer-tick-from-cond_resched.patch` (written 2026-11-21 for this repository, drafted as an upstream report in docs/upstream/oom-hang.md; still in git history). Upstream
now carries its own fix, "sched: let an arch poll its pending interrupts in cond_resched()" (`kernel/patches/linux/sched-let-an-arch-poll-its-pending-interrupts-in-con.patch`, "Based on a patch by John Henry",
pithings/unkernel issue 6) with `kw_cond_resched_poll()` in arch/wasm's irq.c. Read side by side, they do the same thing: `__cond_resched()` takes the pending timer and host interrupts, one call in 32 (ours) or in `KW_RESCHED_POLL`
(upstream: 128, per CPU, `raw_cpu_inc_return`), and not with interrupts disabled or in interrupt context. The proof is behavioural: `tests/integration/oom-regression.test.ts` runs the memory-exhaustion workload five times per boot on
the stock kernel at ad23026 (3 boots) and on the `net` kernel built without our patch (2 boots): every round ends with the offender killed and the machine answering (docs/design/kernel-sdk-upgrade.md).

`linux/0002` of the 040e142 pin (both halves) and the `net-nomemcg` / `netfilter-nomemcg` fragments (a negative result of the tick-fix investigation) are removed too; `config-delta/` described the 040e142 builds and is regenerated from `spike/altkernels/kbuild-out/config-*` when needed.
