#!/usr/bin/env node
// Push the edge kernels to ghcr.io as OCI artifacts: one manifest per kernel, one `application/wasm` layer (its digest is the file's sha256),
// under two tags each: the rolling `edge-<kind>` and the immutable `<kind>-<short>-edge`. Runs in the Edge workflow with its GITHUB_TOKEN
// (permission `packages: write`); there is no other credential.
//   node recipe/push-oci.mjs <dir with unkernel-<kind>-<short>-edge.wasm> [--dry-run]
// Environment: GITHUB_TOKEN, GITHUB_ACTOR, GITHUB_REPOSITORY (the registry repository is the same name), UPSTREAM_COMMIT, UPSTREAM_COMMIT_DATE, RECIPE_TREE, RUN_URL;
// Each manifest also carries the kernel's `kw_abi_version` and host-interface fingerprint (recipe/kernel-abi.mjs) and, when given, the upstream commit date as
// org.opencontainers.image.created; the same two facts are in the JSON result and so in edge.json.
//              RESULT (file for the JSON result, default oci-result.json).
// Only these tags are ever written: edge-stock, edge-net, edge-netfilter and <kind>-<7 hex>-edge. Any other tag is refused.
// An immutable tag that exists already is left as it is (a warning is printed when it holds another manifest).
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { join } from "node:path";
import { interfaceFingerprint, readKernelInterface } from "./kernel-abi.mjs";

const dir = process.argv[2];
const dry = process.argv.includes("--dry-run");
const REPO = (process.env.GITHUB_REPOSITORY ?? "johnhenry/unkernel-kernels").toLowerCase();
const COMMIT = process.env.UPSTREAM_COMMIT ?? "";
if (!dir || !/^[0-9a-f]{40}$/.test(COMMIT)) throw new Error("usage: UPSTREAM_COMMIT=<40 hex> push-oci.mjs <dir>");
const SHORT = COMMIT.slice(0, 7);
// the upstream commit's date (RFC 3339), not the time of the run: a rebuild of the same commit then writes the same manifest
const CREATED = process.env.UPSTREAM_COMMIT_DATE ?? "";
if (CREATED && Number.isNaN(Date.parse(CREATED))) throw new Error(`UPSTREAM_COMMIT_DATE is not a date: ${CREATED}`);
const ARTIFACT_TYPE = "application/vnd.unkernel.kernel.v1+wasm";
const EDGE = "an edge build, untested beyond the checks of the Edge workflow that built it; unsupported";
const DESC = {
  stock: "upstream's tree with one change: the scheduler tick is polled once per 32 calls of cond_resched() (upstream: once per 128)",
  net: "the stock build plus cgroup v2 cpu, cpuset and memory controllers on one CPU, keyrings and bpf(2) for cgroup device programs only",
  netfilter: "the net build plus legacy iptables, REDIRECT and bridge netfilter",
};
const TAG_OK = /^(edge-(stock|net|netfilter)|(stock|net|netfilter)-[0-9a-f]{7}-edge)$/;
const sha = (b) => "sha256:" + createHash("sha256").update(b).digest("hex");
const base = `https://ghcr.io/v2/${REPO}`;
let bearer;
const auth = () => ({ authorization: `Bearer ${bearer}` });

async function login() {
  const token = process.env.GITHUB_TOKEN;
  if (!token) throw new Error("GITHUB_TOKEN is not set");
  const basic = Buffer.from(`${process.env.GITHUB_ACTOR ?? "token"}:${token}`).toString("base64");
  const r = await fetch(`https://ghcr.io/token?service=ghcr.io&scope=repository:${REPO}:pull,push`, { headers: { authorization: `Basic ${basic}` } });
  if (!r.ok) throw new Error(`registry token: ${r.status} ${await r.text()}`);
  bearer = (await r.json()).token;
}

async function pushBlob(bytes, digest) {
  const head = await fetch(`${base}/blobs/${digest}`, { method: "HEAD", headers: auth() });
  if (head.ok) return "exists";
  const start = await fetch(`${base}/blobs/uploads/`, { method: "POST", headers: auth() });
  if (start.status !== 202) throw new Error(`start upload: ${start.status} ${await start.text()}`);
  const loc = new URL(start.headers.get("location"), "https://ghcr.io");
  loc.searchParams.set("digest", digest);
  const put = await fetch(loc, { method: "PUT", headers: { ...auth(), "content-type": "application/octet-stream", "content-length": String(bytes.length) }, body: bytes });
  if (put.status !== 201) throw new Error(`upload: ${put.status} ${await put.text()}`);
  return "pushed";
}

async function existingManifestDigest(tag) {
  const r = await fetch(`${base}/manifests/${tag}`, { method: "HEAD", headers: { ...auth(), accept: "application/vnd.oci.image.manifest.v1+json" } });
  return r.ok ? r.headers.get("docker-content-digest") : null;
}

const empty = Buffer.from("{}");
const result = { repository: `ghcr.io/${REPO}`, upstream: COMMIT, kernels: {} };
if (!dry) await login();
for (const kind of ["stock", "net", "netfilter"]) {
  const file = readdirSync(dir).find((n) => n === `unkernel-${kind}-${SHORT}-edge.wasm`);
  if (!file) throw new Error(`no unkernel-${kind}-${SHORT}-edge.wasm in ${dir}`);
  const bytes = readFileSync(join(dir, file));
  const digest = sha(bytes);
  // what a client needs to know whether this kernel runs on its SDK, without downloading the kernel
  const { abi, imports } = readKernelInterface(bytes);
  const hostInterface = interfaceFingerprint(imports);
  const manifest = Buffer.from(JSON.stringify({
    schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json", artifactType: ARTIFACT_TYPE,
    config: { mediaType: "application/vnd.oci.empty.v1+json", digest: sha(empty), size: empty.length },
    layers: [{ mediaType: "application/wasm", digest, size: bytes.length, annotations: { "org.opencontainers.image.title": file } }],
    annotations: {
      "org.opencontainers.image.source": `https://github.com/${REPO}`, "org.opencontainers.image.licenses": "GPL-2.0-only",
      "org.opencontainers.image.revision": COMMIT,
      "io.github.johnhenry.unkernel-kernels.recipe": process.env.RECIPE_TREE ?? "",
      ...(CREATED ? { "org.opencontainers.image.created": CREATED } : {}),
      ...(abi !== undefined ? { "io.github.johnhenry.unkernel-kernels.abi": String(abi) } : {}),
      "io.github.johnhenry.unkernel-kernels.host-interface-sha256": hostInterface,
      "org.opencontainers.image.description": `unkernel (Linux for WebAssembly) built from pithings/unkernel commit ${COMMIT} (${DESC[kind]}). ${EDGE}. Works only with the SDK package built in the same run (asset unkernel-edge.tgz of the release named edge).${process.env.RUN_URL ? ` Built by ${process.env.RUN_URL}.` : ""}`,
    },
  }));
  const mdigest = sha(manifest);
  const tags = [`edge-${kind}`, `${kind}-${SHORT}-edge`];
  for (const t of tags) if (!TAG_OK.test(t)) throw new Error(`refusing to write tag ${t}`);
  const entry = { file, bytes: bytes.length, sha256: digest.slice(7), abi: abi ?? null, hostInterfaceSha256: hostInterface, manifest: mdigest, tags: {} };
  result.kernels[kind] = entry;
  if (dry) { console.log(kind, tags.join(" "), digest, bytes.length, "manifest", mdigest); continue; }
  console.log(kind, "config:", await pushBlob(empty, sha(empty)), "kernel:", await pushBlob(bytes, digest));
  for (const tag of tags) {
    if (tag.endsWith("-edge")) {
      const have = await existingManifestDigest(tag);
      if (have) {
        entry.tags[tag] = have === mdigest ? "unchanged" : "kept (holds another manifest)";
        console.log(tag, have === mdigest ? "exists with the same manifest" : `::warning::${tag} exists with another manifest (${have}); the immutable tag is left as it is`);
        continue;
      }
    }
    const put = await fetch(`${base}/manifests/${tag}`, { method: "PUT", headers: { ...auth(), "content-type": "application/vnd.oci.image.manifest.v1+json" }, body: manifest });
    if (put.status !== 201) throw new Error(`manifest ${tag}: ${put.status} ${await put.text()}`);
    entry.tags[tag] = "written";
    console.log(tag, "->", `ghcr.io/${REPO}:${tag}`, mdigest);
  }
}
writeFileSync(process.env.RESULT ?? "oci-result.json", JSON.stringify(result, null, 1));
