import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";

const required = ["Phoenix checks (Elixir 1.18)", "Phoenix checks (Elixir 1.20.5)"];

// Read public evidence without giving the deployment token Actions permissions.
async function read(path) {
  const response = await fetch(`https://api.github.com/repos/agentjido/llmcatalog/${path}`, {
    signal: AbortSignal.timeout(15000),
  });
  if (!response.ok) throw new Error(`Cannot verify ${path} (HTTP ${response.status})`);
  return response.json();
}

export async function verify(env, checkout, get = read) {
  const sha = env.CANDIDATE;
  if (env.GITHUB_REF !== "refs/heads/main" || !/^[0-9a-f]{40}$/.test(sha) ||
      sha !== env.GITHUB_SHA || sha !== checkout || env.GITHUB_RUN_ATTEMPT !== "1") {
    throw new Error("Use a fresh dispatch on main for the exact approved SHA");
  }

  const filter = `branch=main&head_sha=${sha}`;
  const ci = await get(`actions/workflows/ci.yml/runs?event=push&${filter}&per_page=1`);
  const run = ci.workflow_runs[0];
  if (!run || run.head_sha !== sha || run.conclusion !== "success" || run.status !== "completed") {
    throw new Error("Missing or unsuccessful main push CI");
  }
  const { jobs } = await get(`actions/runs/${run.id}/jobs?filter=latest&per_page=100`);
  for (const name of required) {
    const lane = jobs.filter(job => job.name === name);
    if (lane.length !== 1 || lane[0].conclusion !== "success" || lane[0].head_sha !== sha) {
      throw new Error(`Missing or unsuccessful ${name}`);
    }
  }

  const history = await get(`actions/workflows/fly-prod.yml/runs?${filter}&per_page=100`);
  if (history.total_count !== history.workflow_runs.length ||
      !history.workflow_runs.some(r => String(r.id) === env.GITHUB_RUN_ID)) {
    throw new Error("Incomplete production run history");
  }
  for (const prior of history.workflow_runs) {
    if (String(prior.id) === env.GITHUB_RUN_ID) continue;
    if (prior.status !== "completed") throw new Error("Another promotion is pending");
    if (prior.conclusion === "success") throw new Error(`Already promoted by run ${prior.id}`);
    const previous = await get(`actions/runs/${prior.id}/jobs?per_page=100`);
    if (previous.total_count !== previous.jobs.length || previous.jobs.some(job =>
      job.steps.some(step => step.name === "Deploy to Fly" && step.conclusion !== "skipped"))) {
      throw new Error(`Inspect previous production attempt ${prior.id} before recovery`);
    }
  }
  if ((await get("git/ref/heads/main")).object.sha !== sha) throw new Error("Stale candidate");
  return run.id;
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const checkout = execFileSync("git", ["rev-parse", "HEAD"], { encoding: "utf8" }).trim();
  const ci = await verify(process.env, checkout);
  console.log(`Run ${process.env.GITHUB_RUN_ID} promoting ${checkout} after CI ${ci}`);
}
