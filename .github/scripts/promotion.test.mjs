import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { verify } from "./promotion.mjs";

const sha = "a".repeat(40);
const newer = "b".repeat(40);
const env = {
  CANDIDATE: sha, GITHUB_SHA: sha, GITHUB_RUN_ID: "9",
  GITHUB_RUN_ATTEMPT: "1", GITHUB_REF: "refs/heads/main",
};

function evidence({ main = sha, ci = "success", lane = "success", prior = [] } = {}) {
  const filter = `branch=main&head_sha=${sha}`;
  const routes = {
    [`actions/workflows/ci.yml/runs?event=push&${filter}&per_page=1`]: {
      workflow_runs: ci ? [{ id: 4, status: "completed", conclusion: ci, head_sha: sha }] : [],
    },
    "actions/runs/4/jobs?filter=latest&per_page=100": {
      jobs: ["1.18", "1.20.5"].map(v => ({
        name: `Phoenix checks (Elixir ${v})`, head_sha: sha, conclusion: lane,
      })),
    },
    [`actions/workflows/fly-prod.yml/runs?${filter}&per_page=100`]: {
      total_count: prior.length + 1, workflow_runs: [...prior, { id: 9 }],
    },
    "git/ref/heads/main": { object: { sha: main } },
  };
  return async path => {
    assert.ok(Object.hasOwn(routes, path), path);
    return routes[path];
  };
}

test("accept the approved checkout after successful main CI", async () => {
  assert.equal(await verify(env, sha, evidence()), 4);
});

test("reject missing, failed or skipped evidence and API errors", async () => {
  for (const data of [{ ci: null }, { ci: "failure" }, { lane: "skipped" }]) {
    await assert.rejects(verify(env, sha, evidence(data)), /unsuccessful/);
  }
  await assert.rejects(verify(env, sha, async () => { throw Error("offline"); }), /offline/);
});

test("a moved ref cannot substitute a different commit", async () => {
  await assert.rejects(verify(env, sha, evidence({ main: newer })), /Stale/);
  await assert.rejects(verify(env, newer, evidence()), /fresh dispatch/);
  await assert.rejects(verify({ ...env, GITHUB_SHA: newer }, sha, evidence()), /fresh dispatch/);
  await assert.rejects(verify({ ...env, GITHUB_REF: "refs/heads/dev" }, sha, evidence()), /fresh dispatch/);
});

test("reject a repeat promotion and reruns", async () => {
  const prior = [{ id: 8, status: "completed", conclusion: "success" }];
  await assert.rejects(verify(env, sha, evidence({ prior })), /Already promoted/);
  await assert.rejects(verify({ ...env, GITHUB_RUN_ATTEMPT: "2" }, sha, evidence()), /fresh dispatch/);
});

test("a failed Fly attempt requires recovery, a failed preflight can be retried", async () => {
  const prior = [{ id: 8, status: "completed", conclusion: "failure" }];
  const get = conclusion => path => path === "actions/runs/8/jobs?per_page=100"
    ? { total_count: 1, jobs: [{ steps: [{ name: "Deploy to Fly", conclusion }] }] }
    : evidence({ prior })(path);
  await assert.rejects(verify(env, sha, get("failure")), /recovery/);
  assert.equal(await verify(env, sha, get("skipped")), 4);
});

test("production is dispatch-only and checks the pinned checkout before Fly", () => {
  const workflow = readFileSync(new URL("../workflows/fly-prod.yml", import.meta.url), "utf8");
  const triggers = workflow.split("\non:\n")[1].split("\npermissions:")[0];
  assert.deepEqual(triggers.match(/^  \w+:/gm), ["  workflow_dispatch:"]);
  assert.match(workflow, /ref: \$\{\{ github.sha \}\}[\s\S]*run: node .github\/scripts\/promotion.mjs[\s\S]*uses: superfly/);
});
