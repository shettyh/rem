import m0001 from '../migrations/0001_auth.sql?raw'
import m0002 from '../migrations/0002_entitlements.sql?raw'
import m0003 from '../migrations/0003_early_access.sql?raw'
import m0004 from '../migrations/0004_trial_invites_billing.sql?raw'
import m0005 from '../migrations/0005_apple_refresh_token.sql?raw'
import m0006 from '../migrations/0006_rate_limits_and_cleanup.sql?raw'
import m0007 from '../migrations/0007_drop_invites.sql?raw'
import m0008 from '../migrations/0008_security_hardening.sql?raw'
import m0009 from '../migrations/0009_refresh_token_commit_on_use.sql?raw'
import m0010 from '../migrations/0010_google_play_billing.sql?raw'

export const ALL_MIGRATIONS = [
  m0001,
  m0002,
  m0003,
  m0004,
  m0005,
  m0006,
  m0007,
  m0008,
  m0009,
  m0010,
] as const

/**
 * Apply all SQL migrations (`0001`..`0010`) sequentially to a D1 database in tests.
 */
export async function applyAllMigrations(db: D1Database): Promise<void> {
  for (const raw of ALL_MIGRATIONS) {
    const stripped = raw
      .split('\n')
      .filter((line) => !line.trimStart().startsWith('--'))
      .join('\n')
    const statements = stripped
      .split(';')
      .map((s) => s.trim())
      .filter((s) => s.length > 0)
    for (const sql of statements) {
      await db.prepare(sql).run()
    }
  }
}
