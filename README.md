# MacLoad

A native macOS menu bar monitor that tells you when your Mac is close to choking, so you know when to stop opening more AI coding agents. It also ships as an [Orca](https://github.com/stablyai/orca) plugin.

## Why

Running several Claude Code or Codex agents in parallel, each with its own worktree, dev server, and `node` processes, plus a browser, eventually exhausts memory. macOS starts compressing and swapping. By the time you notice, Orca and Firefox have frozen and you are left force-quitting apps.

MacLoad exists to give an early warning instead. It does not kill anything and never blocks an agent from launching. It reads the same signals the kernel uses to decide the system is under pressure, and it shows:

- **The current level:** green, yellow, or red.
- **Why:** memory pressure, swap activity, sustained CPU, or thermal state.
- **What is consuming the machine:** grouped by worktree, agent, and app.

You decide what to close.

## How it works

A small Swift agent samples the system every 3 seconds. It also wakes immediately on kernel memory-pressure events. It reads native Darwin APIs and needs no external tools or `ps` parsing.

| Signal | Source |
| --- | --- |
| Memory pressure level | `kern.memorystatus_vm_pressure_level` |
| Memory macOS can still reclaim | `kern.memorystatus_level` |
| Used memory (same formula as Activity Monitor) | `host_statistics64` (`HOST_VM_INFO64`): internal − purgeable + wired + compressed |
| Swap usage and swap-out rate | `vm.swapusage`, `vm_statistics64.swapouts` |
| System CPU (30 s average) | `host_statistics` (`HOST_CPU_LOAD_INFO`) |
| Per-process memory, CPU, disk writes | `proc_pid_rusage` (`ri_phys_footprint`), `proc_pidinfo` |
| Thermal state | `ProcessInfo.thermalState` |

### Process grouping

Processes are grouped so the output names the real culprits, not hundreds of PIDs:

- **Agents:** `claude`, `codex`, and similar, together with their entire process tree. Nested agents count toward the topmost one.
- **Worktrees:** processes running under `~/orca/workspaces/<repo>/<workspace>` or `~/projects/<repo>`.
- **Apps:** for example, all Firefox content processes collapse into "Firefox".
- **System processes:** processes owned by other users.

An agent counts as working when its process tree used at least 2% CPU over the last minute. Otherwise it counts as idle, and its memory is reported as reclaimable if you close it.

### Levels

| Level | Default trigger |
| --- | --- |
| Yellow | Kernel pressure warning, reclaimable memory ≤ 25%, swap-out ≥ 2 MB/s, swap ≥ 4 GB, CPU ≥ 90%, or serious thermal state |
| Red | Critical kernel pressure, reclaimable memory ≤ 10%, swap-out ≥ 20 MB/s, CPU ≥ 98%, or critical thermal state |

MacLoad goes up a level immediately. It waits 30 seconds before going back down, so the level does not flap. Notifications are rate-limited per level.

## Components

- **Menu bar app** (`MacLoad.app`): runs as a LaunchAgent.
  - Shows a colored dot, used/total GB, and the number of open agents.
  - The menu breaks down the reasons, the top CPU and disk consumers, and the heaviest groups.
- **CLI** (`macload`), for scripts and agent skills:

  | Command | Output |
  | --- | --- |
  | `macload check` | One line of advice. Exit code `0` green, `1` yellow, `2` red, `3` no recent data |
  | `macload status` | Detailed report |
  | `macload json` | Raw snapshot |
  | `macload force yellow\|red [minutes]`, `macload force off` | Simulate a level for testing |

- **Orca plugin** (`orca-plugin/`):
  - Adds a status bar item with used memory and agent count, colored by level.
  - Adds a summary command.
  - Hooks into `agent.launch.before`. If the Mac is not green, it shows a notification when an agent launches. It always lets the launch continue.

## Install

Requirements:

- macOS 14 or later.
- Xcode Command Line Tools (`swiftc`).
- Homebrew on Apple Silicon (the CLI is linked into `/opt/homebrew/bin`).

```sh
./install.sh
```

The script does four things:

1. Runs the test suite.
2. Builds and ad-hoc signs the app.
3. Copies it to `~/Applications`.
4. Registers the LaunchAgent `local.macload`, so the app starts at login and restarts if it crashes.

To install the Orca plugin (Orca asks you to approve its access):

```sh
orca plugin install ./orca-plugin
```

Uninstall with `./uninstall.sh`. Add `--all` to also delete the recorded history.

## Data and tuning

Everything lives in `~/Library/Application Support/macload/`:

| File | Content |
| --- | --- |
| `state.json` | Latest snapshot, written atomically and read by the CLI and the plugin |
| `history.jsonl` | One row every 15 s, rotated at 5 MB |
| `events.jsonl` | Full snapshot on every level change |
| `thresholds.json` | Optional overrides |

The default thresholds are a starting point. After a real slowdown, compare `history.jsonl` around that time and adjust. Any field you omit keeps its default:

```json
{
  "freeYellowPct": 25,
  "freeRedPct": 10,
  "swapoutYellowMBs": 2,
  "swapoutRedMBs": 20,
  "swapYellowGB": 4,
  "cpuYellowPct": 90,
  "cpuRedPct": 98,
  "suggestedAgents": 6,
  "secondsToCalmDown": 30,
  "minutesBetweenAlerts": 10
}
```

The steady-state cost is about 1.5% of one core and about 75 MB of memory.

## Development

```sh
./build.sh                                # Swift tests + app bundle in build/
npm install                               # TypeScript and Node typings for the plugin
orca plugin types orca-plugin             # Orca typings into orca-plugin/.orca
npx tsc -p orca-plugin --noEmit
orca plugin test orca-plugin
```

User-facing text in the menu, the CLI, and the plugin is in Spanish.
