import { test, mock } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { buildApp } from '../src/app.ts';
import { MIGRATIONS, openDb, type Db } from '../src/db.ts';
import { deleteExpiredSessions, runSweep, SWEEP_INTERVAL_MS } from '../src/sessions.ts';

const HOUR = 60 * 60 * 1000;
const START = Date.parse('2026-06-01T12:00:00.000Z');

/** A fresh folder for a file database, removed when the test ends. */
function tempDbPath(t: { after(fn: () => void): void }): string {
  const dir = mkdtempSync(join(tmpdir(), 'test01-sessions-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return join(dir, 'test.db');
}

let userCount = 0;
/** Adds a user (sessions need one) and a session that expires at `expiresAt`. Returns its hash. */
function addSession(db: Db, expiresAt: Date | string): string {
  const id = `user-${++userCount}`;
  db.prepare(
    'INSERT INTO users (id, email, display_name, password_hash, created_at) VALUES (?, ?, ?, ?, ?)',
  ).run(id, `${id}@example.com`, id, 'x', new Date(START).toISOString());
  const hash = `hash-${id}`;
  const expires = typeof expiresAt === 'string' ? expiresAt : expiresAt.toISOString();
  db.prepare(
    'INSERT INTO sessions (token_hash, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)',
  ).run(hash, id, new Date(START).toISOString(), expires);
  return hash;
}

function sessionHashes(db: Db): string[] {
  return (db.prepare('SELECT token_hash FROM sessions ORDER BY token_hash').all() as {
    token_hash: string;
  }[]).map((r) => r.token_hash);
}

/** A database at version 1, in WAL mode as openDb makes them: only migration 1's own SQL. */
function makeVersion1(path: string): void {
  const db = new DatabaseSync(path);
  db.exec('PRAGMA journal_mode = WAL');
  db.exec(MIGRATIONS[0]);
  db.exec('PRAGMA user_version = 1');
  db.close();
}

/** A pragma's row, as a plain object (node:sqlite rows have a null prototype). */
function pragma(db: Db, name: 'user_version' | 'busy_timeout'): object {
  return { ...db.prepare(`PRAGMA ${name}`).get() };
}

function recordingLog() {
  const calls: { level: 'info' | 'error'; args: unknown[] }[] = [];
  return {
    calls,
    log: {
      info: (...args: unknown[]) => void calls.push({ level: 'info', args }),
      error: (...args: unknown[]) => void calls.push({ level: 'error', args }),
    },
  };
}

// 1
test('deleteExpiredSessions deletes an expired row, keeps a valid one, and returns 1', () => {
  const db = openDb(':memory:');
  const now = new Date(START);
  const expired = addSession(db, new Date(START - 1000));
  const valid = addSession(db, new Date(START + HOUR));
  assert.equal(deleteExpiredSessions(db, now), 1);
  assert.deepEqual(sessionHashes(db), [valid]);
  assert.ok(!sessionHashes(db).includes(expired));
  db.close();
});

// 2
test('a session whose expires_at equals now is deleted', () => {
  const db = openDb(':memory:');
  addSession(db, new Date(START));
  assert.equal(deleteExpiredSessions(db, new Date(START)), 1);
  assert.deepEqual(sessionHashes(db), []);
  db.close();
});

// 3
test('a sweep with nothing expired deletes nothing and returns 0', () => {
  const db = openDb(':memory:');
  const valid = addSession(db, new Date(START + 1));
  assert.equal(deleteExpiredSessions(db, new Date(START)), 0);
  assert.deepEqual(sessionHashes(db), [valid]);
  db.close();
});

// 4
test('the startup sweep deletes expired rows before the app is ready', async (t) => {
  const path = tempDbPath(t);
  const db = openDb(path);
  addSession(db, new Date(Date.now() - 1000));
  const valid = addSession(db, new Date(Date.now() + HOUR));
  db.close();

  const app = buildApp({ dbPath: path });
  await app.ready();
  const check = new DatabaseSync(path);
  assert.deepEqual(sessionHashes(check), [valid]);
  check.close();
  await app.close();
});

test('a busy database at startup does not stop the server from starting', async (t) => {
  const path = tempDbPath(t);
  const db = openDb(path);
  addSession(db, new Date(Date.now() - 1000));
  db.close();

  const lock = new DatabaseSync(path);
  lock.exec('BEGIN IMMEDIATE');
  try {
    const app = buildApp({ dbPath: path });
    await app.ready();
    const res = await app.inject({ method: 'GET', url: '/api/health' });
    assert.equal(res.statusCode, 200);
    await app.close();
  } finally {
    lock.exec('ROLLBACK');
    lock.close();
  }
});

// 5
test('an expired token gets 401 before and after the sweep deletes its row', async (t) => {
  const path = tempDbPath(t);
  const app = buildApp({ dbPath: path });
  const signup = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/signup',
    payload: { email: 'bob@example.com', password: 'correct horse', displayName: 'Bob' },
  });
  assert.equal(signup.statusCode, 201);
  const { token } = signup.json();
  const me = () =>
    app.inject({ method: 'GET', url: '/api/v1/me', headers: { authorization: `Bearer ${token}` } });
  assert.equal((await me()).statusCode, 200);

  const other = new DatabaseSync(path);
  other.prepare('UPDATE sessions SET expires_at = ?').run(new Date(Date.now() - 1000).toISOString());

  const before = await me();
  assert.equal(before.statusCode, 401);
  assert.equal(before.json().error.code, 'UNAUTHENTICATED');
  assert.equal(before.json().error.message, 'Your session has expired. Please log in again.');

  const { log, calls } = recordingLog();
  runSweep(other, log);
  assert.deepEqual(sessionHashes(other), []);
  assert.deepEqual(calls, [{ level: 'info', args: ['sessions: deleted 1 expired'] }]);

  const after = await me();
  assert.equal(after.statusCode, 401);
  assert.equal(after.json().error.code, 'UNAUTHENTICATED');
  assert.equal(after.json().error.message, 'Your session has expired. Please log in again.');
  other.close();
  await app.close();
});

// 6
test('the hourly sweep uses the time of each sweep, survives a failure, and stops on close', async (t) => {
  t.mock.timers.enable({ apis: ['setInterval', 'Date'], now: START });
  const path = tempDbPath(t);
  const db = openDb(path);
  const halfHour = addSession(db, new Date(START + HOUR / 2));
  const later = addSession(db, new Date(START + 10 * HOUR));
  db.close();

  // Wrap the mocked setInterval so the handle's unref is a mock before buildApp calls it.
  const mockedSetInterval = globalThis.setInterval;
  const unref = mock.fn();
  let handle: ReturnType<typeof setInterval> | undefined;
  const setIntervalSpy = t.mock.method(
    globalThis,
    'setInterval',
    (...args: Parameters<typeof setInterval>) => {
      handle = mockedSetInterval(...args);
      handle.unref = unref as unknown as typeof handle.unref;
      return handle;
    },
  );

  const app = buildApp({ dbPath: path });
  await app.ready();
  assert.equal(SWEEP_INTERVAL_MS, 3_600_000);
  assert.equal(setIntervalSpy.mock.callCount(), 1);
  assert.equal(setIntervalSpy.mock.calls[0].arguments[1], SWEEP_INTERVAL_MS);
  assert.equal(unref.mock.callCount(), 1);

  const rows = () => {
    const c = new DatabaseSync(path);
    try {
      return sessionHashes(c);
    } finally {
      c.close();
    }
  };

  // The startup sweep ran at START: the half-hour session is still valid then.
  assert.deepEqual(rows(), [halfHour, later].sort());
  t.mock.timers.tick(HOUR);
  assert.deepEqual(rows(), [later]);

  // A failed hourly sweep: an expired row, and the write lock held by the test.
  const lock = new DatabaseSync(path);
  const expired = addSession(lock, new Date(START));
  lock.exec('BEGIN IMMEDIATE');
  assert.doesNotThrow(() => t.mock.timers.tick(HOUR));
  const health = await app.inject({ method: 'GET', url: '/api/health' });
  assert.equal(health.statusCode, 200);
  lock.exec('COMMIT');
  assert.deepEqual(rows(), [expired, later].sort());
  t.mock.timers.tick(HOUR);
  assert.deepEqual(rows(), [later]);
  lock.close();

  // Closing the app clears the timer it started.
  const clearIntervalSpy = t.mock.method(globalThis, 'clearInterval');
  await app.close();
  assert.equal(clearIntervalSpy.mock.callCount(), 1);
  assert.equal(clearIntervalSpy.mock.calls[0].arguments[0], handle);
});

// 7
test('runSweep logs a failure and never throws, logs a deletion, and is silent otherwise', () => {
  const broken = {
    prepare() {
      throw new Error('database is locked');
    },
  } as unknown as Db;
  const failed = recordingLog();
  assert.doesNotThrow(() => runSweep(broken, failed.log));
  assert.equal(failed.calls.length, 1);
  assert.equal(failed.calls[0].level, 'error');
  assert.equal(failed.calls[0].args[1], 'sessions: sweep failed');
  assert.ok((failed.calls[0].args[0] as { err: unknown }).err instanceof Error);

  const db = openDb(':memory:');
  addSession(db, new Date(Date.now() - 1000));
  const deleted = recordingLog();
  runSweep(db, deleted.log);
  assert.deepEqual(deleted.calls, [{ level: 'info', args: ['sessions: deleted 1 expired'] }]);
  assert.deepEqual(sessionHashes(db), []);

  const nothing = recordingLog();
  runSweep(db, nothing.log);
  assert.deepEqual(nothing.calls, []);
  db.close();
});

// 8
test('opening a version-1 database applies migration 2 and leaves no busy timeout', (t) => {
  const path = tempDbPath(t);
  makeVersion1(path);

  const indexes = (db: Db) =>
    (db.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as {
      name: string;
    }[]).map((r) => r.name);

  let db = openDb(path);
  assert.deepEqual(pragma(db, 'user_version'), { user_version: 2 });
  assert.ok(indexes(db).includes('sessions_expires_at'));
  assert.deepEqual(pragma(db, 'busy_timeout'), { timeout: 0 });
  db.close();

  // Now at version 2, so no migration runs; the timeout is still reset.
  db = openDb(path);
  assert.deepEqual(pragma(db, 'user_version'), { user_version: 2 });
  assert.deepEqual(pragma(db, 'busy_timeout'), { timeout: 0 });
  db.close();
});

// 9
test('two processes migrating the same database at once both succeed', async (t) => {
  const path = tempDbPath(t);
  makeVersion1(path);

  const lock = new DatabaseSync(path);
  lock.exec('BEGIN IMMEDIATE');
  let committed = false;
  t.after(() => {
    if (!committed) lock.exec('ROLLBACK');
    lock.close();
  });

  const dbModule = new URL('../src/db.ts', import.meta.url).href;
  const child = `
    import { writeSync } from 'node:fs';
    const { openDb } = await import(${JSON.stringify(dbModule)});
    writeSync(1, 'start\\n');
    // Wait for the parent's go, so a slow start can't use up the 5 s lock wait.
    await new Promise((resolve) => process.stdin.once('data', resolve));
    process.stdin.destroy();
    openDb(${JSON.stringify(path)}).close();
  `;
  const children = [0, 1].map(() => {
    const proc = spawn(process.execPath, ['--input-type=module', '-e', child], {
      stdio: ['pipe', 'pipe', 'pipe'],
    });
    let stdout = '';
    let stderr = '';
    const started = new Promise<void>((resolve) => {
      proc.stdout.on('data', (d) => {
        stdout += d;
        if (stdout.includes('start')) resolve();
      });
    });
    proc.stderr.on('data', (d) => (stderr += d));
    const exited = new Promise<number | null>((resolve) => proc.on('close', resolve));
    return { proc, started, exited, stderr: () => stderr };
  });
  t.after(() => children.forEach((c) => c.proc.kill()));

  let timer: NodeJS.Timeout | undefined;
  const timeout = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new Error('children did not both write start within 10 s')), 10_000);
  });
  try {
    await Promise.race([Promise.all(children.map((c) => c.started)), timeout]);
  } finally {
    clearTimeout(timer);
  }

  // Both children have started: let them open the database, which waits on the lock.
  children.forEach((c) => c.proc.stdin.end('go\n'));
  await new Promise((resolve) => setTimeout(resolve, 200));
  lock.exec('COMMIT');
  committed = true;

  const codes = await Promise.all(children.map((c) => c.exited));
  assert.deepEqual(codes, [0, 0], children.map((c) => c.stderr()).join('\n'));

  const db = new DatabaseSync(path);
  assert.deepEqual(pragma(db, 'user_version'), { user_version: 2 });
  assert.ok(
    db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'index' AND name = 'sessions_expires_at'").get(),
  );
  db.close();
});
