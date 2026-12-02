#!/usr/bin/env node
// Checks of the Edge workflow: boots each kernel it built and tests it with the SDK it built (the package `unkernel`, installed
// from the tarball of the same run; nothing else is needed). Node 24 or later, no browser, no container runtime.
//
//   node edge-check.mjs --kernels <dir> [--report <file>]
//
// <dir> holds unkernel-stock-*-edge.wasm, unkernel-net-*-edge.wasm, unkernel-netfilter-*-edge.wasm (at least one of them).
//
// For every kernel, in its own process, so that a kernel that stops answering can be given up on and killed:
//   features   boot (512 MiB); run a command and check its answer; feed a program stdin; `uname -r`; one CPU;
//              net: a bridge and a veth pair can be created, the cgroup v2 controllers memory, cpu, cpuset and pids are listed,
//                   memory.max and cpu.max are accepted, and a process over memory.max is killed while the machine keeps answering (2 rounds);
//              netfilter: all of net's, and the kernel has the legacy iptables tables (what /proc/net shows: tables, the MASQUERADE, REDIRECT
//                   and DNAT targets) and connection tracking. No rule is loaded: there is no iptables program in the guest.
//   oom        boot (128 MiB); five times in the same boot a shell builds a 200 MB variable through a pipe, which cannot fit: the offender must be
//              killed (not finish) and the machine must still answer afterwards. Two boots of every kernel.
// Environment: EDGE_OOM_BOOTS (2 per kernel), EDGE_OOM_ROUNDS (5), EDGE_PARALLEL (at most 3 guests at once, fewer on fewer CPUs),
//              EDGE_IDLE_S (120: a guest that sends nothing for that long is killed and the check fails).
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { readFileSync, readdirSync, writeFileSync, appendFileSync } from "node:fs";
import { availableParallelism } from "node:os";
import { fileURLToPath } from "node:url";
import { resolve, join } from "node:path";

const SELF = fileURLToPath(import.meta.url);
const OOM_WORKLOAD = 'x=$(head -c 200000000 /dev/zero | tr "\\0" a); echo done=${#x}';
// what the guest can tell about itself (the same questions an installer would ask a kernel)
const PROBE = String.raw`
echo "uname=$(uname -sr)"
echo "nproc=$(nproc)"
echo "cgv2=$(cat /sys/fs/cgroup/cgroup.controllers 2>/dev/null)"
if ip link add edgeprobe0 type bridge 2>/dev/null; then echo bridge=1; ip link del edgeprobe0 2>/dev/null; else echo bridge=0; fi
if ip link add edgeprobe1 type veth peer name edgeprobe2 2>/dev/null; then echo veth=1; ip link del edgeprobe1 2>/dev/null; else echo veth=0; fi
for f in /proc/net/ip_tables_names /proc/net/ip_tables_targets /proc/net/nf_conntrack /proc/net/netfilter /proc/sys/net/netfilter/nf_conntrack_max; do [ -e $f ] && echo "have=$f"; done
echo "targets=$(cat /proc/net/ip_tables_targets 2>/dev/null | tr '\n' ' ')"
true
`;

// ---------------------------------------------------------------- child: one guest
async function child(mode, file, kind) {
  const say = (o) => process.stdout.write(JSON.stringify(o) + "\n");
  const { createKernel } = await import("unkernel");
  const t0 = Date.now();
  const vm = await createKernel({ kernel: new Uint8Array(readFileSync(file)), memoryMiB: mode === "oom" ? 128 : 512, worker: true });
  say({ event: "booted", ms: Date.now() - t0 });
  const sh = (cmd) => vm.exec("sh", ["-c", cmd]);
  const check = (name, ok, detail = "") => say({ event: "check", name, ok: Boolean(ok), detail: String(detail).slice(0, 300) });
  try {
    if (mode === "oom") {
      const rounds = Number(process.env.EDGE_OOM_ROUNDS ?? 5);
      for (let i = 1; i <= rounds; i++) {
        const s = Date.now();
        const r = await sh(OOM_WORKLOAD);
        const alive = await vm.exec("echo", ["alive"]);
        say({ event: "round", round: i, exitCode: r.exitCode, signal: r.signal, finished: /done=/.test(r.stdout), alive: alive.stdout.trim() === "alive", ms: Date.now() - s });
      }
    } else {
      const probe = new Map();
      const p = await sh(PROBE);
      for (const line of p.stdout.split("\n")) { const i = line.indexOf("="); if (i > 0) probe.set(line.slice(0, i), [...(probe.get(line.slice(0, i)) ?? []), line.slice(i + 1).trim()]); }
      const one = (k) => probe.get(k)?.[0];
      say({ event: "info", probe: Object.fromEntries(probe) });
      const e = await sh("echo hello-from-guest; exit 3");
      check("runs a command and reports its output and exit status", e.stdout.trim() === "hello-from-guest" && e.exitCode === 3, JSON.stringify({ out: e.stdout, code: e.exitCode }));
      const h = await vm.exec("sha256sum", [], { input: "hello" });
      check("a program reads stdin (sha256sum of \"hello\")", h.stdout.startsWith("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"), h.stdout);
      const un = one("uname") ?? "";
      check(kind === "stock" ? "uname -sr names Linux" : `uname -sr carries the -dib-${kind} suffix`, kind === "stock" ? /^Linux \d+\.\d+/.test(un) : new RegExp(`^Linux \\S*-dib-${kind}\\+?$`).test(un), un);
      check("one CPU", one("nproc") === "1", one("nproc"));
      if (kind === "net" || kind === "netfilter") {
        check("a bridge can be created", one("bridge") === "1");
        check("a veth pair can be created", one("veth") === "1");
        const cg = (one("cgv2") ?? "").split(/\s+/);
        for (const c of ["memory", "cpu", "cpuset", "pids"]) check(`cgroup v2 controller ${c} is listed`, cg.includes(c), cg.join(" "));
        const C = "/sys/fs/cgroup";
        const lim = await sh(`echo "+memory +cpu" > ${C}/cgroup.subtree_control; mkdir ${C}/lim; echo 20M > ${C}/lim/memory.max; echo "50000 100000" > ${C}/lim/cpu.max; cat ${C}/lim/memory.max ${C}/lim/cpu.max`);
        check("memory.max and cpu.max are accepted", /^20971520\n50000 100000/.test(lim.stdout), lim.stdout + lim.stderr);
        for (let i = 0; i < 2; i++) {
          const k = await sh(`mkdir ${C}/k${i}; echo 20M > ${C}/k${i}/memory.max; sh -c 'echo $$ > ${C}/k${i}/cgroup.procs; x=$(head -c 60000000 /dev/zero | tr "\\0" a); echo survived'; echo exit=$?`);
          const alive = await vm.exec("echo", ["alive"]);
          check(`a process over memory.max is killed and the machine answers (round ${i + 1})`, !/survived/.test(k.stdout) && /exit=137/.test(k.stdout) && alive.stdout.trim() === "alive", k.stdout + k.stderr);
        }
      }
      if (kind === "netfilter") {
        const have = probe.get("have") ?? [];
        check("legacy iptables tables are present (/proc/net/ip_tables_names)", have.includes("/proc/net/ip_tables_names"), have.join(" "));
        const tg = one("targets") ?? "";
        for (const t of ["MASQUERADE", "REDIRECT", "DNAT"]) check(`the iptables target ${t} is registered`, tg.split(/\s+/).includes(t), tg);
        check("connection tracking is present", have.includes("/proc/net/nf_conntrack") || have.includes("/proc/sys/net/netfilter/nf_conntrack_max"), have.join(" "));
      }
    }
    say({ event: "finished" });
  } finally {
    await Promise.race([vm.stop(), new Promise((r) => setTimeout(r, 5000))]).catch(() => {});
  }
  process.exit(0);
}

// ---------------------------------------------------------------- parent: schedules the guests, collects the answers
function runGuest(job) {
  return new Promise((done) => {
    const out = { ...job, checks: [], rounds: [], events: 0, problems: [], t0: Date.now() };
    const idleMs = Number(process.env.EDGE_IDLE_S ?? 120) * 1000;
    const c = spawn(process.execPath, [SELF, "--child", job.mode, job.file, job.kind], { env: process.env, stdio: ["ignore", "pipe", "pipe"] });
    let timer, stderr = "", finished = false, settled = false;
    const settle = () => { if (settled) return; settled = true; clearTimeout(timer); c.kill("SIGKILL"); out.ms = Date.now() - out.t0; done(out); };
    const arm = (what) => { clearTimeout(timer); timer = setTimeout(() => { out.problems.push(`${what} did not finish within ${idleMs / 1000} s: the guest stopped answering; its process was killed`); settle(); }, idleMs); };
    arm("the boot");
    c.stderr.on("data", (b) => { stderr = (stderr + b).slice(-1500); });
    createInterface({ input: c.stdout }).on("line", (line) => {
      let e; try { e = JSON.parse(line); } catch { return; }
      out.events++;
      if (e.event === "booted") { out.bootMs = e.ms; arm("the first command"); }
      else if (e.event === "info") { out.probe = e.probe; arm("the next check"); }
      else if (e.event === "check") { out.checks.push(e); arm("the next check"); }
      else if (e.event === "round") { out.rounds.push(e); arm(`round ${e.round + 1}`); }
      else if (e.event === "finished") { finished = true; settle(); }
    });
    c.on("exit", (code) => { if (!finished) { out.problems.push(`the guest process ended with code ${code} before finishing${stderr ? `: ${stderr.trim().slice(-400)}` : ""}`); settle(); } });
  });
}

async function pool(jobs, limit) {
  const results = new Array(jobs.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(limit, jobs.length) }, async () => { for (let i = next++; i < jobs.length; i = next++) results[i] = await jobs[i](); }));
  return results;
}

async function parent() {
  const arg = (n) => { const i = process.argv.indexOf(n); return i > 0 ? process.argv[i + 1] : undefined; };
  const dir = resolve(arg("--kernels") ?? ".");
  const reportFile = arg("--report") ?? "edge-check-report.json";
  const boots = Number(process.env.EDGE_OOM_BOOTS ?? 2), rounds = Number(process.env.EDGE_OOM_ROUNDS ?? 5);
  const parallel = Math.max(1, Math.min(Number(process.env.EDGE_PARALLEL ?? 3), availableParallelism() - 1));
  const kernels = {};
  for (const kind of ["stock", "net", "netfilter"]) { const f = readdirSync(dir).find((n) => new RegExp(`^unkernel-${kind}-[0-9a-f]+-edge\\.wasm$`).test(n)); if (f) kernels[kind] = join(dir, f); }
  if (!Object.keys(kernels).length) throw new Error(`no unkernel-*-edge.wasm in ${dir}`);
  const jobs = [];
  for (const [kind, file] of Object.entries(kernels)) jobs.push({ mode: "features", kind, file, label: `${kind} features` });
  for (let b = 1; b <= boots; b++) for (const [kind, file] of Object.entries(kernels)) jobs.push({ mode: "oom", kind, file, label: `${kind} out-of-memory boot ${b}` });
  const t = Date.now();
  console.log(`checking ${Object.keys(kernels).join(", ")}: ${jobs.length} guests, ${parallel} at once on ${availableParallelism()} CPUs, ${rounds} out-of-memory rounds per boot`);
  const res = await pool(jobs.map((j) => () => runGuest(j).then((r) => { console.log(`  done: ${r.label} (${Math.round(r.ms / 1000)} s)`); return r; })), parallel);
  const lines = [], failures = [];
  for (const r of res) {
    for (const p of r.problems) failures.push(`${r.label}: ${p}`);
    if (r.mode === "features") {
      if (!r.problems.length && !r.checks.length) failures.push(`${r.label}: no check ran`);
      for (const c of r.checks) { lines.push(`| ${r.kind} | ${c.name} | ${c.ok ? "pass" : "FAIL"} |`); if (!c.ok) failures.push(`${r.label}: ${c.name} (${c.detail})`); }
    } else {
      if (!r.problems.length && r.rounds.length !== rounds) failures.push(`${r.label}: ${r.rounds.length} of ${rounds} rounds finished`);
      for (const x of r.rounds) {
        const killed = x.exitCode === 137 || x.signal === 9;
        const ok = !x.finished && killed && x.alive;
        if (!ok) failures.push(`${r.label} round ${x.round}: finished=${x.finished} exit=${x.exitCode} signal=${x.signal} machineAnswers=${x.alive}`);
      }
      const ok = !r.problems.length && r.rounds.length === rounds && r.rounds.every((x) => !x.finished && (x.exitCode === 137 || x.signal === 9) && x.alive);
      lines.push(`| ${r.kind} | out-of-memory, boot ${r.label.split(" ").pop()}: ${r.rounds.length} of ${rounds} rounds, each: offender killed, machine answers (${r.rounds.map((x) => Math.round(x.ms / 100) / 10 + " s").join(", ")}) | ${ok ? "pass" : "FAIL"} |`);
    }
  }
  const total = Math.round((Date.now() - t) / 1000);
  const summary = ["### Edge checks", "", "| kernel | check | result |", "|---|---|---|", ...lines, "", `${failures.length ? `**${failures.length} failure(s)**` : "All checks passed"}; ${total} s in total.`].join("\n");
  console.log("\n" + summary);
  const bootMs = Object.fromEntries(res.filter((r) => r.mode === "features").map((r) => [r.kind, r.bootMs]));
  writeFileSync(reportFile, JSON.stringify({ seconds: total, failures, bootMs, probes: Object.fromEntries(res.filter((r) => r.probe).map((r) => [r.kind, r.probe])), guests: res.map((r) => ({ label: r.label, ms: r.ms, rounds: r.rounds, checks: r.checks, problems: r.problems })) }, null, 1));
  if (process.env.GITHUB_STEP_SUMMARY) appendFileSync(process.env.GITHUB_STEP_SUMMARY, summary + "\n");
  if (failures.length) { console.error("\nFAILED:\n" + failures.map((f) => "  " + f).join("\n")); process.exit(1); }
}

if (process.argv[2] === "--child") await child(process.argv[3], process.argv[4], process.argv[5]);
else await parent();
