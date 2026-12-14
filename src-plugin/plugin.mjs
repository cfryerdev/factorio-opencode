// opencode-factorio — opencode plugin.
//
// Install:  opencode plugin add opencode-factorio
// Then keep opencode open while you play; the Factorio mod connects to it.
//
// opencode loads a copy of each plugin for every project folder it opens, and
// you may have opencode open in several terminals. Only one copy can own the
// UDP port the game talks to: the first one wins, the others wait quietly and
// take over if it goes away.
//
// Plugin format: opencode 2.x requires a default export of { id, setup };
// setup(ctx) runs per opened project folder and returns hooks. When opencode
// hands the plugin an SDK client again (older 1.x releases did), it is reused
// automatically; otherwise the bridge talks to a helper `opencode serve`
// process that core.mjs starts.

import fs from "node:fs"
import path from "node:path"
import { start, stop, defaultHome } from "./core.mjs"

const G = (globalThis.__opencodeFactorio ??= { instances: 0, running: false, starting: false, retry: null, transport: null })

// The TUI owns the terminal: never print. Log to a file next to state.json.
function fileLog() {
  const file = path.join(defaultHome(), "plugin.log")
  return (line) => {
    try {
      fs.mkdirSync(path.dirname(file), { recursive: true })
      if (fs.existsSync(file) && fs.statSync(file).size > 1_000_000) fs.renameSync(file, file + ".old")
      fs.appendFileSync(file, line + "\n")
    } catch {}
  }
}

function transportFrom(input) {
  // An SDK client carries the server address, the auth header and opencode's
  // in-process fetch. Reuse it when present; without one there is no usable
  // transport and core.mjs will start/attach to a server itself.
  const inner = input?.client?._client
  if (!inner) return null
  const cfg = inner.getConfig?.() || {}
  const raw = cfg.headers instanceof Headers ? Object.fromEntries(cfg.headers.entries()) : { ...(cfg.headers || {}) }
  const headers = {}
  for (const [k, v] of Object.entries(raw)) {
    const key = k.toLowerCase()
    if (key === "x-opencode-directory" || key === "content-type") continue
    if (typeof v === "string") headers[key] = v
  }
  return {
    baseUrl: String(cfg.baseUrl || input?.serverUrl || "").replace(/\/+$/, ""),
    fetch: typeof cfg.fetch === "function" ? cfg.fetch : undefined,
    headers,
  }
}

async function tryStart() {
  if (G.running || G.starting || G.instances === 0) return
  G.starting = true
  try {
    await start({ transport: G.transport, log: fileLog() })
    G.running = true
  } catch (e) {
    if (e.code === "EADDRINUSE") {
      // another opencode instance (often the background service daemon) owns
      // the bridge UDP port; wait for it to go away. Say it once so this is
      // diagnosable from plugin.log.
      if (!G.portNote) {
        G.portNote = true
        fileLog()(`[opencode-factorio] bridge UDP port is held by another opencode instance — waiting for it to go away. If that instance is stuck, run:  opencode service restart`)
      }
      G.retry = setTimeout(() => {
        G.retry = null
        tryStart()
      }, 15000)
      G.retry.unref?.()
    } else {
      fileLog()(`[opencode-factorio] failed to start: ${e?.stack || e}`)
    }
  } finally {
    G.starting = false
  }
}

const setup = async (ctx) => {
  // core.mjs starts a helper `opencode serve` (with this env var set) when the
  // bridge has no in-process client. That helper loads plugins too — don't run
  // a second bridge inside it.
  if (process.env.OPENCODE_FACTORIO_NO_PLUGIN === "1") return {}

  G.instances++
  if (!G.transport) G.transport = transportFrom(ctx)
  fileLog()(`[opencode-factorio] setup: ${G.transport ? "using opencode's in-process client" : "starting a helper opencode server"}`)
  tryStart()
  return {}
}

export default { id: "opencode-factorio", setup }
