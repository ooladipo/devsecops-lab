# Demo pull requests

Three small PRs that prove the controls work. Run them after setup.
Each one shows a control doing its job. Screenshot the result for your notes.

## Demo 1: fix the SQL injection (gate passes)

```bash
git checkout -b fix/sql-injection
```

In `src/app.js`, replace the search query with a parameterised one:

```js
const rows = await store.all(
  'SELECT id, username, email FROM users WHERE username = ?',
  [name]
);
```

In `test/app.test.js`, remove `{ todo: true }` from the injection test.
The test now passes and guards the fix forever.

```bash
git commit -am "fix: parameterise user search query"
git push -u origin fix/sql-injection
```

Open the PR. Expect: Tests green. Sonar severity gate green. CodeQL closes the
`js/sql-injection` alert once merged.

## Demo 2: introduce a new critical flaw (gate blocks)

```bash
git checkout main && git pull
git checkout -b feat/ping-endpoint
```

Add this endpoint to `src/app.js`, above the error handler.
It passes user input straight into a shell. Classic command injection.

```js
const { exec } = require('node:child_process');

app.get('/ping', (req, res) => {
  exec('ping -c 1 ' + req.query.host, (err, stdout) => {
    res.type('text/plain').send(err ? 'error' : stdout);
  });
});
```

```bash
git commit -am "feat: add ping endpoint"
git push -u origin feat/ping-endpoint
```

Open the PR. Expect:
- Sonar severity gate red, listing the command injection finding.
- CodeQL red, flagging `js/command-line-injection` inline on the diff.
- Coverage warning (the new code has no test), but no block from coverage.
- Merge button blocked by the ruleset.

Then fix it with `execFile('ping', ['-c', '1', host])` plus input validation,
push again and watch the checks go green. Or close the PR.

## Demo 3: push protection blocks a real-format secret

1. Create a GitHub fine-grained personal access token with **no permissions**
   and a 1-day expiry. It can do nothing, but it matches GitHub's token pattern.
2. Paste it into a file, commit, and push:

```bash
git checkout -b test/push-protection
echo "GITHUB_TOKEN=<paste token here>" > leak.env
git add leak.env && git commit -m "test: push protection"
git push -u origin test/push-protection
```

Expect the push to be **rejected** before it reaches GitHub, with a link to the
blocked secret. Then:

```bash
git reset --hard HEAD~1
```

Delete the token in GitHub settings. Done.

Note: the hardcoded key in `src/app.js` does NOT trigger push protection. It is
a made-up format, not a known provider pattern. That gap is the point: push
protection catches known token formats, SAST and review catch the rest.
