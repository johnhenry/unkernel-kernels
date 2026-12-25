# patches/ (used by recipe/build.sh for any upstream commit; written against ad23026, timer poll once per 32 calls)

Every variant carries `linux-poll/`. The `net` and `netfilter` variants carry the two `linux/` patches as well. `sdk/` is for the SDK package, not a kernel.

| file | applies to | origin | licence |
|---|---|---|---|
| `linux-poll/0001-wasm-poll-the-timer-tick-once-per-32-calls-of-cond_resched.patch` | Linux tree (arch/wasm), every variant | this repository: `KW_RESCHED_POLL` in `arch/wasm/kernel/irq.c` from 128 to 32 (one line and its comment) | GPL-2.0 (Linux kernel) |
| `linux/0001-kconfig-allow-CPUSETS-on-uniprocessor-kernels.patch` | Linux tree (arch/wasm, single CPU) | https://github.com/gregbell/linux-wasm-unk8s commit 44faf65f, unmodified. Upstream sets `CPUSETS` in `kw_smp.config` only; the single-CPU `net` kernel needs this | GPL-2.0 (Linux kernel) |
| `linux/0002-cpuset-define-the-UP-no-op-dl_rebuild_rd_accounting.patch` | Linux tree | the first half of the same fork's commit e0b28909, hunk unmodified, message shortened: a no-op `dl_rebuild_rd_accounting()` for single-CPU kernels with `CPUSETS`. The second half of that commit (a `get_vm_area()` stub for the BPF arena) is dropped: upstream at this commit removes the arena, and the `net` kernels do not set `BPF_SYSCALL` | GPL-2.0 |
| `0001-build-extra-frags.patch` (needs upstream 7b3d700 or later) | `pithings/unkernel` `kernel/build.sh` | this repository: adds `KW_EXTRA_FRAGS` so extra fragments are merged into both the single-CPU and the SMP kernel and checked by upstream's `check_config` | GPL-2.0-or-later (upstream's licence for the script) |
| `sdk/0001-js-core-accept-a-NetBackend-object-with-worker-true-.patch` | `pithings/unkernel` `js/`, for the SDK package | the `js/` part of upstream pull request 23 by this repository's owner (closed, not merged), rebased onto upstream 0dbb368: `createKernel({ worker: true, net })` takes a `NetBackend` object. Its tests and documentation are in the pull request, not here | MIT (upstream's licence for its JavaScript) |

## `linux-poll`: why the poll is once per 32 calls

Upstream at ad23026 has "sched: let an arch poll its pending interrupts in cond_resched()" (`kernel/patches/linux/sched-let-an-arch-poll-its-pending-interrupts-in-con.patch`
in upstream, with `kw_cond_resched_poll()` in arch/wasm). `__cond_resched()` takes the pending timer and host interrupts one call in `KW_RESCHED_POLL`, which is 128 and counted per CPU,
and not with interrupts disabled or in interrupt context. The `-tickfix` builds of the 040e142 generation carried an earlier patch that did the same one call in 32
(`build/patches/linux-tickfix/0003-wasm-poll-the-timer-tick-from-cond_resched.patch`). This directory's patch changes only the number, to 32.

Why it was made: the first builds at ad23026 (release `vad23026`, with 128) were measured in a stress case on one machine: a guest with 256 MiB of memory, its page cache filled by
reading the files of a Python image through a file system served by the host, then a process allocating 215 MiB. The case ends with the allocation succeeding or the process
killed, or, sometimes, with the machine not answering (the host side reported it unhealthy after about 7 s). With the 128 builds that happened in 3 of 128 attempts (2 of 40 in
one series, 1 of 88 in another). With the 32 builds it happened in 0 of 180 attempts (18 runs of 10). The attempts of the two kernels were not interleaved, and 3 in 128 against 0 in 180 is
a small difference: the cause (the poll rate) is a hypothesis that those numbers support and do not prove. The out-of-memory test of the 040e142 generation (five rounds per boot)
also ran on the new builds: 9 boots (5 stock, 2 `net`, 2 `netfilter`), 45 rounds, every round ended with the offender killed and the machine answering.

The `-nomemcg` fragments and `config-delta/` of the 040e142 generation are not carried over.
