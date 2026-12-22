// Offline acceptance tests for the .agents commands: node --test .agents/test/*.test.mjs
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
  test) printf '%s\\n' "\${STUB_TEST_OUTPUT:-12 tests, 0 failures}"; exit "\${STUB_TEST_EXIT:-0}" ;;
esac
`;

function fixture({ path: hostPath = `${path.dirname(process.execPath)}:/usr/bin:/bin` } = {}) {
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
    ".gitignore": "/.agents/runs/\n/deps/\n/_build/\n",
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
    PATH: `${bin}:${hostPath}`,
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
  return { dir, repo, run, mixCalls, lastRun, summary, bin };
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
  assert.match(fs.readFileSync(path.join(f.lastRun(), "logs/preflight.log"), "utf8"), /fix: \.agents\/setup/);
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
  assert.match(verify.out, /catalog +failed \(exit 1\)\n    log: \.agents\/runs\/[^/]+\/logs\/catalog\.log\n/);
  assert.doesNotMatch(verify.out, /LoadError/, "raw log output stays in the log");
  assert.match(fs.readFileSync(path.join(f.lastRun(), "logs/catalog.log"), "utf8"), /LLMDB\.LoadError/);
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

  const lock = path.join(f.repo, "mix.lock");
  const tracked = fs.readFileSync(lock, "utf8");
  const localLock = path.join(f.repo, "_build/llmdb-checkout.lock");
  assert.match(f.run("preflight", [], env).out, /\.agents\/setup --local-integration/);
  assert.equal(f.run("setup", ["--local-integration"], env).code, 0);
  assert.ok(f.mixCalls().includes("deps.get"), "the checkout can have additional dependencies");
  assert.equal(fs.readFileSync(localLock, "utf8"), tracked);
  assert.equal(fs.readFileSync(lock, "utf8"), tracked);
  assert.equal(f.run("resume", [], env).code, 0);
  assert.equal(f.run("resume").code, 1, "switching back to Hex invalidates setup");
  assert.equal(f.run("verify", ["--quick", "--local-integration"], env).code, 0);
  const s = f.summary(f.lastRun());
  assert.equal(s.data.source, "checkout");
  assert.equal(s.data.llmdb_checkout_revision, git(checkout, "rev-parse", "HEAD"));
  assert.ok(!JSON.stringify(s).includes(checkout), "checkout path stays out of the summary");

  const report = f.lastRun();
  assert.equal(f.run("summarize", [report], env).code, 0);
  assert.equal(f.run("summarize", [report]).code, 4, "a checkout result cannot verify Hex");
  fs.appendFileSync(localLock, "change");
  assert.equal(f.run("resume", [], env).code, 1);
  assert.match(f.run("preflight", [], env).out, /\.agents\/setup --local-integration/);
  assert.equal(f.run("summarize", [report], env).code, 4, "checkout lock changed");
  fs.writeFileSync(localLock, tracked);
  assert.equal(f.run("summarize", [report], env).code, 0);
  fs.writeFileSync(path.join(checkout, "mix.exs"), "edit");
  assert.equal(f.run("resume", [], env).code, 1);
  assert.equal(f.run("summarize", [report], env).code, 4, "local data changed");
  git(checkout, "commit", "-qam", "change catalog inputs");
  const stale = f.run("summarize", ["--json", report], env);
  assert.equal(stale.code, 4);
  assert.ok(JSON.parse(stale.out).stale_reasons.includes("llmdb_checkout_revision"));
});

test("test counts cover ExUnit 1.20, older ExUnit and node output; exit codes win", () => {
  const f = fixture();
  f.run("setup");
  const cases = [
    ["Result: 1/2 passed, 1 skipped, 1 excluded\nFailed: 1 test", 2, 2, { tests: 2, failures: 1, excluded: 1, skipped: 1 }, "failed"],
    ["Result: 0/1 passed", 0, 1, { tests: 1, failures: 1, excluded: 0, skipped: 0 }, "failed"],
    ["Result: 29/34 passed\nFailed: 5 tests", 2, 2, { tests: 34, failures: 5, excluded: 0, skipped: 0 }, "failed"],
    ["12 tests, 0 failures, 12 excluded", 0, 1, { tests: 12, failures: 0, excluded: 12, skipped: 0 }, "failed"],
    ["# tests 3\n# pass 0\n# fail 0\n# skipped 3", 0, 1, { tests: 3, failures: 0, excluded: 0, skipped: 3 }, "failed"],
    ["Result: 70 passed, 6437 excluded", 0, 0, { tests: 70, failures: 0, excluded: 6437, skipped: 0 }, "passed"],
    ["Result: 68 passed, 2 failed, 1 skipped, 5 excluded", 2, 2, { tests: 70, failures: 2, excluded: 5, skipped: 1 }, "failed"],
    ["Result: 0 tests, 6437 excluded", 0, 1, { tests: 0, failures: 0, excluded: 6437, skipped: 0 }, "failed"],
    ["Finished in 0.1 seconds\n1 doctest, 12 tests, 1 failure, 3 excluded, 1 invalid", 2, 2, { tests: 13, failures: 2, excluded: 3, skipped: 0 }, "failed"],
    ["\x1b[32m12 tests, 0 failures\x1b[0m", 0, 0, { tests: 12, failures: 0, excluded: 0, skipped: 0 }, "passed"],
    ["0 tests, 0 failures, 40 excluded", 0, 1, { tests: 0, failures: 0, excluded: 40, skipped: 0 }, "failed"],
    ["Result: 70 passed, 6437 excluded", 5, 5, { tests: 70, failures: 0, excluded: 6437, skipped: 0 }, "failed"],
    ["compiled, but printed no summary", 0, 3, null, "incomplete"],
    ["compiled, but printed no summary", 9, 9, null, "failed"],
  ];
  for (const [output, exit, expected, counts, status] of cases) {
    const verify = f.run("verify", ["--quick"], { STUB_TEST_OUTPUT: output, STUB_TEST_EXIT: String(exit) });
    assert.equal(verify.code, expected, `${output} exit ${exit}: ${verify.out}`);
    const s = f.summary(f.lastRun());
    const step = s.steps.find((x) => x.name === "test");
    assert.deepEqual([step.status, step.exit_code, step.counts], [status, exit, counts], output);
    assert.equal(s.status, status === "passed" ? "passed" : status);
    assert.equal(f.run("summarize", [f.lastRun()]).code, { passed: 0, failed: 1, incomplete: 3 }[status], output);
  }
});

// Host tools without sha256sum, as on macOS. "shasum" is a node stand-in when present.
function hostWithout(dir, names, shasum) {
  const host = path.join(dir, "host-bin");
  fs.mkdirSync(host);
  for (const d of [path.dirname(process.execPath), "/usr/bin", "/bin"]) {
    for (const name of fs.readdirSync(d)) {
      if (names.includes(name) || fs.existsSync(path.join(host, name))) continue;
      fs.symlinkSync(path.join(d, name), path.join(host, name));
    }
  }
  if (shasum) {
    fs.writeFileSync(path.join(host, "shasum"), `#!${process.execPath}
const [, , , , file] = process.argv;
const data = require("fs").readFileSync(file === "-" ? 0 : file);
console.log(require("crypto").createHash("sha256").update(data).digest("hex") + "  " + file);
`, { mode: 0o755 });
  }
  return host;
}

test("digests fall back to shasum and are never trusted when unavailable", () => {
  const reference = fixture();
  reference.run("setup");
  fs.writeFileSync(path.join(reference.repo, "untracked.txt"), "local edit\n");
  assert.equal(reference.run("verify", ["--quick"]).code, 0);
  const expected = reference.summary(reference.lastRun());

  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "llmcatalog-host-"));
  const mac = fixture({ path: hostWithout(tmp, ["sha256sum", "shasum"], true) });
  assert.equal(mac.run("setup").code, 0);
  fs.writeFileSync(path.join(mac.repo, "untracked.txt"), "local edit\n");
  assert.equal(mac.run("verify", ["--quick"]).code, 0);
  const s = mac.summary(mac.lastRun());
  assert.equal(s.lock_digest, expected.lock_digest);
  assert.match(s.worktree_digest, /^[0-9a-f]{64}$/);
  assert.equal(s.dirty, true);
  assert.equal(mac.run("summarize", [mac.lastRun()]).code, 0);
  fs.writeFileSync(path.join(mac.repo, "untracked.txt"), "another edit\n");
  assert.equal(mac.run("summarize", [mac.lastRun()]).code, 4, "untracked content changes are stale");

  const tmp2 = fs.mkdtempSync(path.join(os.tmpdir(), "llmcatalog-host-"));
  const none = fixture({ path: hostWithout(tmp2, ["sha256sum", "shasum"], false) });
  none.run("setup");
  const verify = none.run("verify", ["--quick"]);
  assert.equal(verify.code, 3, verify.out);
  const n = none.summary(none.lastRun());
  assert.equal(n.status, "incomplete");
  assert.equal(n.worktree_digest, "unavailable");
  assert.ok(n.steps.every((x) => x.status === "passed"));
  assert.equal(none.run("summarize", [none.lastRun()]).code, 3);
  const json = JSON.parse(none.run("summarize", ["--json", none.lastRun()]).out);
  assert.deepEqual(json.stale_reasons, ["lock_digest", "worktree_digest"]);
});
