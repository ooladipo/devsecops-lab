'use strict';

// Reads an lcov file and prints a GitHub Actions warning if line coverage is
// below the threshold. It never fails the build. Coverage is a signal, not a gate.
//
// Usage: node scripts/coverage-warn.js coverage/lcov.info 80

const fs = require('node:fs');

const file = process.argv[2] || 'coverage/lcov.info';
const threshold = Number(process.argv[3] || 80);

if (!fs.existsSync(file)) {
  console.log(`::warning title=Coverage::No coverage file found at ${file}`);
  process.exit(0);
}

let found = 0;
let hit = 0;
let currentFile = '';
for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
  if (line.startsWith('SF:')) currentFile = line.slice(3);
  // Only count application code, not the tests themselves.
  if (/(^|\/)test\//.test(currentFile)) continue;
  if (line.startsWith('LF:')) found += Number(line.slice(3));
  if (line.startsWith('LH:')) hit += Number(line.slice(3));
}

const pct = found === 0 ? 0 : (hit / found) * 100;
const msg = `Line coverage is ${pct.toFixed(1)}% (threshold ${threshold}%)`;

if (pct < threshold) {
  console.log(`::warning title=Coverage below ${threshold}%::${msg}. This does not block the merge.`);
} else {
  console.log(`::notice title=Coverage::${msg}`);
}

if (process.env.GITHUB_STEP_SUMMARY) {
  fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, `### Coverage\n${msg}\n`);
}
