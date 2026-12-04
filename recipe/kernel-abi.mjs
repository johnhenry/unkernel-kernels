// What a kernel file says about the SDK it needs, read without running or compiling it.
//   - `kw_abi_version`: an exported function `() -> i32` returning the ABI version of the emulator in the kernel (KW_ABI_VERSION, include/kw_emu.h upstream).
//   - the host interface: the sorted set of imports (`module\0name\0kind`); its SHA-256 (hex, imports joined by "\n") is the fingerprint.
// A kernel runs on an SDK only when both match what that SDK provides. A function that is anything but `i32.const N; end` gives no ABI (undefined), never a guess.
//   node recipe/kernel-abi.mjs <kernel.wasm>   prints {"abi":N,"imports":K,"hostInterfaceSha256":"…"}
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const KINDS = ["func", "table", "memory", "global", "tag"];

function u32(b, o) {
  let r = 0, s = 0, i = o;
  for (;;) {
    if (i >= b.length || s > 35) throw new Error("truncated or malformed WebAssembly");
    const x = b[i++];
    r += (x & 127) * 2 ** s;
    if (!(x & 128)) break;
    s += 7;
  }
  return [r, i];
}

/** @returns {{abi?: number, imports: string[]}} */
export function readKernelInterface(b) {
  if (b.length < 8 || b[0] !== 0 || b[1] !== 0x61 || b[2] !== 0x73 || b[3] !== 0x6d) throw new Error("not a WebAssembly module");
  const dec = new TextDecoder();
  const imports = [];
  let importedFuncs = 0, abiFunc;
  const bodies = [];
  let o = 8;
  while (o < b.length) {
    const id = b[o++];
    let size;
    [size, o] = u32(b, o);
    const end = o + size;
    if (end > b.length) throw new Error("truncated WebAssembly");
    if (id === 2) {
      let [n, p] = u32(b, o);
      for (let k = 0; k < n; k++) {
        let l;
        [l, p] = u32(b, p); const mod = dec.decode(b.subarray(p, p + l)); p += l;
        [l, p] = u32(b, p); const name = dec.decode(b.subarray(p, p + l)); p += l;
        const kind = b[p++];
        if (kind === 0) { [, p] = u32(b, p); importedFuncs++; }
        else if (kind === 1) { p++; const f = b[p++]; [, p] = u32(b, p); if (f & 1) [, p] = u32(b, p); }
        else if (kind === 2) { const f = b[p++]; [, p] = u32(b, p); if (f & 1) [, p] = u32(b, p); }
        else if (kind === 3) p += 2;
        else if (kind === 4) { p++; [, p] = u32(b, p); }
        else throw new Error("unknown import kind");
        imports.push(`${mod}\0${name}\0${KINDS[kind]}`);
      }
    } else if (id === 7) {
      let [n, p] = u32(b, o);
      for (let k = 0; k < n; k++) {
        let l, idx;
        [l, p] = u32(b, p); const name = dec.decode(b.subarray(p, p + l)); p += l;
        const kind = b[p++];
        [idx, p] = u32(b, p);
        if (name === "kw_abi_version" && kind === 0) abiFunc = idx;
      }
    } else if (id === 10) {
      let [n, p] = u32(b, o);
      for (let k = 0; k < n; k++) { let s; [s, p] = u32(b, p); bodies.push([p, p + s]); p += s; }
    }
    o = end;
  }
  imports.sort();
  let abi;
  const body = abiFunc !== undefined ? bodies[abiFunc - importedFuncs] : undefined;
  if (body) {
    let [locals, p] = u32(b, body[0]);
    if (locals === 0 && b[p] === 0x41) {
      let r = 0, s = 0, x;
      p++;
      do { x = b[p++]; r |= (x & 127) << s; s += 7; } while (x & 128 && s < 35);
      if (s < 32 && x & 64) r |= -1 << s;
      if (b[p] === 0x0b && p + 1 === body[1]) abi = r;
    }
  }
  return { ...(abi !== undefined ? { abi } : {}), imports };
}

export const interfaceFingerprint = (imports) => createHash("sha256").update([...imports].sort().join("\n")).digest("hex");

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { abi, imports } = readKernelInterface(readFileSync(process.argv[2]));
  console.log(JSON.stringify({ abi: abi ?? null, imports: imports.length, hostInterfaceSha256: interfaceFingerprint(imports) }));
}
