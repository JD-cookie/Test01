import { DatabaseSync } from 'node:sqlite';
import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';

export type Db = DatabaseSync;

// Schema migrations, applied in order. Never edit a shipped entry; append a new one.
// Exported so tests can build a database at an older version from the shipped SQL.
export const MIGRATIONS: readonly string[] = [
  `
  CREATE TABLE users (
    id            TEXT PRIMARY KEY,           -- UUID v4
    email         TEXT NOT NULL UNIQUE,       -- normalized: trimmed + lowercased
    display_name  TEXT NOT NULL,
    password_hash TEXT NOT NULL,              -- scrypt$N$r$p$salt$hash
    created_at    TEXT NOT NULL               -- ISO 8601 UTC
  );
  CREATE TABLE sessions (
    token_hash  TEXT PRIMARY KEY,             -- SHA-256 hex of the bearer token
    user_id     TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  TEXT NOT NULL,
    expires_at  TEXT NOT NULL
  );
  CREATE INDEX sessions_user_id ON sessions(user_id);
  `,
  // 2: lets the expired-session sweep (sessions.ts) find its rows without scanning the table.
  `
  CREATE INDEX sessions_expires_at ON sessions(expires_at);
  `,
];

/** How long opening the database waits for another process's migration, in milliseconds. */
const MIGRATION_BUSY_TIMEOUT_MS = 5000;

export function openDb(path: string): Db {
  if (path !== ':memory:') mkdirSync(dirname(path), { recursive: true });
  const db = new DatabaseSync(path);
  try {
    // Wait, rather than fail at once, while another process holds the write lock to migrate.
    db.exec(`PRAGMA busy_timeout = ${MIGRATION_BUSY_TIMEOUT_MS}`);
    db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;');
    migrate(db);
    // node:sqlite is synchronous, so a busy wait during a request would block the whole server.
    // From here on, a busy database fails at once, as it did before migrations waited.
    db.exec('PRAGMA busy_timeout = 0');
  } catch (err) {
    // Report the original error, even if closing fails too.
    try {
      db.close();
    } catch {
      // the original error is the one that matters
    }
    throw err;
  }
  return db;
}

function userVersion(db: Db): number {
  return (db.prepare('PRAGMA user_version').get() as { user_version: number }).user_version;
}

/**
 * Applies the missing migrations, each in its own transaction. BEGIN IMMEDIATE takes the write
 * lock at the start, so a second process starting at the same moment waits for the first, then
 * reads user_version again inside its own transaction and skips what the first already applied.
 */
function migrate(db: Db): void {
  for (let v = userVersion(db); v < MIGRATIONS.length; v++) {
    db.exec('BEGIN IMMEDIATE');
    try {
      if (userVersion(db) <= v) {
        db.exec(MIGRATIONS[v]);
        db.exec(`PRAGMA user_version = ${v + 1}`);
      }
      db.exec('COMMIT');
    } catch (err) {
      // Report the migration's error, even if the rollback fails too.
      try {
        if (db.isTransaction) db.exec('ROLLBACK');
      } catch {
        // the migration's error is the one that matters
      }
      throw err;
    }
  }
}
