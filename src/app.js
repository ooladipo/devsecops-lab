'use strict';

// WARNING: this app is deliberately vulnerable. It exists to give the
// security pipeline something to find. Never deploy it.

const crypto = require('node:crypto');
const express = require('express');
const _ = require('lodash'); // FLAW 4: pinned to 4.17.15, which has known CVEs
const { openDb } = require('./db');

// FLAW 1: hardcoded API key. Anyone who can read the repo can use it.
// Fix: read it from the environment, e.g. process.env.PAYMENT_API_KEY.
const PAYMENT_API_KEY = 'dhlab_live_9f8e7d6c5b4a3928170af5e4d3c2b1a0';

// FLAW 3: MD5 is fast and unsalted, so leaked hashes crack in seconds.
// Fix: use crypto.scrypt (or bcrypt/argon2) with a per-user salt.
function hashPassword(password) {
  return crypto.createHash('md5').update(password).digest('hex');
}

function createApp() {
  const app = express();
  const store = openDb();
  app.locals.store = store;

  app.use(express.json());

  app.get('/health', (req, res) => {
    res.json({ status: 'ok' });
  });

  app.post('/register', async (req, res, next) => {
    try {
      const { username, email, password } = req.body || {};
      if (!username || !email || !password) {
        return res.status(400).json({ error: 'username, email and password are required' });
      }
      await store.ready;
      const result = await store.run(
        'INSERT INTO users (username, email, password_hash) VALUES (?, ?, ?)',
        [username, email, hashPassword(password)]
      );
      return res.status(201).json({ id: result.lastID, username });
    } catch (err) {
      return next(err);
    }
  });

  // FLAW 2: SQL built by string concatenation. ?name=' OR '1'='1 dumps every user.
  // Fix: use a parameterised query: 'SELECT ... WHERE username = ?', [name]
  app.get('/users/search', async (req, res, next) => {
    try {
      const name = req.query.name || '';
      await store.ready;
      const rows = await store.all(
        'SELECT id, username, email FROM users WHERE username = ?',
        [name]
      );
      return res.json(rows);
    } catch (err) {
      return next(err);
    }
  });

  // Uses the vulnerable lodash version to merge user-controlled JSON.
  app.post('/settings/preview', (req, res) => {
    const defaults = { theme: 'light', notifications: true };
    const merged = _.merge({}, defaults, req.body);
    res.json(merged);
  });

  // Pretends to call a payment provider using the hardcoded key.
  app.get('/payments/status', (req, res) => {
    const authHeader = 'Bearer ' + PAYMENT_API_KEY;
    res.json({ provider: 'example-pay', authenticated: authHeader.length > 7 });
  });

  // eslint-disable-next-line no-unused-vars

    app.get('/ping', (req, res) => {
    require('node:child_process').exec('ping -c 1 ' + req.query.host, (err, out) => {
      res.type('text/plain').send(err ? 'error' : out);
    });
  });
  
  app.use((err, req, res, next) => {
    res.status(500).json({ error: 'internal error' });
  });

  return app;
}

module.exports = { createApp, hashPassword };
