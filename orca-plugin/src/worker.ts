import { readFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import type { OrcaWorkerApi } from 'orca/worker'

type Level = 'green' | 'yellow' | 'red'

export type Snapshot = {
  epoch: number
  level: Level
  forced: boolean
  reasons: string[]
  metrics: { freePct: number; usedGB: number; totalGB: number; pressure: number }
  agents: { total: number; working: number; idle: number; idleMemoryMB: number; averageMB: number }
  groups: { name: string; kind: string; memoryMB: number }[]
  thresholds: { suggestedAgents: number }
}

const snapshotPath = join(homedir(), 'Library/Application Support/macload/state.json')
const maxAgeSeconds = 30
const usage = (s: Snapshot): string => `${s.metrics.usedGB.toFixed(1)} de ${s.metrics.totalGB} GB en uso`
const pressureLabel = (level: number): string => (level >= 4 ? 'crítica' : level >= 2 ? 'en advertencia' : 'normal')
const levelLabel: Record<Level, string> = { green: 'verde', yellow: 'amarillo', red: 'rojo' }

export function formatMemory(mb: number): string {
  return mb >= 1024 ? `${(mb / 1024).toFixed(1)} GB` : `${mb} MB`
}

export function readSnapshot(path = snapshotPath, now = Date.now()): Snapshot | null {
  try {
    const snapshot = JSON.parse(readFileSync(path, 'utf8')) as Snapshot
    return now / 1000 - snapshot.epoch > maxAgeSeconds ? null : snapshot
  } catch {
    return null
  }
}

export function summary(s: Snapshot | null): string {
  if (!s) return 'Carga de la Mac: sin datos recientes. ¿Está corriendo MacLoad?'
  const a = s.agents
  const idle = a.idle ? `, ${a.idle} inactivos con ${formatMemory(a.idleMemoryMB)}` : ''
  const agents = `${a.total} agentes abiertos (${a.working} trabajando${idle})`
  if (s.level === 'green') {
    const cap = a.total >= s.thresholds.suggestedAgents ? ` Ya llegaste a tu tope sugerido de ${s.thresholds.suggestedAgents} agentes.` : ''
    return `Mac en verde: ${usage(s)}, presión de memoria ${pressureLabel(s.metrics.pressure)}, ${agents}.${cap}`
  }
  const top = s.groups
    .filter((g) => g.kind !== 'other' && g.kind !== 'system')
    .slice(0, 3)
    .map((g) => `${g.name} ${formatMemory(g.memoryMB)}`)
    .join(', ')
  const forced = s.forced ? ' (Nivel forzado para prueba.)' : ''
  return `Mac en ${levelLabel[s.level]}: ${s.reasons.join('; ')}. ${agents}. Lo que más ocupa: ${top}. Un agente nuevo suma unos ${formatMemory(a.averageMB || 350)}.${forced}`
}

export function statusBarItem(s: Snapshot | null): { text: string; tone: 'neutral' | 'success' | 'warning' | 'danger'; tooltip: string } {
  if (!s) return { text: 'MacLoad: sin datos', tone: 'neutral', tooltip: summary(s) }
  const tone = s.level === 'red' ? 'danger' : s.level === 'yellow' ? 'warning' : 'success'
  return { text: `${s.metrics.usedGB.toFixed(1)}/${s.metrics.totalGB} GB · ${s.agents.total} agentes`, tone, tooltip: summary(s) }
}

let refreshTimer: ReturnType<typeof setInterval> | undefined

export default function activate(orca: OrcaWorkerApi): void {
  let lastLaunchAlert = 0

  const refresh = (): void => {
    void orca.host.call('statusBar.update', { id: 'load', ...statusBarItem(readSnapshot()) }).catch(() => undefined)
  }
  refresh()
  refreshTimer = setInterval(refresh, 5000)

  orca.commands.register('macload.summary', () => summary(readSnapshot()))

  orca.hooks.on('agent.launch.before', () => {
    const s = readSnapshot()
    if (s && s.level !== 'green' && Date.now() - lastLaunchAlert > 60_000) {
      lastLaunchAlert = Date.now()
      void orca.host
        .call('notifications.show', { title: `Abriendo un agente con la Mac en ${levelLabel[s.level]}`, body: summary(s) })
        .catch(() => undefined)
    }
    return undefined
  })
}

export function deactivate(): void {
  if (refreshTimer) clearInterval(refreshTimer)
}
