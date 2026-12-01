# patches/ (upstream commit ad23026)

Only the `net` and `netfilter` variants carry patches; the `stock` variant is upstream's tree unmodified.

| file | applies to | origin | licence |
|---|---|---|---|
| `linux/0001-kconfig-allow-CPUSETS-on-uniprocessor-kernels.patch` | Linux tree (arch/wasm, single CPU) | https://github.com/gregbell/linux-wasm-unk8s commit 44faf65f, unmodified. Upstream sets `CPUSETS` in `kw_smp.config` only; the single-CPU `net` kernel needs this | GPL-2.0 (Linux kernel) |
| `linux/0002-cpuset-define-the-UP-no-op-dl_rebuild_rd_accounting.patch` | Linux tree | the first half of the same fork's commit e0b28909, hunk unmodified, message shortened: a no-op `dl_rebuild_rd_accounting()` for single-CPU kernels with `CPUSETS`. The second half of that commit (a `get_vm_area()` stub for the BPF arena) is dropped: upstream at this commit removes the arena, and the `net` kernels do not set `BPF_SYSCALL` | GPL-2.0 |
| `0001-build-extra-frags.patch` (generated at build time by `in-container.sh`, copy kept here) | `pithings/unkernel` `kernel/build.sh` | this repository: adds `KW_EXTRA_FRAGS` so extra fragments are merged into both the single-CPU and the SMP kernel and checked by upstream's `check_config` | GPL-2.0-or-later (upstream's licence for the script) |

## The timer-tick patch of the 040e142 builds is not applied here

The `-tickfix` builds of the 040e142 generation carry `build/patches/linux-tickfix/0003-wasm-poll-the-timer-tick-from-cond_resched.patch`.
It is not in this generation. Upstream at ad23026 has its own commit, "sched: let an arch poll its pending interrupts in cond_resched()"
(`kernel/patches/linux/sched-let-an-arch-poll-its-pending-interrupts-in-con.patch` in upstream, with `kw_cond_resched_poll()` in arch/wasm), so
`__cond_resched()` polls pending interrupts there. Both do the same thing: `__cond_resched()` takes the pending timer and host interrupts, one call in 32
(the 0003 patch) or one call in `KW_RESCHED_POLL`, which is 128 and counted per CPU (upstream), and not with interrupts disabled or in interrupt context.
The evidence that the out-of-memory workload no longer hangs is by behaviour: the out-of-memory test (five rounds per boot) on the stock kernel at ad23026
(3 boots) and on the `net` kernel built without the 0003 patch (2 boots) ended every one of its 25 rounds with the offender killed and the machine answering.
The `-nomemcg` fragments and `config-delta/` of the 040e142 generation are not carried over.
