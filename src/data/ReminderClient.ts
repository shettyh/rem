import { invoke, isTauri } from '@tauri-apps/api/core'

export interface ReminderDispatchResult {
  sent: boolean
  dueCount: number
}

export interface ReminderClient {
  readonly supported: boolean
  /**
   * Dispatch a native desktop notification when cards are due.
   * Native backends also re-verify due counts directly against SQLite.
   */
  notifyIfDue(now: number, dueCount: number): Promise<ReminderDispatchResult>
}

export class TauriReminderClient implements ReminderClient {
  readonly supported = true

  notifyIfDue(now: number): Promise<ReminderDispatchResult> {
    return invoke<ReminderDispatchResult>('reminder_notify_due', { now })
  }
}

export class NoopReminderClient implements ReminderClient {
  readonly supported = false

  async notifyIfDue(): Promise<ReminderDispatchResult> {
    return { sent: false, dueCount: 0 }
  }
}

export const defaultReminderClient: ReminderClient = isTauri()
  ? new TauriReminderClient()
  : new NoopReminderClient()
