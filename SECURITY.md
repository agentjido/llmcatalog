# Security Policy

## Supported Versions

LLM Catalog is an application, not a package, and has no versioned releases.
Security fixes land on `main` and reach [llmcatalog.dev](https://llmcatalog.dev)
when a maintainer deploys an approved `main` commit. Older commits and
self-hosted copies are not patched separately; to get a fix, update to the
latest `main`.

The catalog data comes from [LLM DB](https://github.com/agentjido/llmdb).
Report a vulnerability in the `llm_db` package or the `@agentjido/llmdb` npm
package through the [LLM DB security policy](https://github.com/agentjido/llmdb/security/policy).

See the list of
[published security advisories](https://github.com/agentjido/llmcatalog/security/advisories).

## Report a Vulnerability

Report a suspected vulnerability with
[GitHub private vulnerability reporting](https://github.com/agentjido/llmcatalog/security/advisories/new).

Do not report a vulnerability in a public issue, discussion, or pull request.

Include this information when possible:

- A clear description of the vulnerability
- The affected URL, endpoint, or commit
- Reproduction steps or a proof of concept
- The affected files or functions
- The possible confidentiality, integrity, or availability impact
- Known workarounds or a proposed fix
- Whether you shared the information with another party
- Whether you want public credit

Do not include real API keys, access tokens, private prompts, or user data.

## What to Expect

We aim to acknowledge a report within two business days. We will assess its
scope and severity, keep the reporter informed of important changes, and
develop and test a fix in private.

We use coordinated vulnerability disclosure. We will agree on a public
disclosure date with the reporter and other coordinators. The date can depend
on severity, active exploitation, fix complexity, and downstream risk.

We will give public credit when the reporter requests it.

## Research Guidelines

Make a good-faith effort to:

- Avoid privacy violations
- Avoid service disruption or data destruction, including load testing
  llmcatalog.dev; run a local copy instead
- Access only the data that is necessary to demonstrate the vulnerability
- Keep vulnerability details private during the coordinated disclosure

We will not start legal action for good-faith security research that follows
this policy.

This project does not operate a bug bounty program or promise payment for
reports.
