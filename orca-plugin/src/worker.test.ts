import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { assert, mountWorker, test } from 'orca/testing'
import * as main from './worker'
import type { Snapshot } from './worker'

const base: Snapshot = {
  epoch: 1000,
  level: 'red',
  forced: false,
  reasons: ['macOS solo puede recuperar el 8% de la memoria'],
  metrics: { freePct: 8, usedGB: 15.2, totalGB: 16, pressure: 4 },
  agents: { total: 7, working: 2, idle: 5, idleMemoryMB: 1300, averageMB: 300 },
  groups: [
    { name: 'Firefox', kind: 'app', memoryMB: 4300 },
    { name: 'otros procesos', kind: 'other', memoryMB: 2000 },
    { name: 'shop-api/checkout-flow', kind: 'worktree', memoryMB: 2800 },
  ],
  thresholds: { suggestedAgents: 6 },
}

const launch = { agent: 'claude', workspaceId: null, workspaceKind: null, command: 'claude', env: {} }

test('red summary names the reasons, idle agents and real culprits', () => {
  const text = main.summary(base)
  assert.ok(text.startsWith('Mac en rojo: macOS solo puede recuperar el 8% de la memoria.'))
  assert.ok(text.includes('5 inactivos con 1.3 GB'))
  assert.ok(text.includes('Firefox 4.2 GB, shop-api/checkout-flow 2.7 GB'))
  assert.ok(!text.includes('otros procesos'))
})

test('status bar shows used memory like Activity Monitor', () => {
  assert.equal(main.statusBarItem(base).text, '15.2/16 GB · 7 agentes')
})

test('status bar tone follows the level', () => {
  assert.equal(main.statusBarItem(base).tone, 'danger')
  assert.equal(main.statusBarItem({ ...base, level: 'yellow' }).tone, 'warning')
  assert.equal(main.statusBarItem({ ...base, level: 'green' }).tone, 'success')
  assert.equal(main.statusBarItem(null).tone, 'neutral')
})

test('stale or missing state reads as no data', () => {
  const dir = mkdtempSync(join(tmpdir(), 'macload-'))
  const path = join(dir, 'state.json')
  writeFileSync(path, JSON.stringify(base))
  assert.ok(main.readSnapshot(path, 1010 * 1000))
  assert.equal(main.readSnapshot(path, 2000 * 1000), null)
  assert.equal(main.readSnapshot(join(dir, 'missing.json')), null)
})

test('agent launches always pass', async () => {
  const worker = await mountWorker(main)
  const decision = await worker.hooks.fire('agent.launch.before', launch)
  assert.equal(decision.kind, 'continue')
  await worker.deactivate()
})
