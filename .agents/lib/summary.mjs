// Builds and reads the saved run summary (schema v1). Runs offline and never starts Mix.
//   node summary.mjs write <run-dir>
//   node summary.mjs show <run-dir> [--json]   (CURRENT_SHA, CURRENT_LOCK_DIGEST and
//                                               CURRENT_WORKTREE_DIGEST describe the checkout)
import fs from "node:fs";
import path from "node:path";

const EXIT = { passed: 0, failed: 1, incomplete: 3, stale: 4 };

const readEnvFile = (file) =>
  Object.fromEntries(
    fs
      .readFileSync(file, "utf8")
      .split("\n")
      .filter(Boolean)
      .map((line) => [line.slice(0, line.indexOf("=")), line.slice(line.indexOf("=") + 1)]),
  );

// Test counts from the last ExUnit summary or node --test, or null when none is found.
// ExUnit before 1.20: "1 doctest, 12 tests, 1 failure, 2 excluded, 1 invalid".
// ExUnit 1.20 reports selected tests, for example "Result: 68/70 passed, 6437 excluded".
function counts(log, selectedOnly = false) {
  function result(tests, failures, excluded, skipped, alreadySelected) {
    if (!selectedOnly) return { tests, failures, excluded, skipped };
    if (failures > 0) return "failed";
    return alreadySelected ? tests : Math.max(0, tests - excluded - skipped);
  }

  const plain = log.replace(/\x1b\[[0-9;]*m/g, "");
  const line = [...plain.matchAll(/^\s*(?:Result: .*\d+ (?:tests?|passed|failed|excluded|skipped|invalid)\b.*|(?:\d+ doctests?, )?\d+ tests?, \d+ failures?.*)$/gm)].pop();
  if (line) {
    const n = {};
    for (const [, v, k] of line[0].matchAll(/(\d+) (doctest|test|passed|failed|failure|invalid|excluded|skipped)s?\b/g)) n[k] = (n[k] || 0) + +v;
    const ratio = line[0].match(/Result: (\d+)\/(\d+) passed/);
    if (ratio) {
      const tests = Number(ratio[2]);
      return result(tests, tests - Number(ratio[1]), n.excluded || 0, n.skipped || 0, true);
    }
    const failures = (n.failed || 0) + (n.failure || 0) + (n.invalid || 0);
    const tests = "test" in n || "doctest" in n ? (n.test || 0) + (n.doctest || 0) : (n.passed || 0) + failures;
    return result(tests, failures, n.excluded || 0, n.skipped || 0, line[0].trimStart().startsWith("Result:"));
  }
  const node = Object.fromEntries([...plain.matchAll(/^(?:# |ℹ )(tests|pass|fail|skipped) (\d+)$/gm)].map(([, k, v]) => [k, +v]));
  return "tests" in node ? result(node.tests, node.fail ?? 0, 0, node.skipped ?? 0, false) : null;
}

const known = (digest) => /^[0-9a-f]{40,64}$/.test(digest || "");

function build(runDir) {
  const meta = readEnvFile(path.join(runDir, "meta.env"));
  const tsv = path.join(runDir, "steps.tsv");
  const steps = (fs.existsSync(tsv) ? fs.readFileSync(tsv, "utf8") : "")
    .split("\n")
    .filter(Boolean)
    .map((line) => {
      const [name, status, code, duration, log, command] = line.split("\t");
      const logPath = path.join(runDir, log);
      const text = fs.existsSync(logPath) ? fs.readFileSync(logPath, "utf8") : "";
      return {
        name,
        command,
        status,
        exit_code: code === "" ? null : +code,
        duration_ms: +duration,
        counts: counts(text),
        log,
      };
    });
  const pick = (prefix) =>
    Object.fromEntries(Object.entries(meta).filter(([k]) => k.startsWith(prefix)).map(([k, v]) => [k.slice(prefix.length), v]));
  const catalogFile = path.join(runDir, "catalog.json");
  const benchFile = path.join(runDir, "benchmark.json");
  const finished = !fs.existsSync(path.join(runDir, "interrupted"));
  const checkoutKnown = meta["data.source"] !== "checkout" ||
    (known(meta["data.llmdb_checkout_lock"]) && known(meta["data.llmdb_checkout_revision"]) && known(meta["data.llmdb_checkout_digest"]));
  const identified = checkoutKnown && known(meta.sha) && known(meta.lock_digest) && known(meta.worktree_digest);
  const status = steps.some((s) => s.status === "failed")
    ? "failed"
    : !finished || !identified || steps.length === 0 || steps.some((s) => s.status !== "passed")
      ? "incomplete"
      : "passed";
  return {
    schema_version: +meta.schema_version,
    sha: meta.sha,
    dirty: meta.dirty === "true",
    worktree_digest: meta.worktree_digest,
    lock_digest: meta.lock_digest,
    started_at: meta.started_at,
    tools: pick("tool."),
    scope: meta.scope,
    data: {
      ...pick("data."),
      catalog: fs.existsSync(catalogFile) ? JSON.parse(fs.readFileSync(catalogFile, "utf8")) : null,
    },
    ...(fs.existsSync(benchFile) ? { benchmark: JSON.parse(fs.readFileSync(benchFile, "utf8")) } : {}),
    status,
    steps,
  };
}

function verdict(summary) {
  const failure = summary.steps.find((s) => s.status === "failed") || summary.steps.find((s) => s.status === "incomplete");
  const lines = [`${summary.status}: ${summary.scope} on ${summary.sha.slice(0, 12)}${summary.dirty ? " (dirty)" : ""}, ${summary.data.source} catalog${summary.data.catalog?.snapshot_id ? ` ${summary.data.catalog.snapshot_id}` : ""}`];
  if (summary.freshness === "stale") lines.push(`stale: the checkout changed since this run (${summary.stale_reasons.join(", ")}). Run it again.`);
  if (failure) lines.push(`first ${failure.status === "failed" ? "failure" : "incomplete step"}: ${failure.name} (exit ${failure.exit_code}) \`${failure.command}\`, see ${failure.log}`);
  else if (summary.status === "incomplete") lines.push("incomplete: the run stopped early or a commit, lockfile or worktree digest is unknown.");
  return lines.join("\n");
}

const [mode, runDir, flag] = process.argv.slice(2);
if (mode === "tests") {
  // The shell checks for failures and empty selections even when the command exits zero.
  console.log(counts(fs.readFileSync(runDir, "utf8"), true) ?? "unknown");
  process.exit(0);
}
if (!runDir || !fs.existsSync(path.join(runDir, "meta.env"))) {
  console.error(`error: ${runDir || "<run-dir>"} is not a run directory`);
  process.exit(2);
}

if (mode === "write") {
  const summary = build(runDir);
  fs.writeFileSync(path.join(runDir, "summary.json"), JSON.stringify(summary, null, 2) + "\n");
  console.log(verdict(summary));
  process.exit(EXIT[summary.status]);
}

const file = path.join(runDir, "summary.json");
const summary = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : { ...build(runDir), status: "incomplete" };
const reasons = [
  ["sha", process.env.CURRENT_SHA],
  ["lock_digest", process.env.CURRENT_LOCK_DIGEST],
  ["worktree_digest", process.env.CURRENT_WORKTREE_DIGEST],
].filter(([key, current]) => !known(current) || summary[key] !== current).map(([key]) => key);
if (summary.data.source !== process.env.CURRENT_SOURCE) reasons.push("data_source");
if (summary.data.source === "checkout") {
  const lock = process.env.CURRENT_CHECKOUT_LOCK;
  if (!known(lock) || summary.data.llmdb_checkout_lock !== lock) reasons.push("llmdb_checkout_lock");
  const { CURRENT_CHECKOUT_REVISION: revision, CURRENT_CHECKOUT_DIGEST: digest } = process.env;
  if (!known(revision) || summary.data.llmdb_checkout_revision !== revision) reasons.push("llmdb_checkout_revision");
  if (!known(digest) || summary.data.llmdb_checkout_digest !== digest) reasons.push("llmdb_checkout_digest");
}
summary.freshness = reasons.length ? "stale" : "current";
summary.stale_reasons = reasons;
console.log(flag === "--json" ? JSON.stringify(summary, null, 2) : verdict(summary));
process.exit(summary.status === "passed" && reasons.length ? EXIT.stale : EXIT[summary.status]);
