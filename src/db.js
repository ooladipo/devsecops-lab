'use strict';

const sqlite3 = require('sqlite3');

// In-memory database. Every start is a clean slate, which keeps the lab simple.
function openDb() {
  const db = new sqlite3.Database(':memory:');

  const run = (sql, params = []) =>
    new Promise((resolve, reject) => {
      db.run(sql, params, function onRun(err) {
        if (err) return reject(err);
        resolve({ lastID: this.lastID, changes: this.changes });
      });
    });

  const all = (sql, params = []) =>
    new Promise((resolve, reject) => {
      db.all(sql, params, (err, rows) => (err ? reject(err) : resolve(rows)));
    });

  const ready = run(
    `CREATE TABLE IF NOT EXISTS users (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       username TEXT UNIQUE NOT NULL,
       email TEXT NOT NULL,
       password_hash TEXT NOT NULL
     )`
  );

  return { db, run, all, ready, close: () => new Promise((r) => db.close(r)) };
}

module.exports = { openDb };
