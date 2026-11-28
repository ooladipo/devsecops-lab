'use strict';

const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { createApp } = require('../src/app');

let server;
let base;

before(async () => {
  const app = createApp();
  await new Promise((resolve) => {
    server = app.listen(0, resolve);
  });
  base = `http://127.0.0.1:${server.address().port}`;
});

after(async () => {
  await new Promise((resolve) => server.close(resolve));
});

const post = (path, body) =>
  fetch(base + path, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });

test('GET /health returns ok', async () => {
  const res = await fetch(base + '/health');
  assert.equal(res.status, 200);
  assert.deepEqual(await res.json(), { status: 'ok' });
});

test('POST /register creates a user', async () => {
  const res = await post('/register', { username: 'alice', email: 'alice@example.com', password: 'correct horse' });
  assert.equal(res.status, 201);
  const body = await res.json();
  assert.equal(body.username, 'alice');
});

test('POST /register rejects missing fields', async () => {
  const res = await post('/register', { username: 'bob' });
  assert.equal(res.status, 400);
});

test('GET /users/search finds an existing user', async () => {
  await post('/register', { username: 'carol', email: 'carol@example.com', password: 'pw' });
  const res = await fetch(base + '/users/search?name=carol');
  const rows = await res.json();
  assert.equal(rows.length, 1);
  assert.equal(rows[0].username, 'carol');
});

// Security regression test. It is marked "todo" because the bug is still there.
// When you fix FLAW 2, remove { todo: true } so the test guards the fix forever.
test('GET /users/search is not injectable', { todo: true }, async () => {
  const payload = encodeURIComponent("' OR '1'='1");
  const res = await fetch(base + '/users/search?name=' + payload);
  const rows = await res.json();
  assert.equal(rows.length, 0, 'injection payload should match nobody');
});
