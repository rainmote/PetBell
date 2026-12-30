import { homedir } from 'node:os'
import { join } from 'node:path'
import { randomUUID } from 'node:crypto'
import { stat, writeFile, rename, unlink } from 'node:fs/promises'

const inbox = join(homedir(), 'Library/Application Support/PetBell/Inbox')

export function record(e) {
  const event = { source: 'orca', key: e.paneKey, state: e.state, at: e.receivedAt / 1000 }
  if (e.mainAgent?.state === 'done' && e.mainAgent.outcome) {
    event.outcome = e.mainAgent.outcome
  }
  return event
}

// Test fixtures can supply a temporary inbox. Production only uses the local PetBell directory.
export function register(orca, folder) {
  const recent = new Map()
  orca.events.on('agent.status.changed', async e => {
    if (e.isSubagent || (e.state === 'done' && e.mainAgent?.state && e.mainAgent.state !== 'done')) return
    const event = record(e)
    const last = recent.get(event.key)
    if (last && (last.at > event.at ||
      (last.state === event.state && last.outcome === event.outcome))) return

    recent.set(event.key, event)
    if (recent.size > 2048) recent.delete(recent.keys().next().value)
    if (!last && event.state === 'done') return

    const path = join(folder, 'signal-' + randomUUID())
    try {
      const marker = await stat(join(folder, '.listening'))
      if (Math.abs(Date.now() - marker.mtimeMs) > 65000) return
      await writeFile(path + '.tmp', JSON.stringify(event), { mode: 0o600, flag: 'wx' })
      await rename(path + '.tmp', path + '.json')
    } catch {
      await unlink(path + '.tmp').catch(() => {})
    }
  })
}

export default function activate(orca) {
  register(orca, inbox)
}
