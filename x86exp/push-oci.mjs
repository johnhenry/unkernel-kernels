#!/usr/bin/env node
// Push the x86exp kernels to ghcr.io as OCI artifacts: one manifest per kernel, one `application/wasm` layer (its digest is the file's sha256),
// under two tags each: the rolling `x86exp-<kind>` and the immutable `<kind>-<short>-x86exp`. Runs in the x86exp workflow with its GITHUB_TOKEN
// (permission `packages: write`); there is no other credential.
//   node recipe/push-oci.mjs <dir with unkernel-<kind>-<short>-x86exp.wasm> [--dry-run]
// Environment: GITHUB_TOKEN, GITHUB_ACTOR, GITHUB_REPOSITORY (the registry repository is the same name), UPSTREAM_COMMIT, RECIPE_TREE, RUN_URL;
//              RESULT (file for the JSON result, default oci-result.json).
// Only these tags are ever written: x86exp-stock, x86exp-net, x86exp-netfilter and <kind>-<7 hex>-x86exp. Any other tag is refused.
// An immutable tag that exists already is left as it is (a warning is printed when it holds another manifest).
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { join } from "node:path";

const dir = process.argv[2];
const dry = process.argv.includes("--dry-run");
const REPO = (process.env.GITHUB_REPOSITORY ?? "johnhenry/unkernel-kernels").toLowerCase();
const COMMIT = process.env.UPSTREAM_COMMIT ?? "";
if (!dir || !/^[0-9a-f]{40}$/.test(COMMIT)) throw new Error("usage: UPSTREAM_COMMIT=<40 hex> push-oci.mjs <dir>");
const SHORT = COMMIT.slice(0, 7);
const ARTIFACT_TYPE = "application/vnd.unkernel.kernel.v1+wasm";
const EDGE = "EXPERIMENTAL: built from an unmerged draft pull request of pithings/unkernel (a native x86-64 front end), untested beyond the checks of the workflow that built it; unsupported, not for general use";
const DESC = {
  stock: "the draft tree with one more change: the scheduler tick is polled once per 32 calls of cond_resched() (upstream: once per 128)",
  net: "the stock build plus cgroup v2 cpu, cpuset and memory controllers on one CPU, keyrings and bpf(2) for cgroup device programs only",
  netfilter: "the net build plus legacy iptables, REDIRECT and bridge netfilter",
};
const TAG_OK = /^(x86exp-(stock|net|netfilter)|(stock|net|netfilter)-[0-9a-f]{7}-x86exp)$/;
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
  const file = readdirSync(dir).find((n) => n === `unkernel-${kind}-${SHORT}-x86exp.wasm`);
  if (!file) throw new Error(`no unkernel-${kind}-${SHORT}-x86exp.wasm in ${dir}`);
  const bytes = readFileSync(join(dir, file));
  const digest = sha(bytes);
  const manifest = Buffer.from(JSON.stringify({
    schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json", artifactType: ARTIFACT_TYPE,
    config: { mediaType: "application/vnd.oci.empty.v1+json", digest: sha(empty), size: empty.length },
    layers: [{ mediaType: "application/wasm", digest, size: bytes.length, annotations: { "org.opencontainers.image.title": file } }],
    annotations: {
      "org.opencontainers.image.source": `https://github.com/${REPO}`, "org.opencontainers.image.licenses": "GPL-2.0-only",
      "org.opencontainers.image.revision": COMMIT,
      "io.github.johnhenry.unkernel-kernels.recipe": process.env.RECIPE_TREE ?? "",
      "org.opencontainers.image.description": `unkernel (Linux for WebAssembly) built from pithings/unkernel commit ${COMMIT} (${DESC[kind]}). ${EDGE}. Works only with the SDK package built in the same run (asset unkernel-x86exp.tgz of the pre-release named x86exp).${process.env.RUN_URL ? ` Built by ${process.env.RUN_URL}.` : ""}`,
    },
  }));
  const mdigest = sha(manifest);
  const tags = [`x86exp-${kind}`, `${kind}-${SHORT}-x86exp`];
  for (const t of tags) if (!TAG_OK.test(t)) throw new Error(`refusing to write tag ${t}`);
  const entry = { file, bytes: bytes.length, sha256: digest.slice(7), manifest: mdigest, tags: {} };
  result.kernels[kind] = entry;
  if (dry) { console.log(kind, tags.join(" "), digest, bytes.length, "manifest", mdigest); continue; }
  console.log(kind, "config:", await pushBlob(empty, sha(empty)), "kernel:", await pushBlob(bytes, digest));
  for (const tag of tags) {
    if (tag.endsWith("-x86exp")) {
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
