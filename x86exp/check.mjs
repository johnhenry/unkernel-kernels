#!/usr/bin/env node
// Checks of the x86exp workflow: does an x86-64 program run on the kernels built from upstream's draft pull request 100, and how fast
// is it compared with the same program run through QEMU user-mode (an aarch64 static qemu-x86_64 inside the guest)?
// Nothing here is a pass/fail gate for the workflow as a whole except that the script must run to its end; every result, good or bad,
// goes into the report and the job summary. Node 24 or later, no browser, no container runtime.
//
//   node check.mjs --kernels <dir> --fixtures <dir> [--report <file>]
//
// <dir> holds unkernel-<stock|net|netfilter>-<short>-x86exp.wasm; the fixtures dir holds busybox-amd64, qemu-x86_64-static (an aarch64
// static binary) and x86root.tar (a glibc root with dash, for a dynamically linked x86-64 program).
// There is no binfmt_misc registration for x86-64 in the guest: a program run by path goes to the kernel's own loader, which picks the
// CPU type from the ELF header; QEMU is only used when it is named on the command line.
//
//   stock       boot; checks (runs, stdin, exit status, fork and exec, mixed pipelines, a dynamic glibc program in a chroot);
//               timings of the same commands as native x86, through QEMU, and with the guest's own arm64 busybox; an out-of-memory
//               check with an x86 offender (128 MiB, rounds of a 200 MB variable)
//   net, netfilter   boot; the first checks only
// Environment: X86_REPS (3), QEMU_REPS (2; one more run only when the first took under 60 s), X86_TIMEOUT_S (300 per command),
//              X86_OOM_ROUNDS (3), X86_KINDS (stock,net,netfilter).
import { readFileSync, readdirSync, writeFileSync, appendFileSync } from "node:fs";
import { resolve, join } from "node:path";
import { cpus, totalmem } from "node:os";

const arg = (n) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : undefined; };
const dir = resolve(arg("--kernels") ?? ".");
const fx = resolve(arg("--fixtures") ?? ".");
const reportFile = arg("--report") ?? "x86exp-report.json";
const REPS = Number(process.env.X86_REPS ?? 3), QREPS = Number(process.env.QEMU_REPS ?? 2);
const TIMEOUT_MS = Number(process.env.X86_TIMEOUT_S ?? 300) * 1000;
const OOM_ROUNDS = Number(process.env.X86_OOM_ROUNDS ?? 3);
const KINDS = (process.env.X86_KINDS ?? "stock,net,netfilter").split(",");
const { createKernel } = await import("unkernel");

const report = { host: { cpus: cpus().length, model: cpus()[0]?.model, memGiB: Math.round(totalmem() / 2 ** 30) }, kernels: {}, problems: [] };
const summary = [];
const say = (line) => { console.log(line); summary.push(line); if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, line + "\n"); };
const save = () => writeFileSync(reportFile, JSON.stringify(report, null, 1));
const median = (a) => { const s = [...a].sort((x, y) => x - y); return s.length ? s[Math.floor(s.length / 2)] : null; };
const short = (s, n = 200) => String(s ?? "").replace(/\s+/g, " ").trim().slice(0, n);

async function run(vm, cmd, opts = {}) {
  const t = Date.now();
  try {
    const r = await vm.exec("sh", ["-c", cmd], { signal: AbortSignal.timeout(opts.timeoutMs ?? TIMEOUT_MS), ...opts });
    return { ms: Date.now() - t, out: r.stdout, err: r.stderr, code: r.exitCode, signal: r.signal };
  } catch (e) {
    return { ms: Date.now() - t, out: "", err: String(e?.message ?? e), code: null, signal: null, thrown: String(e?.code ?? e?.name ?? "error") };
  }
}
async function put(vm, path, bytes, mode = "644") {
  const r = await run(vm, `cat > ${path} && chmod ${mode} ${path}`, { input: bytes, timeoutMs: 120000 });
  return r.code === 0;
}

// the commands timed: $B is the program (a path, or the QEMU binary and a path), run with the same arguments in every variant
const WORKLOADS = [
  ["startup", "50 starts of `busybox true`, each a fork and exec from the guest's own shell", (B) => `i=0; while [ $i -lt 50 ]; do ${B} true; i=$((i+1)); done; echo done`],
  ["shloop", "the shell of busybox counts to 30000 (compute and shell builtins)", (B) => `${B} sh -c 'i=0; while [ $i -lt 30000 ]; do i=$((i+1)); done; echo $i'`],
  ["sha256", "sha256sum of 4 MiB piped in from the guest's own head", (B) => `head -c 4194304 /dev/zero | ${B} sha256sum`],
  ["gzip", "gzip of the numbers 1 to 200000 (about 1.3 MB of text), then sha256sum of the result (two programs in one pipeline)", (B) => `seq 1 200000 | ${B} gzip -c | ${B} sha256sum`],
  ["sort", "sort -rn of the numbers 1 to 50000, then sha256sum", (B) => `seq 1 50000 | ${B} sort -rn | ${B} sha256sum`],
];

async function timeOne(vm, B, id, cmdFn, reps, stopAfterMs) {
  const runs = [];
  for (let i = 0; i < reps; i++) {
    const r = await run(vm, cmdFn(B));
    runs.push(r);
    if (r.code !== 0 || (stopAfterMs && r.ms > stopAfterMs)) break;
  }
  const ok = runs.filter((r) => r.code === 0);
  return {
    ms: ok.map((r) => r.ms), medianMs: median(ok.map((r) => r.ms)), out: ok[0]?.out?.trim() ?? null,
    failed: runs.filter((r) => r.code !== 0).map((r) => ({ code: r.code, signal: r.signal, thrown: r.thrown, err: short(r.err), ms: r.ms })),
  };
}

async function checksFor(kind, file) {
  const K = (report.kernels[kind] = { file: file.split("/").pop(), bytes: readFileSync(file).length, checks: [], timings: {}, notes: [] });
  const check = (name, ok, detail = "") => { K.checks.push({ name, ok: Boolean(ok), detail: short(detail, 300) }); };
  say(`\n#### ${kind} kernel (${K.bytes.toLocaleString("en-US")} bytes)`);
  const t0 = Date.now();
  let vm;
  try {
    vm = await createKernel({ kernel: new Uint8Array(readFileSync(file)), memoryMiB: 1024, worker: true });
  } catch (e) { K.notes.push(`boot failed: ${short(e?.message ?? e)}`); say(`boot failed: ${short(e?.message ?? e)}`); report.problems.push(`${kind}: boot failed`); return; }
  K.bootMs = Date.now() - t0;
  try {
    const info = await run(vm, "uname -srm; command -v busybox; nproc; command -v chroot tar timeout; mkdir -p /tmp/x && echo tmp-ok");
    K.guest = short(info.out, 400);
    const armBB = (info.out.split("\n")[1] ?? "").trim() || "busybox";
    check("the guest's /tmp is writable", /tmp-ok/.test(info.out), info.out + info.err);
    const up1 = await put(vm, "/tmp/busybox", readFileSync(join(fx, "busybox-amd64")), "755");
    const up2 = await put(vm, "/tmp/qemu-x86_64", readFileSync(join(fx, "qemu-x86_64-static")), "755");
    check("the x86-64 busybox and the aarch64 qemu-x86_64 were copied into the guest", up1 && up2);
    if (!up1) return;

    const u = await run(vm, "echo \"$(uname -m) $(/tmp/busybox uname -m)\"");
    check("an x86-64 program runs by path, with no binfmt_misc entry (uname -m: guest, then x86-64 busybox)", u.out.trim() === "aarch64 x86_64", `${u.out} ${u.err} code=${u.code} signal=${u.signal}`);
    const bin = await run(vm, "cat /proc/sys/fs/binfmt_misc/status 2>&1; ls /proc/sys/fs/binfmt_misc 2>&1 | tr '\\n' ' '");
    K.notes.push(`binfmt_misc: ${short(bin.out)}`);
    const e = await run(vm, "/tmp/busybox sh -c 'echo hello-from-x86; exit 7'");
    check("output and exit status of an x86-64 program", e.out.trim() === "hello-from-x86" && e.code === 7, `${e.out} code=${e.code} ${e.err}`);
    const h = await run(vm, "/tmp/busybox sha256sum", { input: "hello" });
    check("an x86-64 program reads stdin (sha256sum of \"hello\")", h.out.startsWith("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"), h.out + h.err);
    const f = await run(vm, "/tmp/busybox sh -c '/tmp/busybox echo child-ok; /tmp/busybox sh -c \"exit 3\"; echo status=$?; (/tmp/busybox echo sub) | /tmp/busybox cat'");
    check("an x86-64 program forks and execs x86-64 programs, with a pipe between two of them", /child-ok\nstatus=3\nsub/.test(f.out), `${f.out} ${f.err}`);
    const x = await run(vm, "echo arm64-first | /tmp/busybox cat | tr a-z A-Z");
    check("arm64 and x86-64 programs in one pipeline (arm64 echo, x86-64 cat, arm64 tr)", x.out.trim() === "ARM64-FIRST", `${x.out} ${x.err}`);
    const cpu = await run(vm, "/tmp/busybox head -n 12 /proc/cpuinfo");
    K.notes.push(`/proc/cpuinfo as an x86-64 task sees it: ${short(cpu.out, 400)}`);
    const q = await run(vm, "/tmp/qemu-x86_64 /tmp/busybox uname -m");
    check("QEMU user-mode (aarch64 static qemu-x86_64, run explicitly) runs the same x86-64 busybox", q.out.trim() === "x86_64", `${q.out} ${q.err} code=${q.code}`);

    // a dynamically linked x86-64 program (glibc) in a chroot
    const tarOk = await put(vm, "/tmp/x86root.tar", readFileSync(join(fx, "x86root.tar")));
    const ex = tarOk ? await run(vm, "mkdir -p /tmp/x86root && tar -x -f /tmp/x86root.tar -C /tmp/x86root && cp /tmp/qemu-x86_64 /tmp/x86root/qemu-x86_64 && ls /tmp/x86root/bin /tmp/x86root/lib64 | tr '\\n' ' '", { timeoutMs: 120000 }) : { out: "", err: "tar not copied", code: 1 };
    check("a glibc root (dash, libc6) was unpacked in the guest", ex.code === 0, `${ex.out} ${ex.err}`);
    if (ex.code === 0) {
      const d = await run(vm, "chroot /tmp/x86root /bin/dash -c 'echo dynamic-ok; echo $0'");
      check("a dynamically linked x86-64 glibc program runs in a chroot (dash)", /dynamic-ok/.test(d.out), `${d.out} ${d.err} code=${d.code} signal=${d.signal}`);
      if (/dynamic-ok/.test(d.out)) {
        const dyn = (B) => `chroot /tmp/x86root ${B} /bin/dash -c 'i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done; echo $i'`;
        const nat = await timeOne(vm, "", "dynloop", dyn, REPS);
        K.timings.dynloop = { desc: "dash (dynamic glibc) counts to 20000 in a chroot", native: nat };
        if (kind === "stock") {
          const qq = await timeOne(vm, "/qemu-x86_64", "dynloop", dyn, QREPS, 60000);
          K.timings.dynloop.qemu = qq;
        }
      }
    }

    if (kind === "stock") {
      for (const [id, desc, fn] of WORKLOADS) {
        const T = (K.timings[id] = { desc });
        T.native = await timeOne(vm, "/tmp/busybox", id, fn, REPS);
        T.qemu = await timeOne(vm, "/tmp/qemu-x86_64 /tmp/busybox", id, fn, QREPS, 60000);
        T.arm64 = await timeOne(vm, `${armBB}`, id, fn, REPS);
        const same = T.native.out !== null && T.native.out === T.qemu.out;
        T.sameOutputNativeAndQemu = same;
        const r = (v) => (v.medianMs == null ? "failed" : `${(v.medianMs / 1000).toFixed(2)} s`);
        say(`- ${id}: native x86 ${r(T.native)}, QEMU ${r(T.qemu)}, guest arm64 busybox ${r(T.arm64)}; same output native and QEMU: ${same}${T.native.failed.length ? `; native failures: ${JSON.stringify(T.native.failed)}` : ""}${T.qemu.failed.length ? `; QEMU failures: ${JSON.stringify(T.qemu.failed)}` : ""}`);
      }
    } else {
      const T = await timeOne(vm, "/tmp/busybox", "shloop", WORKLOADS[1][2], 1);
      K.timings.shloop = { desc: WORKLOADS[1][1], native: T };
    }
    const dm = await run(vm, "dmesg 2>/dev/null | grep -i -E 'bug|warn|oops|panic|bad page|x86|kwemu|segfault|unhandled|Call trace' | tail -n 25");
    K.dmesgInteresting = dm.out.trim().split("\n").filter(Boolean);
    check("no BUG, WARNING, oops or unhandled fault in the guest's kernel log", !/BUG|WARNING|Oops|panic|Bad page|unhandled/i.test(dm.out), dm.out);
  } finally {
    await Promise.race([vm.stop(), new Promise((r) => setTimeout(r, 5000))]).catch(() => {});
  }
  const pass = K.checks.filter((c) => c.ok).length;
  say(`\n${pass} of ${K.checks.length} checks pass on ${kind} (boot ${K.bootMs} ms)`);
  for (const c of K.checks) say(`- ${c.ok ? "pass" : "FAIL"}: ${c.name}${c.ok ? "" : ` (${c.detail})`}`);
  for (const n of K.notes) say(`- note: ${n}`);
  save();
}

async function oomX86(file) {
  const K = report.kernels.stock;
  say("\n#### out-of-memory with an x86-64 offender (stock kernel, 128 MiB)");
  let vm;
  try { vm = await createKernel({ kernel: new Uint8Array(readFileSync(file)), memoryMiB: 128, worker: true }); } catch (e) { say(`boot failed: ${short(e?.message ?? e)}`); return; }
  const rounds = [];
  try {
    if (!(await put(vm, "/tmp/busybox", readFileSync(join(fx, "busybox-amd64")), "755"))) { say("could not copy the busybox"); return; }
    for (let i = 1; i <= OOM_ROUNDS; i++) {
      const r = await run(vm, `/tmp/busybox sh -c 'x=$(head -c 200000000 /dev/zero | /tmp/busybox tr "\\0" a); echo done=\${#x}'`, { timeoutMs: 180000 });
      const alive = await run(vm, "echo alive", { timeoutMs: 60000 });
      const killed = r.code === 137 || r.signal === 9;
      rounds.push({ round: i, code: r.code, signal: r.signal, finished: /done=/.test(r.out), killed, alive: alive.out.trim() === "alive", ms: r.ms, err: short(r.err, 120) });
    }
  } finally { await Promise.race([vm.stop(), new Promise((r) => setTimeout(r, 5000))]).catch(() => {}); }
  K.oomX86 = rounds;
  for (const r of rounds) say(`- round ${r.round}: ${r.finished ? "FINISHED (not killed)" : r.killed ? "offender killed" : `ended with code=${r.code} signal=${r.signal}`}, machine answers: ${r.alive}, ${(r.ms / 1000).toFixed(1)} s${r.err ? `, stderr: ${r.err}` : ""}`);
  save();
}

const files = {};
for (const kind of KINDS) { const f = readdirSync(dir).find((n) => new RegExp(`^unkernel-${kind}-[0-9a-f]+-(?:x86exp|edge)\\.wasm$`).test(n)); if (f) files[kind] = join(dir, f); }
if (!Object.keys(files).length) throw new Error(`no unkernel-*-x86exp.wasm in ${dir}`);
say(`### x86-64 on the draft kernels (runner: ${report.host.cpus} CPUs, ${report.host.model}, ${report.host.memGiB} GiB)`);
for (const [kind, file] of Object.entries(files)) {
  try { await checksFor(kind, file); } catch (e) { report.problems.push(`${kind}: ${short(e?.stack ?? e, 500)}`); say(`${kind}: the check script stopped: ${short(e?.stack ?? e, 500)}`); }
}
if (files.stock) { try { await oomX86(files.stock); } catch (e) { report.problems.push(`oom: ${short(e?.stack ?? e, 500)}`); } }
save();
process.exit(0);
