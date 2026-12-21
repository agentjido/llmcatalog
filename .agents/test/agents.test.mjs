// Offline acceptance tests for the .agents commands: node --test .agents/test
// Each test copies the commands into a disposable Git checkout and puts stub mix,
// elixir, erl and pkg-config first on PATH, so no Mix project, network or BEAM is needed.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const agents = path.resolve(import.meta.dirname, "..");
const commands = ["setup", "resume", "preflight", "verify", "benchmark", "summarize"];

const STUB_MIX = `#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
case $1 in
  deps.get) mkdir -p deps ;;
  run)
    if [ "$STUB_CATALOG" = fail ]; then echo "** (LLMDB.LoadError) catalog_checksum"; exit 1; fi
    echo '{"snapshot_id":"snap-1","history":{"available":false,"reason":":enoent"}}' >"$3" ;;
  test) printf '%b\\n' "\${STUB_TEST_OUTPUT:-12 tests, 0 failures}"; exit "\${STUB_TEST_EXIT:-0}" ;;
esac
`;

function fixture() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "llmcatalog-agents-"));
  const bin = path.join(dir, "stub-bin");
  const repo = path.join(dir, "repo");
  fs.mkdirSync(bin);
  fs.mkdirSync(path.join(repo, ".agents"), { recursive: true });
  fs.mkdirSync(path.join(dir, "mix-home/archives/hex-2.2.1"), { recursive: true });
  for (const name of [...commands, "lib"]) fs.cpSync(path.join(agents, name), path.join(repo, ".agents", name), { recursive: true });
  const stubs = {
    mix: STUB_MIX,
    elixir: "#!/bin/sh\necho 1.18.4\n",
    erl: "#!/bin/sh\nprintf 27\n",
    "pkg-config": "#!/bin/sh\necho 8.16.1\n",
  };
  for (const [name, body] of Object.entries(stubs)) fs.writeFileSync(path.join(bin, name), body, { mode: 0o755 });
  const files = {
    "mix.exs": "defmodule Fixture.MixProject do\nend\n",
    "mix.lock": '%{\n  "llm_db": {:hex, :llm_db, "2026.12.3", "abc123", [:mix], [], "hexpm", "def456"},\n}\n',
    ".tool-versions": "erlang 27\nelixir 1.18.4\n",
    ".gitignore": "/.agents/runs/\n/deps/\n",
    "assets/js/webmcp.test.js": 'require("node:test").test("registers", () => {});\n',
  };
  for (const [name, body] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(repo, name)), { recursive: true });
    fs.writeFileSync(path.join(repo, name), body);
  }
  git(repo, "init", "-q");
  git(repo, "add", ".");
  git(repo, "commit", "-qm", "fixture");
  const log = path.join(dir, "mix-calls.log");
  fs.writeFileSync(log, "");
  const env = {
    PATH: `${bin}:${path.dirname(process.execPath)}:/usr/bin:/bin`,
    HOME: dir,
    MIX_HOME: path.join(dir, "mix-home"),
    STUB_LOG: log,
  };
  const run = (cmd, args = [], extra = {}) => {
    const r = spawnSync(path.join(repo, ".agents", cmd), args, { cwd: repo, env: { ...env, ...extra }, encoding: "utf8" });
    return { code: r.status, out: r.stdout + r.stderr };
  };
  const mixCalls = () => fs.readFileSync(log, "utf8").split("\n").filter(Boolean);
  const lastRun = () => {
    const runs = fs.readdirSync(path.join(repo, ".agents/runs")).filter((n) => !n.startsWith(".")).sort();
    return path.join(repo, ".agents/runs", runs.at(-1));
  };
  const summary = (runDir) => JSON.parse(fs.readFileSync(path.join(runDir, "summary.json"), "utf8"));
  return { dir, repo, run, mixCalls, lastRun, summary };
}

function git(cwd, ...args) {
  const r = spawnSync("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", ...args], { cwd, encoding: "utf8" });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
}

test("every command has offline help and rejects unknown options without starting Mix", () => {
  const f = fixture();
  for (const cmd of commands) {
    const help = f.run(cmd, ["--help"]);
    assert.equal(help.code, 0, cmd);
    assert.match(help.out, new RegExp(`^Usage: \\.agents/${cmd}`), cmd);
    assert.equal(f.run(cmd, ["--bogus"]).code, 2, cmd);
  }
  assert.deepEqual(f.mixCalls(), []);
});

test("setup, warm resume, changed lockfile and a passing quick verify", () => {
  const f = fixture();
  assert.equal(f.run("resume").code, 1);
  const setup = f.run("setup");
  assert.equal(setup.code, 0, setup.out);
  assert.equal(f.run("setup").code, 0);
  assert.ok(f.mixCalls().includes("deps.get --check-locked"));

  const resume = f.run("resume");
  assert.equal(resume.code, 0, resume.out);
  assert.match(resume.out, /unchanged/);

  const verify = f.run("verify", ["--quick"]);
  assert.equal(verify.code, 0, verify.out);
  const runDir = f.lastRun();
  const s = f.summary(runDir);
  assert.equal(s.schema_version, 1);
  assert.equal(s.scope, "quick");
  assert.equal(s.status, "passed");
  assert.equal(s.sha, git(f.repo, "rev-parse", "HEAD"));
  assert.equal(s.dirty, false);
  assert.match(s.lock_digest, /^[0-9a-f]{64}$/);
  assert.deepEqual(s.tools, { elixir: "1.18.4", otp: "27", node: process.version, libvips: "8.16.1" });
  assert.equal(s.data.source, "hex");
  assert.equal(s.data.llm_db_locked_version, "2026.12.3");
  assert.equal(s.data.catalog.snapshot_id, "snap-1");
  assert.equal(s.data.catalog.history.available, false);
  assert.deepEqual(s.steps.map((x) => [x.name, x.status]), [
    ["preflight", "passed"], ["catalog", "passed"], ["webmcp", "passed"], ["test", "passed"],
  ]);
  assert.equal(s.steps[2].counts.tests, 1);
  assert.deepEqual(s.steps[3].counts, { tests: 12, failures: 0, excluded: 0, skipped: 0 });
  assert.ok(s.steps.every((x) => x.log === `logs/${x.name}.log` && x.duration_ms >= 0));
  assert.ok(!fs.readFileSync(path.join(runDir, "summary.json"), "utf8").includes(f.dir), "no machine paths");

  const calls = f.mixCalls().length;
  const short = f.run("summarize", [runDir]);
  assert.equal(short.code, 0, short.out);
  assert.match(short.out, /^passed: quick on [0-9a-f]{12}, hex catalog snap-1/);
  assert.equal(f.mixCalls().length, calls, "summarize must not run Mix");

  fs.appendFileSync(path.join(f.repo, "mix.lock"), "\n");
  const changed = f.run("resume");
  assert.equal(changed.code, 1);
  assert.match(changed.out, /changed since setup: mix_lock/);
  const blocked = f.run("verify", ["--quick"]);
  assert.equal(blocked.code, 1);
  assert.match(blocked.out, /fix: \.agents\/setup/);
  assert.equal(f.run("summarize", [runDir]).code, 4, "an old pass is stale for new inputs");
});

test("a forced test failure keeps its exit code and stops later steps", () => {
  const f = fixture();
  f.run("setup");
  const verify = f.run("verify", [], { STUB_TEST_EXIT: "7", STUB_TEST_OUTPUT: "12 tests, 2 failures" });
  assert.equal(verify.code, 7, verify.out);
  const runDir = f.lastRun();
  const json = f.run("summarize", ["--json", runDir]);
  assert.equal(json.code, 1);
  const s = JSON.parse(json.out);
  assert.equal(s.status, "failed");
  assert.equal(s.scope, "full");
  const test = s.steps.find((x) => x.name === "test");
  assert.equal(test.exit_code, 7);
  assert.equal(test.counts.failures, 2);
  assert.equal(test.command, "mix test");
  assert.equal(s.steps.find((x) => x.name === "assets").status, "not_run");
  assert.match(f.run("summarize", [runDir]).out, /first failure: test \(exit 7\) `mix test`, see logs\/test\.log/);
});

test("an empty test selection fails", () => {
  const f = fixture();
  f.run("setup");
  const verify = f.run("verify", ["--quick"], { STUB_TEST_OUTPUT: "0 tests, 0 failures" });
  assert.equal(verify.code, 1, verify.out);
  assert.equal(f.summary(f.lastRun()).steps.find((x) => x.name === "test").status, "failed");
});

test("catalog startup failure is a failed step, unavailable history is not", () => {
  const f = fixture();
  f.run("setup");
  const verify = f.run("verify", ["--quick"], { STUB_CATALOG: "fail" });
  assert.equal(verify.code, 1);
  assert.match(verify.out, /catalog +failed[\s\S]*LLMDB\.LoadError/);
  assert.equal(f.summary(f.lastRun()).steps.find((x) => x.name === "test").status, "not_run");
});

test("missing summary is incomplete and new commits make a pass stale", () => {
  const f = fixture();
  f.run("setup");
  f.run("verify", ["--quick"]);
  const runDir = f.lastRun();
  fs.writeFileSync(path.join(f.repo, "README.md"), "edit\n");
  const dirty = f.run("summarize", [runDir]);
  assert.equal(dirty.code, 4);
  assert.match(dirty.out, /stale: .*worktree_digest/);
  git(f.repo, "add", ".");
  git(f.repo, "commit", "-qm", "change");
  assert.match(f.run("summarize", [runDir]).out, /stale: .*sha/);
  fs.rmSync(path.join(runDir, "summary.json"));
  assert.equal(f.run("summarize", [runDir]).code, 3);
  assert.equal(f.run("summarize", [path.join(f.dir, "nowhere")]).code, 2);
});

test("LLMDB_CHECKOUT needs an explicit local integration run and is identified separately", () => {
  const f = fixture();
  const checkout = path.join(f.dir, "llmdb");
  fs.mkdirSync(checkout);
  fs.writeFileSync(path.join(checkout, "mix.exs"), "");
  git(checkout, "init", "-q");
  git(checkout, "add", ".");
  git(checkout, "commit", "-qm", "llmdb");
  const env = { LLMDB_CHECKOUT: checkout };
  const refused = f.run("verify", ["--quick"], env);
  assert.equal(refused.code, 2);
  assert.match(refused.out, /--local-integration/);
  assert.equal(f.run("verify", ["--quick", "--local-integration"]).code, 2, "flag without checkout");

  assert.equal(f.run("setup", ["--local-integration"], env).code, 0);
  assert.equal(f.run("resume").code, 1, "switching back to Hex invalidates setup");
  assert.equal(f.run("verify", ["--quick", "--local-integration"], env).code, 0);
  const s = f.summary(f.lastRun());
  assert.equal(s.data.source, "checkout");
  assert.equal(s.data.llmdb_checkout_revision, git(checkout, "rev-parse", "HEAD"));
  assert.ok(!JSON.stringify(s).includes(checkout), "checkout path stays out of the summary");
});
