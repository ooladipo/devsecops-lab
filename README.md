# devsecops-lab

A small Node.js API with deliberate security flaws, wired into a layered
DevSecOps pipeline. Every pull request is tested and scanned. New serious
findings block the merge. Coverage only warns.

> This app is vulnerable on purpose. Do not deploy it.

## The app and its flaws

| # | Flaw | Where | What an attacker gets |
|---|------|-------|------------------------|
| 1 | Hardcoded API key | `src/app.js` `PAYMENT_API_KEY` | Anyone with repo read access can use the key |
| 2 | SQL built from strings | `GET /users/search` | `?name=' OR '1'='1` returns every user |
| 3 | Weak password hash (MD5, no salt) | `hashPassword()` | Leaked hashes crack in seconds |
| 4 | Outdated dependency | `lodash@4.17.15` in `package.json` | Known CVEs, incl. prototype pollution (CVE-2020-8203) and command injection via `template` (CVE-2021-23337) |

Run it locally:

```bash
npm ci
npm test
npm start   # http://localhost:3000/health
```

## The pipeline at a glance

| Control | Runs when | Blocks merge? | Catches |
|---------|-----------|---------------|---------|
| Unit tests | Every PR, push to main | Yes | Broken behaviour, security regressions |
| Coverage check | Every PR | **No, warns only** | New code with no tests |
| SonarQube Cloud + severity gate | Every PR, push to main | Yes, on new High/Blocker issues and unreviewed High hotspots | SAST, secrets, weak crypto, bugs |
| CodeQL | Every PR, push to main, weekly | Yes, on High+ alerts (via ruleset) | Dataflow vulns: injection, XSS, path traversal |
| Dependabot alerts + security updates | Continuously | No, opens fix PRs | Known CVEs in dependencies |
| Dependabot version updates | Weekly | No, opens PRs | Drift in npm, Actions, Docker base image |
| Secret scanning + push protection | Every push | **Yes, rejects the push** | Known token formats (GitHub, AWS, Stripe, etc.) |
| Trivy image scan (optional) | PRs touching image inputs, push to main | Only if made required | OS and library CVEs in the built image |
| Ruleset on `main` | Always | Yes | Direct pushes, force pushes, skipped checks |

The idea is defence in depth. No single tool catches everything. Each layer has
a different blind spot.

---

## Controls in detail

### 1. Unit tests (`.github/workflows/ci.yml`, job `Tests`)

**What it does.** Runs `node --test` on every PR. Produces `coverage/lcov.info`.

**Why it exists.** Security fixes break things too. Tests prove the fix works
and keep it fixed. `test/app.test.js` contains a security regression test for
the SQL injection, marked `todo` until the bug is fixed.

**Developer fixes a failure by:** running `npm test` locally, reading the
failing assertion, fixing the code or the test. Never by deleting the test.

### 2. Coverage check (warning only)

**What it does.** `scripts/coverage-warn.js` reads the lcov file. Below 80% line
coverage it prints a yellow GitHub annotation. It always exits 0.

**Why it warns and does not block.** A hard coverage gate gets gamed with
assertion-free tests. It also blocks urgent security fixes for a metric that
says nothing about security. Visible, not blocking, keeps the signal honest.

**Developer fixes a warning by:** adding tests for the new code. Optional, but
reviewers will ask.

### 3. SonarQube Cloud scan + severity gate (job `Sonar severity gate`)

**What it does.** The scan action uploads source and coverage to SonarQube
Cloud. Then `scripts/sonar-severity-gate.sh`:

1. Waits for Sonar to finish processing.
2. Queries the API for **open issues on new code** in the PR with impact
   severity `BLOCKER` or `HIGH`, in the `SECURITY` or `RELIABILITY` qualities.
3. Queries for **unreviewed security hotspots** with `HIGH` vulnerability
   probability.
4. Fails the job if either count is above zero, and lists each finding.

**Why a script and not a custom quality gate?** The SonarQube Cloud Free plan
only allows the built-in "Sonar way" gate. That gate also fails on new-code
coverage below 80%. We want the opposite: block on severity, warn on coverage.
So the script is the required check, and the scanner does not wait on Sonar's
own gate (`sonar.qualitygate.wait=false`). Sonar's own PR check may still show
red for coverage. It is not a required check, so it does not block.

On a paid plan you would do this natively instead. Create a custom gate with:
- Security issues on new code: blocks on High or higher (or "Security rating on
  new code worse than C" in the older ratings model, since D means at least one
  critical/high and E means blocker)
- Reliability issues on new code: same
- Security hotspots reviewed on new code: 100%
- No coverage condition (keep coverage in the CI warning instead)

**Why "new code" only?** This is Sonar's "Clean as You Code" approach. Legacy
debt does not block today's PR. Every PR must not make things worse. The four
flaws already on `main` are legacy. A PR adding a fifth gets blocked.

**Issue vs hotspot.** An issue is a confirmed problem. A hotspot is
security-sensitive code that a human must review, e.g. use of MD5 or a string
that looks like a secret. A hotspot is fine if reviewed and justified.

**Developer fixes a failure by:**
1. Opening the Sonar link in the job summary.
2. For an issue: fix the code. Read the rule's "How can I fix it?" tab.
3. For a hotspot: fix it, or mark it Safe in Sonar with a written reason if it
   genuinely is (needs project admin rights). Re-run the job.
4. A false positive issue can be marked "Accepted" or "False positive" in Sonar
   with a comment. That decision is logged and reviewable.

Tuning: set `BLOCK_SEVERITIES` or `BLOCK_HOTSPOT_PROBABILITIES` in the workflow
env to widen or narrow the gate, e.g. add `MEDIUM`.

### 4. CodeQL (`.github/workflows/codeql.yml`)

**What it does.** GitHub's semantic code analysis. Builds a database of the
code and runs the `security-extended` query suite. Results appear inline on the
PR diff and in Security > Code scanning.

**Why both CodeQL and Sonar?** Different engines, different rules. CodeQL is
strong at dataflow, tracing user input (a "source") to a dangerous function (a
"sink"), like `req.query` flowing into SQL or `exec`. Sonar adds code quality,
hotspot review and coverage. Overlap is acceptable. Gaps are not.

**How it blocks.** Not by the workflow failing. By the ruleset's
"Require code scanning results" rule, set to block on security alerts of High
or higher.

**Developer fixes a failure by:** clicking the alert on the PR, reading the
dataflow path it shows, and breaking the path. Usually a parameterised query,
an allowlist, or an encoding function. A true false positive can be dismissed
with a reason by someone with write access. Dismissals are audited.

Note: use either this advanced workflow or CodeQL "default setup" in settings.
Not both.

### 5. Dependabot (`.github/dependabot.yml` + repo settings)

**What it does.** Three things:
- **Alerts:** flags dependencies with known CVEs, from the GitHub Advisory DB.
- **Security updates:** opens a PR bumping the vulnerable package to the
  minimum fixed version. Here, `lodash` 4.17.15 gets a PR.
- **Version updates:** weekly PRs to keep npm packages, GitHub Actions SHAs and
  the Docker base image current.

**Why it exists.** Most of the code you ship is code you did not write. Known
CVEs in dependencies are the cheapest vulnerabilities for attackers to find.

**Developer handles it by:** reviewing the Dependabot PR, checking the
changelog for breaking changes, letting CI run, and merging. If the update
breaks things, fix forward. Do not just dismiss the alert. If the vulnerable
function is genuinely unreachable, dismiss with the reason "vulnerable code is
not actually used" and a note.

### 6. Secret scanning + push protection (repo settings)

**What it does.** Secret scanning finds known token formats in the full git
history and alerts. Push protection checks every push **before** it is
accepted and rejects it if it contains a known secret.

**Why both?** Scanning finds secrets already leaked, which then must be
rotated. Push protection stops the leak in the first place. Prevention is
cheaper than rotation.

**Limitation.** It only catches known patterns. The made-up key in
`src/app.js` gets past it. Sonar and code review are the backstop.

**Developer fixes a blocked push by:**
1. Removing the secret from the commit (`git reset` or `git commit --amend`,
   then rewrite the history if it is in an older commit).
2. Moving it to an environment variable or a secrets manager.
3. If the secret ever reached a remote, **rotating it**. Deleting the commit is
   not enough. Assume it was copied.
4. Bypass is possible with a reason (false positive, used in tests). Bypasses
   are logged and can be set to require approval.

### 7. Trivy image scan (`.github/workflows/trivy.yml`, optional)

**What it does.** Builds the Docker image and scans the OS packages and the
Node modules inside it. Uploads results to code scanning. Fails on fixable
Critical or High CVEs (`ignore-unfixed: true`).

**Why it exists.** Source scanning misses the base image. `node:24-slim` ships
Debian packages with their own CVEs. Trivy sees what actually runs.

**Why `ignore-unfixed`?** A CVE with no available fix gives the developer
nothing to do. Blocking on it creates noise and teaches people to bypass. Track
those through the Security tab instead.

**Why the action is pinned to a SHA.** In March 2026 attackers force-pushed
most `aquasecurity/trivy-action` version tags to credential-stealing code
(CVE-2026-33634). Any workflow using `@0.34.2`-style tags ran malware. A tag can
be moved. A commit SHA cannot. Every action in this repo is pinned by SHA, and
Dependabot keeps the pins current.

**Developer fixes a failure by:** bumping the base image tag, or the
vulnerable package, rebuilding, and rescanning. For a lodash CVE in the image,
the fix is the same Dependabot bump.

### 8. Ruleset on `main` (repo settings)

**What it does.** Requires a pull request, requires the checks above to pass,
blocks force pushes and branch deletion, and blocks on CodeQL High+ alerts.

**Why it exists.** Scanners that can be skipped are suggestions. The ruleset
turns them into controls. It also means even the repo owner goes through the
same path.

### Workflow hardening, applied throughout

- `permissions: contents: read` at the top of each workflow. Jobs request
  `security-events: write` only where they upload results.
- `persist-credentials: false` on checkout, so the token is not left in
  `.git/config` for later steps.
- All third-party actions pinned to full commit SHAs.
- `SONAR_TOKEN` is a repo secret. PRs from forks do not get secrets, so the
  Sonar job skips for them instead of failing with a confusing error.
- The container runs as the non-root `node` user.

## Fixing the four flaws

| Flaw | Fix |
|------|-----|
| Hardcoded key | `const PAYMENT_API_KEY = process.env.PAYMENT_API_KEY;` and store it in a secrets manager. Rotate the old one. |
| SQL injection | Parameterised query: `'... WHERE username = ?', [name]` |
| MD5 | `crypto.scrypt(password, salt, 64)` with a random 16-byte salt per user, stored with the hash. Or bcrypt/argon2. Compare with `crypto.timingSafeEqual`. |
| Old lodash | Merge the Dependabot PR to `4.17.21` or later. |

See `demo-prs/README.md` for three PRs that prove the controls work.
