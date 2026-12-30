import { test, mountWorker } from 'orca/testing'
import { mkdtemp, writeFile, readFile, readdir, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import * as worker from './main.mjs'

test('只转发状态字段，启动时不重放已结束事件', async () => {
  const data = {
    paneKey: 'test-only', workspaceId: null, title: 'never share',
    state: 'done' as const, receivedAt: 1000,
    mainAgent: { state: 'done' as const, outcome: 'success' as const, stateStartedAt: 500 }
  }
  const record = worker.record(data)
  if (JSON.stringify(record).includes('never share') || record.outcome !== 'success' || record.at !== 1) {
    throw Error('unexpected payload')
  }
  const w = await mountWorker(worker)
  await w.emit('agent.status.changed', data)
  if (w.refusals.length) throw Error('registration refused')
  await w.deactivate()
})

test('隔离的收件箱只收到一次等待和一次完成', async () => {
  const folder = await mkdtemp(join(tmpdir(), 'petbell-orca-'))
  const w = await mountWorker({ default: orca => worker.register(orca, folder) })
  const now = Date.now()
  try {
    const base = { paneKey: 'fixture', workspaceId: null, title: 'private fixture' }
    await w.emit('agent.status.changed', { ...base, state: 'working', receivedAt: now })
    await writeFile(join(folder, '.listening'), '')
    await w.emit('agent.status.changed', { ...base, state: 'waiting', receivedAt: now + 1 })
    await w.emit('agent.status.changed', { ...base, state: 'waiting', receivedAt: now + 2 })
    await w.emit('agent.status.changed', {
      ...base, state: 'done', receivedAt: now + 3,
      mainAgent: { state: 'working', stateStartedAt: now + 2 }
    })
    await w.emit('agent.status.changed', {
      ...base, state: 'done', receivedAt: now + 4,
      mainAgent: { state: 'done', outcome: 'success', stateStartedAt: now + 3 }
    })
    await w.emit('agent.status.changed', { ...base, state: 'working', receivedAt: now + 3 })
    const files = (await readdir(folder)).filter(f => f.endsWith('.json'))
    const events = await Promise.all(files.map(async f => JSON.parse(await readFile(join(folder, f), 'utf8'))))
    events.sort((a, b) => a.at - b.at)
    if (events.length !== 2 || events[0].state !== 'waiting' || events[1].outcome !== 'success'
        || JSON.stringify(events).includes('private fixture')) {
      throw Error('unexpected delivery ' + JSON.stringify(events))
    }
  } finally {
    await w.deactivate()
    await rm(folder, { recursive: true, force: true })
  }
})
