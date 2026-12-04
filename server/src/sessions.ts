import type { Db } from './db.ts';

/** How often each server process sweeps expired sessions: one hour. Not a setting. */
export const SWEEP_INTERVAL_MS = 3_600_000;

/** The two log calls a sweep makes. Fastify's `app.log` fits. */
export type SweepLog = {
  info(msg: string): void;
  error(obj: { err: unknown }, msg: string): void;
};

/**
 * Deletes every session whose `expires_at` is at or before `now`, and returns how many it
 * deleted. A session is valid only while `expires_at > now`, so this never deletes one that
 * could still be used. Idempotent, so instances sweeping at once is harmless.
 */
export function deleteExpiredSessions(db: Db, now: Date): number {
  const result = db.prepare('DELETE FROM sessions WHERE expires_at <= ?').run(now.toISOString());
  return Number(result.changes);
}

/**
 * One sweep at the current time, logged. It never throws: a failed sweep (a busy or closed
 * database) is logged and left for the next one. It runs from a timer, where an uncaught error
 * would end the process.
 */
export function runSweep(db: Db, log: SweepLog): void {
  try {
    const deleted = deleteExpiredSessions(db, new Date());
    if (deleted > 0) log.info(`sessions: deleted ${deleted} expired`);
  } catch (err) {
    log.error({ err }, 'sessions: sweep failed');
  }
}
