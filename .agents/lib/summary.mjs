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

// Test counts from ExUnit ("3 doctests, 12 tests, 1 failure, 2 excluded") or node --test.
function counts(log) {
  const exunit = [...log.matchAll(/(?:(\d+) doctests?, )?(\d+) tests?, (\d+) failures?(?:, (\d+) excluded)?(?:, (\d+) skipped)?/g)].pop();
  if (exunit) {
    const [, doctests, tests, failures, excluded, skipped] = exunit;
    return { tests: +tests + +(doctests || 0), failures: +failures, excluded: +(excluded || 0), skipped: +(skipped || 0) };
  }
  const node = Object.fromEntries([...log.matchAll(/^(?:# |ℹ )(tests|pass|fail|skipped) (\d+)$/gm)].map(([, k, v]) => [k, +v]));
  return "tests" in node ? { tests: node.tests, failures: node.fail ?? 0, excluded: 0, skipped: node.skipped ?? 0 } : null;
}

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
  const status = steps.some((s) => s.status === "failed")
    ? "failed"
    : !finished || steps.length === 0 || steps.some((s) => s.status !== "passed")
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
  const failure = summary.steps.find((s) => s.status === "failed");
  const lines = [`${summary.status}: ${summary.scope} on ${summary.sha.slice(0, 12)}${summary.dirty ? " (dirty)" : ""}, ${summary.data.source} catalog${summary.data.catalog?.snapshot_id ? ` ${summary.data.catalog.snapshot_id}` : ""}`];
  if (summary.freshness === "stale") lines.push(`stale: the checkout changed since this run (${summary.stale_reasons.join(", ")}). Run it again.`);
  if (failure) lines.push(`first failure: ${failure.name} (exit ${failure.exit_code}) \`${failure.command}\`, see ${failure.log}`);
  else if (summary.status === "incomplete") lines.push("incomplete: the run stopped before every required step passed.");
  return lines.join("\n");
}

const [mode, runDir, flag] = process.argv.slice(2);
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
].filter(([key, current]) => current && summary[key] !== current).map(([key]) => key);
summary.freshness = reasons.length ? "stale" : "current";
summary.stale_reasons = reasons;
console.log(flag === "--json" ? JSON.stringify(summary, null, 2) : verdict(summary));
process.exit(summary.status === "passed" && reasons.length ? EXIT.stale : EXIT[summary.status]);
