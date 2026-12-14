// opencode-factorio — core
//
// Connects the "opencode HUD" Factorio mod to an opencode server.
//
//   Factorio (mod)  <── UDP (localhost) ──>  this bridge  <── HTTP + SSE ──>  opencode serve
//
// The bridge owns all state (tracked sessions, folders, drafts, panel layout)
// in ~/.config/opencode-factorio/state.json (on Windows %APPDATA%\opencode-factorio).
// Whatever save you load, the mod pings the bridge and gets the same sessions back.
//
// Used two ways:
//   plugin.mjs — as an opencode plugin (recommended: no extra app to run)
//   cli.mjs    — as a standalone app that starts `opencode serve` itself
//
// No dependencies. Node.js 18+ or Bun.

import dgram from "node:dgram"
import fs from "node:fs"
import fsp from "node:fs/promises"
import net from "node:net"
import os from "node:os"
import path from "node:path"
import crypto from "node:crypto"
import { spawn } from "node:child_process"

const VERSION = "0.5.0"
const PROTO = 1
const CHUNK = 7000
const MAX_ITEMS = 200
const SEND_ITEMS = 60
const MAX_CONSOLE = 300
const SEND_CONSOLE = 80
const GAME_GAP_MS = 6000

// ───────────────────────────────────────────────────────────── config ──

export function defaultHome() {
  if (process.env.OPENCODE_FACTORIO_HOME) return process.env.OPENCODE_FACTORIO_HOME
  if (process.platform === "win32" && process.env.APPDATA) return path.join(process.env.APPDATA, "opencode-factorio")
  return path.join(os.homedir(), ".config", "opencode-factorio")
}

let opts = {} // set by start()
let HOME, CONFIG_FILE, STATE_FILE, SERVER_DIR
let stopped = false
let respawnTimer = null // brings a dead helper `opencode serve` back
let sseAbort = null // aborts the current /api/event stream (dead helper)

const DEFAULT_CONFIG = {
  bridge_udp_port: 34320,
  factorio_udp_port: 34321,
  opencode: {
    url: null,
    password: null,
    command: "opencode",
  },
}
let config = structuredClone(DEFAULT_CONFIG)

function loadJSON(file, fallback) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"))
  } catch (e) {
    if (e.code !== "ENOENT") log(`Could not read ${file}: ${e.message} — using defaults`)
    return fallback
  }
}

function writeJSONAtomic(file, value) {
  fs.mkdirSync(path.dirname(file), { recursive: true })
  const tmp = `${file}.${process.pid}.tmp`
  fs.writeFileSync(tmp, JSON.stringify(value, null, 2))
  fs.renameSync(tmp, file)
}

let logSink = (line) => console.log(line)
function log(...a) {
  const t = new Date().toISOString().slice(11, 19)
  logSink(`[${t}] ` + a.map((x) => (typeof x === "string" ? x : String(x))).join(" "))
}
function vlog(...a) {
  if (opts.verbose) log(...a)
}

// ────────────────────────────────────────────────────────────── state ──
// Persisted. This is the single source of truth for "what you were doing".

const DEFAULT_STATE = {
  version: 1,
  sessions: [], // { id, title, dir, agent, status, detail, unread }
  active: null,
  default_dir: null,
  recent: [],
  ui: { panel_open: false, tab: 1, console_pinned: false },
  drafts: {},
}

let state = structuredClone(DEFAULT_STATE)

function loadState() {
  state = { ...structuredClone(DEFAULT_STATE), ...loadJSON(STATE_FILE, {}) }
  state.ui = { ...DEFAULT_STATE.ui, ...(state.ui || {}) }
  state.drafts = state.drafts || {}
  state.recent = state.recent || []
  state.sessions = state.sessions || []
}

let saveTimer = null
function saveState() {
  clearTimeout(saveTimer)
  saveTimer = setTimeout(() => {
    try {
      writeJSONAtomic(STATE_FILE, state)
    } catch (e) {
      log("Saving state failed:", e.message)
    }
  }, 400)
}

// ───────────────────────────────────────────────────────────── paths ──

function expandHome(p) {
  if (!p) return os.homedir()
  p = String(p).trim()
  if (p === "~") return os.homedir()
  if (p.startsWith("~/") || p.startsWith("~\\")) return path.join(os.homedir(), p.slice(2))
  return p
}
function tildify(p) {
  const h = os.homedir()
  if (p === h) return "~"
  if (p.startsWith(h + path.sep)) return "~/" + p.slice(h.length + 1).split(path.sep).join("/")
  return p
}
function gitBranch(dir) {
  try {
    const head = fs.readFileSync(path.join(dir, ".git", "HEAD"), "utf8").trim()
    if (head.startsWith("ref:")) return head.replace(/^ref:\s*refs\/heads\//, "")
    return head.slice(0, 8)
  } catch {
    return null
  }
}

// ─────────────────────────────────────────────────────────── opencode ──

const oc = {
  base: null,
  auth: null,
  ok: false,
  msg: "starting",
  state: "starting", // "starting" | "ok" | "missing" | "error" — shown by the mod's setup window
  child: null,
  // "release": opencode 1.x as shipped on npm (session.next.* / permission.v2.* / question.v2.* events)
  // "dev":     the newer v2 API (session.* / permission.* / form.* events)
  flavor: null,
}

async function freePort() {
  return new Promise((resolve, reject) => {
    const srv = net.createServer()
    srv.unref()
    srv.on("error", reject)
    srv.listen(0, "127.0.0.1", () => {
      const { port } = srv.address()
      srv.close(() => resolve(port))
    })
  })
}

async function startOpencode() {
  if (opts.transport) {
    // Running as an opencode plugin: use the plugin's own client settings
    // (base URL, auth header and in-process fetch).
    oc.base = String(opts.transport.baseUrl).replace(/\/+$/, "")
    oc.fetch = opts.transport.fetch || null
    oc.headers = opts.transport.headers || {}
    oc.auth = null
    log(`Running inside opencode (${oc.base})`)
    return
  }
  if (config.opencode.url) {
    oc.base = config.opencode.url.replace(/\/+$/, "")
    const pw = config.opencode.password || process.env.OPENCODE_PASSWORD || process.env.OPENCODE_SERVER_PASSWORD
    oc.auth = pw ? "Basic " + Buffer.from(`opencode:${pw}`).toString("base64") : null
    log(`Using opencode at ${oc.base}`)
    return
  }
  const port = await freePort()
  const password = crypto.randomBytes(24).toString("base64url")
  oc.base = `http://127.0.0.1:${port}`
  oc.auth = "Basic " + Buffer.from(`opencode:${password}`).toString("base64")
  const cmd = config.opencode.command || "opencode"
  log(`Starting: ${cmd} serve --hostname 127.0.0.1 --port ${port}`)
  const child = spawn(cmd, ["serve", "--hostname", "127.0.0.1", "--port", String(port)], {
    env: { ...process.env, OPENCODE_PASSWORD: password, OPENCODE_SERVER_PASSWORD: password, OPENCODE_FACTORIO_NO_PLUGIN: "1" },
    stdio: ["ignore", "pipe", "pipe"],
    shell: process.platform === "win32",
    // A small empty folder: opencode sets up a project for its working folder,
    // and doing that for your whole home folder can take a very long time.
    cwd: SERVER_DIR,
  })
  oc.child = child
  let errText = ""
  child.stdout.on("data", (b) => vlog("[opencode]", b.toString().trimEnd()))
  child.stderr.on("data", (b) => {
    errText = (errText + b.toString()).slice(-4000)
    vlog("[opencode]", b.toString().trimEnd())
  })
  const missing = () => {
    oc.ok = false
    oc.state = "missing"
    oc.msg = `"${cmd}" was not found on this PC`
    log(`opencode is not installed (or not on PATH). Install it with:  npm install -g opencode-ai   then restart this app.`)
    heartbeatSoon()
  }
  child.on("error", (e) => {
    if (e.code === "ENOENT") return missing()
    oc.ok = false
    oc.state = "error"
    oc.msg = e.message
    log("opencode failed to start:", oc.msg)
    heartbeatSoon()
  })
  child.on("exit", (code) => {
    if (oc.state === "missing") return
    // with shell:true (Windows) a missing command shows up as exit 1 / 9009 / 127
    if (code === 127 || code === 9009 || /not recognized|not found|No such file/i.test(errText)) return missing()
    oc.ok = false
    oc.state = "error"
    oc.msg = `opencode exited (${code})${errText ? ": " + errText.trim().split("\n").pop().slice(0, 160) : ""}`
    log(oc.msg)
    // The helper we spawned died (crash, OOM, killed): bring up a new one
    // instead of waiting forever on a port nothing listens on. The stale
    // /api/event stream is aborted so the event loop reconnects to it.
    if (!stopped && !respawnTimer) {
      respawnTimer = setTimeout(() => {
        respawnTimer = null
        if (stopped) return
        log("helper opencode server is gone — starting a new one")
        sseAbort?.abort()
        startOpencode().catch((e) => log(`helper restart failed: ${e.message}`))
      }, 2000)
      respawnTimer.unref?.()
    }
    heartbeatSoon()
  })
}

function stopOpencode() {
  if (oc.child && !oc.child.killed) oc.child.kill()
}

function doFetch(url, init) {
  if (oc.fetch) return oc.fetch(new Request(url, init))
  return fetch(url, init)
}

async function api(method, p, { query, body } = {}) {
  const url = new URL(oc.base + p)
  for (const [k, v] of Object.entries(query || {})) if (v !== undefined && v !== null) url.searchParams.set(k, String(v))
  const headers = { ...(oc.headers || {}), accept: "application/json" }
  if (oc.auth) headers.authorization = oc.auth
  if (body !== undefined) headers["content-type"] = "application/json"
  const res = await doFetch(url, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(30000),
  })
  if (res.status === 204) return null
  const text = await res.text()
  let json = null
  try {
    json = text ? JSON.parse(text) : null
  } catch {}
  if (!res.ok) {
    const m = json?.message || json?.data?.message || json?.error?.message || json?._tag || text || res.statusText
    const err = new Error(`${res.status} ${typeof m === "string" ? m : JSON.stringify(m)}`.slice(0, 300))
    err.status = res.status
    throw err
  }
  return json
}

// opencode 1.x answers /api/health with JSON; the newer API serves the web UI there.
async function probe() {
  const h = await api("GET", "/api/health").catch((e) => {
    if (e.status === 401) throw e
    if (e.cause || e.name === "TimeoutError") throw e
    return null
  })
  if (h && h.healthy === true) return "release"
  await api("GET", "/api/info")
  return "dev"
}

async function waitForOpencode() {
  for (let i = 0; ; i++) {
    if (stopped) return
    try {
      oc.flavor = await probe()
      if (!oc.ok) log(`opencode is up (${oc.flavor} API)`)
      oc.ok = true
      oc.state = "ok"
      oc.msg = "ok"
      heartbeatSoon()
      pushSoon()
      return
    } catch (e) {
      oc.ok = false
      if (oc.state === "missing") return new Promise(() => {}) // nothing to wait for; the setup window explains
      oc.state = e.status === 401 ? "error" : oc.state === "ok" ? "starting" : oc.state
      oc.msg = e.status === 401 ? "opencode rejected the password" : `waiting for opencode (${e.cause?.code || e.message})`
      if (i % 10 === 0) log(oc.msg)
      await sleep(Math.min(5000, 500 + i * 250))
    }
  }
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

function ago(t) {
  if (!t) return ""
  const s = Math.max(0, (Date.now() - t) / 1000)
  if (s < 90) return "just now"
  if (s < 3600) return `${Math.round(s / 60)} min ago`
  if (s < 86400) return `${Math.round(s / 3600)} h ago`
  return `${Math.round(s / 86400)} d ago`
}

// ───────────────────────────────────────────────── runtime session model ──

const rt = new Map() // sid -> runtime
let models = [] // [{ key: "provider/model", label }]
let modelsJSON = ""

function modelKey(m) {
  if (!m) return null
  const id = m.id || m.modelID
  return m.providerID && id ? `${m.providerID}/${id}` : null
}
function modelRef(key) {
  if (!key || typeof key !== "string" || !key.includes("/")) return null
  const i = key.indexOf("/")
  return { providerID: key.slice(0, i), id: key.slice(i + 1) }
}

async function loadModels() {
  try {
    let list = (await api("GET", "/api/model"))?.data || []
    // /api/model is opencode's whole catalog (hundreds of models); /api/provider
    // only lists providers you've connected. Show those models, if there are any.
    try {
      const providers = ((await api("GET", "/api/provider"))?.data || []).filter((p) => !p.disabled && p.activation !== "disabled")
      const ids = new Set(providers.map((p) => p.id))
      const mine = list.filter((m) => ids.has(m.providerID))
      if (mine.length) list = mine
    } catch {}
    models = list
      .map((m) => ({ key: modelKey(m), label: `${m.name || m.id} (${m.providerID})`, p: m.providerID, n: m.name || m.id }))
      .filter((m) => m.key)
      .sort((a, b) => a.p.localeCompare(b.p) || a.n.localeCompare(b.n))
      .slice(0, 400)
      .map(({ key, label }) => ({ key, label }))
    const j = JSON.stringify(models)
    if (j !== modelsJSON) {
      modelsJSON = j
      log(`${models.length} model(s) available`)
      sendModels()
    }
  } catch (e) {
    log(`Listing models failed: ${e.message}`)
  }
}

function sendModels() {
  if (game.connected()) sendGame({ t: "models", list: models })
}
const childOf = new Map() // child sid -> tracked parent sid
const pendingById = new Map() // id -> pending item (with rsid = session that must receive the reply)

function tracked(sid) {
  return state.sessions.find((s) => s.id === sid)
}
function displaySid(sid) {
  if (tracked(sid)) return sid
  return childOf.get(sid) || null
}
function R(sid) {
  let r = rt.get(sid)
  if (!r) {
    r = { items: [], console: [], textItems: new Map(), tools: new Map(), missing: false, working: false }
    rt.set(sid, r)
  }
  return r
}

function setStatus(sid, status, detail) {
  const s = tracked(sid)
  if (!s) return
  if (status) s.status = status
  if (detail !== undefined) s.detail = detail
  saveState()
  pushSoon()
}

function isViewing(sid) {
  return state.ui.panel_open && state.active === sid && game.connected()
}

function bumpUnread(sid) {
  const s = tracked(sid)
  if (!s || isViewing(sid)) return
  s.unread = (s.unread || 0) + 1
}

function addItem(sid, item) {
  const r = R(sid)
  const last = r.items[r.items.length - 1]
  // one failure can be reported twice (failed step + session error)
  if (item.k === "err" && last && last.k === "err" && last.text === item.text) return last
  r.items.push(item)
  if (r.items.length > MAX_ITEMS) r.items.splice(0, r.items.length - MAX_ITEMS)
  pushSoon(sid)
  return item
}

function addConsole(sid, tag, text) {
  const r = R(sid)
  const lines = String(text ?? "").replace(/\r/g, "").split("\n")
  for (const line of lines) {
    if (line === "" && lines.length > 1) continue
    r.console.push({ tag, text: line.slice(0, 300) })
  }
  if (r.console.length > MAX_CONSOLE) r.console.splice(0, r.console.length - MAX_CONSOLE)
  pushSoon(sid)
}

function summarize(name, input) {
  if (!input || typeof input !== "object") return ""
  const pick = input.command ?? input.cmd ?? input.filePath ?? input.file_path ?? input.path ?? input.pattern ?? input.url ?? input.query ?? input.description ?? input.prompt
  if (typeof pick === "string") return pick.split("\n")[0].slice(0, 200)
  try {
    return JSON.stringify(input).slice(0, 160)
  } catch {
    return ""
  }
}

function contentText(content) {
  if (!Array.isArray(content)) return ""
  return content
    .filter((c) => c && c.type === "text")
    .map((c) => c.text)
    .join("\n")
}

function lastLines(text, n) {
  const lines = String(text || "").replace(/\r/g, "").split("\n")
  return lines.slice(Math.max(0, lines.length - n)).join("\n")
}

function trackPending(item) {
  pendingById.set(item.id, item)
  const s = tracked(item.sid)
  if (s) {
    setStatus(item.sid, "input", item.kind === "perm" ? `Waiting for approval: ${item.action || "tool"}` : `Question: ${item.title || ""}`)
    s.unread = s.unread || 0
  }
  pushSoon(item.sid)
}

function dropPending(id) {
  const item = pendingById.get(id)
  if (!item) return
  pendingById.delete(id)
  const still = [...pendingById.values()].some((p) => p.sid === item.sid)
  if (!still) {
    const r = R(item.sid)
    setStatus(item.sid, r.working ? "working" : "idle", r.working ? "Working…" : "")
  }
  pushSoon(item.sid)
}

function permItem(p, rsid) {
  const sid = displaySid(rsid) || rsid
  return {
    kind: "perm",
    id: p.id,
    sid,
    rsid,
    action: p.action,
    resources: (p.resources || []).slice(0, 8).map((r) => String(r).slice(0, 400)),
    message: p.message || "",
  }
}

function formItem(f, rsid) {
  const sid = displaySid(rsid) || rsid
  return { kind: "form", api: "form", id: f.id, sid, rsid, title: f.title, fields: f.fields || [] }
}

// opencode 1.x "question" requests -> the same form shape the mod draws
function questionItem(q, rsid) {
  const sid = displaySid(rsid) || rsid
  const qs = q.questions || []
  const fields = qs.map((x, i) => ({
    key: `q${i + 1}`,
    type: x.multiple ? "multiselect" : "string",
    title: x.header || `Question ${i + 1}`,
    description: x.question,
    options: (x.options || []).map((o) => ({ value: o.label, label: o.label, description: o.description })),
    custom: x.custom !== false,
  }))
  return { kind: "form", api: "question", id: q.id, sid, rsid, title: qs[0]?.question || qs[0]?.header || "Question", fields, count: qs.length }
}

function questionAnswers(item, answer) {
  const out = []
  for (let i = 0; i < (item.count || 0); i++) {
    const v = answer?.[`q${i + 1}`]
    if (Array.isArray(v)) out.push(v.map(String))
    else if (v === undefined || v === null || v === "") out.push([])
    else out.push([String(v)])
  }
  return out
}

// ───────────────────────────────────────────────────── history / sync ──

function historyItems(messages) {
  const items = []
  for (const m of messages) {
    if (m.type === "user") items.push({ k: "user", text: m.text || "" })
    else if (m.type === "assistant") {
      for (const c of m.content || []) {
        if (c.type === "text" && c.text) items.push({ k: "text", text: c.text, agent: m.agent })
        else if (c.type === "tool") {
          const st = c.state?.status === "completed" ? "ok" : c.state?.status === "error" ? "err" : "run"
          items.push({ k: "tool", name: c.name, sum: summarize(c.name, c.state?.input), st })
        }
      }
      if (m.error?.message) items.push({ k: "err", text: m.error.message })
    } else if (m.type === "shell") {
      items.push({ k: "tool", name: "shell", sum: m.command, st: m.status === "running" ? "run" : "ok" })
    } else if (m.type === "idle" && m.outcome === "failed" && m.error?.message) {
      items.push({ k: "err", text: m.error.message })
    }
  }
  return items
}

async function syncSession(sid) {
  const s = tracked(sid)
  if (!s) return
  const r = R(sid)
  try {
    const info = (await api("GET", `/api/session/${encodeURIComponent(sid)}`))?.data
    r.missing = false
    if (info?.title) s.title = info.title
    if (info?.location?.directory) s.dir = tildify(info.location.directory)
    if (info?.agent) s.agent = info.agent
    if (modelKey(info?.model)) s.model = modelKey(info.model)
  } catch (e) {
    if (e.status === 404) {
      r.missing = true
      s.status = "missing"
      s.detail = "Session no longer exists in opencode"
      r.items = [{ k: "info", text: "This session no longer exists in opencode. Use + New session to start again in the same folder." }]
      pushSoon(sid)
      return
    }
    throw e
  }
  try {
    const msgs = (await api("GET", `/api/session/${encodeURIComponent(sid)}/message`, { query: { limit: 50, order: "desc" } }))?.data || []
    msgs.reverse()
    r.items = historyItems(msgs).slice(-MAX_ITEMS)
    r.textItems.clear()
  } catch (e) {
    log(`History for ${sid} failed: ${e.message}`)
  }
  // children (subagents) may hold permission requests too
  const ids = [sid]
  try {
    let kids = []
    if (oc.flavor === "release") {
      const res = await api("GET", `/session/${encodeURIComponent(sid)}/children`, { query: { directory: expandHome(s.dir) } })
      kids = Array.isArray(res) ? res : res?.data || []
    } else {
      kids = (await api("GET", "/api/session", { query: { parentID: sid, limit: 50 } }))?.data || []
    }
    for (const k of kids) {
      if (!k?.id) continue
      childOf.set(k.id, sid)
      ids.push(k.id)
    }
  } catch {}
  for (const id of ids) {
    try {
      const perms = (await api("GET", `/api/session/${encodeURIComponent(id)}/permission`))?.data || []
      for (const p of perms) trackPending(permItem(p, id))
    } catch {}
    try {
      if (oc.flavor === "release") {
        const qs = (await api("GET", `/api/session/${encodeURIComponent(id)}/question`))?.data || []
        for (const q of qs) trackPending(questionItem(q, id))
      } else {
        const forms = (await api("GET", `/api/session/${encodeURIComponent(id)}/form`))?.data || []
        for (const f of forms) trackPending(formItem(f, id))
      }
    } catch {}
  }
  if (![...pendingById.values()].some((p) => p.sid === sid) && s.status === "input") {
    s.status = "idle"
    s.detail = ""
  }
  pushSoon(sid)
}

async function syncAll() {
  for (const id of [...pendingById.keys()]) pendingById.delete(id)
  let active = []
  try {
    const data = (await api("GET", "/api/session/active"))?.data || []
    active = Array.isArray(data) ? data.map((x) => x.id || x.sessionID || x) : Object.keys(data)
  } catch {}
  for (const s of [...state.sessions]) {
    try {
      await syncSession(s.id)
      const r = R(s.id)
      r.working = active.includes(s.id)
      if (r.working && s.status !== "input") {
        s.status = "working"
        s.detail = s.detail || "Working…"
      } else if (!r.working && s.status === "working") {
        s.status = "idle"
        s.detail = ""
      }
    } catch (e) {
      log(`Sync ${s.id} failed: ${e.message}`)
    }
  }
  saveState()
  pushSoon()
}

// ─────────────────────────────────────────────────────────────── events ──

async function eventLoop() {
  for (let attempt = 0; !stopped; attempt++) {
    try {
      await waitForOpencode()
      const headers = { ...(oc.headers || {}), accept: "text/event-stream" }
      if (oc.auth) headers.authorization = oc.auth
      sseAbort = new AbortController()
      const res = await doFetch(oc.base + "/api/event", { headers, signal: sseAbort.signal })
      if (!res.ok || !res.body) throw new Error(`event stream ${res.status}`)
      log("Listening to opencode events")
      attempt = 0
      // Subscribe first, then catch up, so nothing slips through the gap.
      syncAll().catch((e) => log("Sync failed:", e.message))
      loadModels()
      const decoder = new TextDecoder()
      let buf = ""
      for await (const chunk of res.body) {
        if (stopped) return
        buf += decoder.decode(chunk, { stream: true })
        let idx
        while ((idx = buf.search(/\r?\n\r?\n/)) >= 0) {
          const block = buf.slice(0, idx)
          buf = buf.slice(idx).replace(/^\r?\n\r?\n/, "")
          const data = block
            .split(/\r?\n/)
            .filter((l) => l.startsWith("data:"))
            .map((l) => l.slice(5).replace(/^ /, ""))
            .join("\n")
          if (!data) continue
          let ev
          try {
            ev = JSON.parse(data)
          } catch {
            continue
          }
          try {
            handleEvent(ev)
          } catch (e) {
            log("Event handler error:", e.message)
          }
        }
      }
      throw new Error("event stream closed")
    } catch (e) {
      if (stopped) return
      oc.ok = false
      oc.msg = `lost opencode: ${e.cause?.code || e.message}`
      log(oc.msg)
      pushSoon()
      await sleep(Math.min(10000, 1000 * (attempt + 1)))
    }
  }
}

// Map opencode 1.x ("release") event names and shapes onto the newer ones,
// so the handler below only has to understand one vocabulary.
const LEGACY_DUPES = new Set(["permission.asked", "permission.replied", "question.asked", "question.replied", "question.rejected", "message.updated", "message.part.updated", "message.part.delta"])
function normalize(ev) {
  if (oc.flavor !== "release") return ev
  const t = ev?.type || ""
  const d = ev?.data || {}
  if (LEGACY_DUPES.has(t)) return null
  const mk = (type, data) => ({ type, data })
  switch (t) {
    case "session.next.text.delta":
      return mk("session.text.delta", { sessionID: d.sessionID, assistantMessageID: d.assistantMessageID, ordinal: d.textID, delta: d.delta })
    case "session.next.text.ended":
      return mk("session.text.ended", { sessionID: d.sessionID, assistantMessageID: d.assistantMessageID, ordinal: d.textID, text: d.text })
    case "session.next.reasoning.started":
      return mk("session.reasoning.started", { sessionID: d.sessionID })
    case "session.next.reasoning.ended":
      return mk("session.reasoning.ended", { sessionID: d.sessionID, text: d.text })
    case "session.next.tool.input.started":
      return mk("session.tool.input.started", { sessionID: d.sessionID, id: d.callID, name: d.name })
    case "session.next.tool.called":
      return mk("session.tool.called", { sessionID: d.sessionID, id: d.callID, name: d.tool, input: d.input })
    case "session.next.tool.success":
      return mk("session.tool.success", { sessionID: d.sessionID, id: d.callID, content: d.content })
    case "session.next.tool.failed":
      return mk("session.tool.failed", { sessionID: d.sessionID, id: d.callID, error: { message: d.error?.message || d.error?.data?.message || "tool failed" } })
    case "session.next.shell.ended":
      return mk("session.shell.ended", { sessionID: d.sessionID, output: { output: d.output } })
    case "session.next.step.started":
      return mk("session.step.started", { sessionID: d.sessionID })
    case "session.next.step.failed":
      return mk("session.step.failed", { sessionID: d.sessionID, error: { message: d.error?.data?.message || d.error?.message || d.error?.name || "model call failed" } })
    case "session.next.prompted":
      return mk("session.execution.started", { sessionID: d.sessionID })
    case "session.next.agent.switched":
      return mk("session.agent.selected", { sessionID: d.sessionID, agent: d.agent })
    case "session.next.model.switched":
      return mk("session.model.selected", { sessionID: d.sessionID, model: d.model })
    case "permission.v2.asked":
      return mk("permission.asked", d)
    case "permission.v2.replied":
      return mk("permission.replied", d)
    case "question.v2.asked":
      return mk("question.asked", d)
    case "question.v2.replied":
    case "question.v2.rejected":
      return mk("question.done", d)
    case "session.updated":
      return d.info?.title ? mk("session.renamed", { sessionID: d.sessionID, title: d.info.title }) : null
    case "session.created":
      return mk("session.created", { sessionID: d.sessionID, parentID: d.info?.parentID })
    case "session.status":
      if (d.status?.type === "busy") return mk("session.execution.started", { sessionID: d.sessionID })
      return ev
    case "session.idle":
      return mk("session.idle.release", { sessionID: d.sessionID })
    case "session.error": {
      const e = d.error || {}
      const name = e.name || e._tag || ""
      if (/Abort/i.test(name)) return mk("session.execution.interrupted", { sessionID: d.sessionID, reason: "user" })
      return mk("session.execution.failed", { sessionID: d.sessionID, error: { message: e.data?.message || e.message || name || "error" } })
    }
    default:
      return ev
  }
}

function handleEvent(raw) {
  const ev = normalize(raw)
  if (!ev) return
  const type = ev?.type
  const d = ev?.data || {}
  if (!type) return
  vlog("event", type)

  if (type === "session.created" && d.parentID && displaySid(d.parentID)) {
    childOf.set(d.sessionID, displaySid(d.parentID))
    return
  }
  if (type === "permission.asked") {
    if (!displaySid(d.sessionID)) return
    trackPending(permItem(d, d.sessionID))
    addConsole(displaySid(d.sessionID), "info", `waiting for approval: ${d.action} ${(d.resources || [])[0] || ""}`)
    return
  }
  if (type === "permission.replied") {
    dropPending(d.requestID)
    return
  }
  if (type === "form.created") {
    const f = d.form
    if (!f || !displaySid(f.sessionID)) return
    trackPending(formItem(f, f.sessionID))
    return
  }
  if (type === "form.replied" || type === "form.cancelled") {
    dropPending(d.id)
    return
  }
  if (type === "question.asked") {
    if (!displaySid(d.sessionID)) return
    trackPending(questionItem(d, d.sessionID))
    return
  }
  if (type === "question.done") {
    dropPending(d.requestID)
    return
  }

  const sid = d.sessionID
  if (!sid || !tracked(sid)) return // child-session chatter and other sessions are not shown
  const s = tracked(sid)
  const r = R(sid)

  switch (type) {
    case "session.renamed":
      s.title = d.title
      saveState()
      pushSoon()
      break
    case "session.deleted":
      r.missing = true
      setStatus(sid, "missing", "Session was deleted in opencode")
      break
    case "session.agent.selected":
      if (d.agent) s.agent = d.agent
      pushSoon()
      break
    case "session.model.selected":
      if (modelKey(d.model)) {
        s.model = modelKey(d.model)
        saveState()
        pushSoon()
      }
      break
    case "session.execution.started":
      // a stray "started" right after a failure must not hide the error
      if (r.failedAt && Date.now() - r.failedAt < 3000) break
      r.working = true
      if (s.status !== "input") setStatus(sid, "working", "Thinking…")
      break
    case "session.step.started":
      r.failedAt = 0
      r.working = true
      if (s.status !== "input") setStatus(sid, "working", "Thinking…")
      break
    case "session.reasoning.started":
      if (s.status !== "input") setStatus(sid, "working", "Thinking…")
      break
    case "session.reasoning.ended":
      if (d.text) addConsole(sid, "think", d.text.split("\n").find((l) => l.trim()) || "")
      break
    case "session.text.delta": {
      const key = `${d.assistantMessageID}:${d.ordinal}`
      let item = r.textItems.get(key)
      if (!item) {
        item = addItem(sid, { k: "text", text: "", agent: s.agent })
        r.textItems.set(key, item)
      }
      item.text += d.delta || ""
      if (s.status !== "input") setStatus(sid, "working", "Writing…")
      pushSoon(sid)
      break
    }
    case "session.text.ended": {
      const key = `${d.assistantMessageID}:${d.ordinal}`
      let item = r.textItems.get(key)
      if (!item) {
        item = addItem(sid, { k: "text", text: "", agent: s.agent })
        r.textItems.set(key, item)
      }
      if (typeof d.text === "string") item.text = d.text
      r.textItems.delete(key)
      r.lastText = item.text
      pushSoon(sid)
      break
    }
    case "session.tool.input.started": {
      const item = addItem(sid, { k: "tool", name: d.name, sum: "", st: "run" })
      r.tools.set(d.id, item)
      if (s.status !== "input") setStatus(sid, "working", `${d.name}…`)
      break
    }
    case "session.tool.called": {
      let item = r.tools.get(d.id)
      if (!item) {
        item = addItem(sid, { k: "tool", name: "tool", sum: "", st: "run" })
        r.tools.set(d.id, item)
      }
      if (d.name && (!item.name || item.name === "tool")) item.name = d.name
      item.sum = summarize(item.name, d.input)
      addConsole(sid, (item.name || "tool").slice(0, 6), item.sum)
      if (s.status !== "input") setStatus(sid, "working", `${item.name} ${item.sum}`.slice(0, 120))
      break
    }
    case "session.tool.success": {
      const item = r.tools.get(d.id)
      if (item) item.st = "ok"
      const out = contentText(d.content)
      if (out.trim()) addConsole(sid, "out", lastLines(out, 15))
      r.tools.delete(d.id)
      pushSoon(sid)
      break
    }
    case "session.tool.failed": {
      const item = r.tools.get(d.id)
      if (item) item.st = "err"
      addConsole(sid, "err", d.error?.message || "tool failed")
      const out = contentText(d.content)
      if (out.trim()) addConsole(sid, "err", lastLines(out, 10))
      r.tools.delete(d.id)
      pushSoon(sid)
      break
    }
    case "session.shell.ended": {
      const out = d.output?.output
      if (out) addConsole(sid, "out", lastLines(out, 15))
      break
    }
    case "session.status":
      if (d.status?.type === "retry" && s.status !== "input") setStatus(sid, "working", `Retrying: ${d.status.message || ""}`.slice(0, 120))
      break
    case "session.idle.release":
      // opencode 1.x has no "succeeded" event; going idle after work means done
      if (!r.working && s.status !== "working") break
      if (r.aborting) {
        r.aborting = false
        r.working = false
        r.tools.clear()
        addConsole(sid, "info", "stopped")
        setStatus(sid, "idle", "Stopped")
        break
      }
    // falls through
    case "session.execution.succeeded": {
      if (!r.working && s.status === "done") break
      r.working = false
      for (const it of r.tools.values()) it.st = "ok"
      r.tools.clear()
      bumpUnread(sid)
      setStatus(sid, "done", "Finished")
      addConsole(sid, "info", "finished")
      const body = (r.lastText || "").replace(/\s+/g, " ").trim().slice(0, 160)
      toast({ kind: "done", sid, title: `${s.title || "Session"} finished`, body })
      break
    }
    case "session.execution.failed": {
      if (!r.working && s.status === "error") break
      r.working = false
      r.tools.clear()
      const msg = d.error?.message || "failed"
      addItem(sid, { k: "err", text: msg })
      addConsole(sid, "err", msg)
      bumpUnread(sid)
      setStatus(sid, "error", msg.slice(0, 120))
      toast({ kind: "error", sid, title: `${s.title || "Session"} failed`, body: msg.slice(0, 200) })
      break
    }
    case "session.step.failed": {
      // The model call failed (bad key, no network, rate limit…). opencode may
      // retry; if it does, the next events flip the status back to working.
      const msg = d.error?.message || "model call failed"
      r.failedAt = Date.now()
      r.working = false
      r.tools.clear()
      addItem(sid, { k: "err", text: msg })
      addConsole(sid, "err", msg)
      bumpUnread(sid)
      setStatus(sid, "error", msg.slice(0, 120))
      toast({ kind: "error", sid, title: `${s.title || "Session"}: model call failed`, body: msg.slice(0, 200) })
      break
    }
    case "session.execution.interrupted":
      r.working = false
      r.aborting = false
      r.tools.clear()
      addConsole(sid, "info", `stopped (${d.reason || "interrupted"})`)
      setStatus(sid, "idle", "Stopped")
      break
    case "session.idle":
      if (s.status === "working") {
        r.working = false
        setStatus(sid, "idle", "")
      }
      break
  }
}

// ─────────────────────────────────────────────────────────────── game ──

let udp = null
let outSeq = 0
const inChunks = new Map()

const game = {
  lastPing: 0,
  map: null,
  tick: -1,
  connected() {
    return Date.now() - this.lastPing < GAME_GAP_MS
  },
}

function sendGame(obj) {
  if (!udp || stopped) return
  const buf = Buffer.from(JSON.stringify(obj), "utf8")
  const port = config.factorio_udp_port
  if (buf.length <= CHUNK) {
    udp.send(buf, port, "127.0.0.1")
    return
  }
  outSeq = (outSeq + 1) % 1e9
  const n = Math.ceil(buf.length / CHUNK)
  for (let i = 0; i < n; i++) {
    const head = Buffer.from(`C|${outSeq}|${i + 1}|${n}|`, "utf8")
    udp.send(Buffer.concat([head, buf.subarray(i * CHUNK, (i + 1) * CHUNK)]), port, "127.0.0.1")
  }
}

function toast(t) {
  if (game.connected()) sendGame({ t: "toast", ...t })
}

function sessionSummary(s) {
  const r = R(s.id)
  const pend = [...pendingById.values()].filter((p) => p.sid === s.id).length
  let status = s.status || "idle"
  if (r.missing) status = "missing"
  else if (pend > 0) status = "input"
  return { id: s.id, title: s.title, dir: s.dir, agent: s.agent, model: s.model || null, status, detail: s.detail || "", unread: s.unread || 0 }
}

function stateMessage(extra = {}) {
  return {
    t: "state",
    sessions: state.sessions.map(sessionSummary),
    active: state.active,
    recent: state.recent,
    default_dir: state.default_dir,
    pending: [...pendingById.values()].map(({ rsid, ...p }) => p),
    ...extra,
  }
}

function viewMessage(sid) {
  const r = R(sid)
  return {
    t: "view",
    id: sid,
    items: r.items.slice(-SEND_ITEMS).map((it) => ({ ...it, text: it.text !== undefined ? String(it.text).slice(-3000) : undefined })),
    console: r.console.slice(-SEND_CONSOLE),
    draft: state.drafts[sid] || "",
  }
}

function resumeRows() {
  return state.sessions.map((s) => {
    const sum = sessionSummary(s)
    const p = [...pendingById.values()].find((x) => x.sid === s.id)
    let line
    if (sum.status === "missing") line = "Session no longer exists — start a new one in the same folder"
    else if (p) line = p.kind === "perm" ? `Waiting on you: ${p.action} ${(p.resources || [])[0] || ""}` : `Question: ${p.title}`
    else if (sum.status === "done" && sum.unread) line = "Done · not reviewed yet"
    else if (sum.status === "working") line = "Still working"
    else if (state.drafts[s.id]) line = "Idle · unsent message kept"
    else line = `${U(sum.status)} · ${s.dir || ""}`
    return { sid: s.id, title: s.title, status: sum.status, line }
  })
}
const U = (s) => ({ idle: "Idle", working: "Working", input: "Needs input", done: "Done", error: "Error", missing: "Missing" })[s] || s

let pushTimer = null
let lastStateJSON = ""
let lastViewJSON = ""
function pushSoon() {
  if (pushTimer) return
  pushTimer = setTimeout(() => {
    pushTimer = null
    push(false)
  }, 250)
}

function push(force) {
  if (!game.connected()) return
  const st = stateMessage()
  const sj = JSON.stringify(st)
  if (force || sj !== lastStateJSON) {
    lastStateJSON = sj
    sendGame(st)
  }
  if (state.active && (state.ui.panel_open || state.ui.console_pinned)) {
    const v = viewMessage(state.active)
    const vj = JSON.stringify(v)
    if (force || vj !== lastViewJSON) {
      lastViewJSON = vj
      sendGame(v)
    }
  }
}

function heartbeat() {
  sendGame({ t: "hb", bridge: { version: VERSION, opencode_ok: oc.ok, opencode_state: oc.state, opencode_msg: oc.msg } })
}
function heartbeatSoon() {
  if (game.connected()) heartbeat()
  pushSoon()
}

// ─────────────────────────────────────────────── messages from the mod ──

const actions = {
  async ping(m) {
    const now = Date.now()
    const fresh = !game.connected() || m.map !== game.map || (typeof m.tick === "number" && m.tick < game.tick)
    game.lastPing = now
    game.map = m.map
    game.tick = m.tick
    heartbeat()
    if (fresh) {
      log(`Game connected (map ${m.map}) — sending your ${state.sessions.length} session(s)`)
      lastStateJSON = ""
      lastViewJSON = ""
      sendGame(
        stateMessage({
          apply_ui: true,
          ui: state.ui,
          resume: resumeRows(),
        }),
      )
      if (state.active) sendGame(viewMessage(state.active))
      sendModels()
      if (!models.length && oc.ok) loadModels()
    }
  },
  async hello(m) {
    return actions.ping(m)
  },

  async select(m) {
    if (!tracked(m.sid)) return
    state.active = m.sid
    const s = tracked(m.sid)
    s.unread = 0
    if (s.status === "done" || s.status === "error") {
      // seen it — keep the colour but stop counting it as news
    }
    saveState()
    lastViewJSON = ""
    push(false)
    sendGame(viewMessage(m.sid))
  },

  async ui(m) {
    state.ui = { ...state.ui, ...(m.ui || {}) }
    if (state.ui.panel_open && state.active) {
      const s = tracked(state.active)
      if (s) s.unread = 0
    }
    saveState()
    lastViewJSON = ""
    pushSoon()
  },

  async draft(m) {
    if (!m.sid) return
    if (m.text) state.drafts[m.sid] = String(m.text).slice(0, 20000)
    else delete state.drafts[m.sid]
    saveState()
  },

  async prompt(m) {
    const s = tracked(m.sid)
    if (!s) return
    const text = String(m.text || "").trim()
    if (!text) return
    addItem(m.sid, { k: "user", text })
    R(m.sid).working = true
    delete state.drafts[m.sid]
    setStatus(m.sid, "working", "Sending…")
    try {
      const body = oc.flavor === "release" ? { prompt: { text } } : { text }
      await api("POST", `/api/session/${encodeURIComponent(m.sid)}/prompt`, { body })
    } catch (e) {
      addItem(m.sid, { k: "err", text: `Could not send: ${e.message}` })
      setStatus(m.sid, "error", "Could not send")
      toast({ kind: "error", sid: m.sid, title: "Message not sent", body: e.message })
    }
  },

  async perm(m) {
    const p = pendingById.get(m.rid)
    const rsid = p?.rsid || m.sid
    const decision = ["once", "always", "reject"].includes(m.decision) ? m.decision : "reject"
    const body = oc.flavor === "release" ? { reply: decision } : { decision }
    if (m.message) body.message = String(m.message)
    try {
      await api("POST", `/api/session/${encodeURIComponent(rsid)}/permission/${encodeURIComponent(m.rid)}/reply`, { body })
      addConsole(p?.sid || m.sid, "info", `${decision === "reject" ? "denied" : "allowed"}: ${p?.action || ""}`)
      dropPending(m.rid)
    } catch (e) {
      if (e.status === 404) dropPending(m.rid)
      toast({ kind: "error", sid: p?.sid || m.sid, title: "Reply failed", body: e.message })
      pushSoon()
    }
  },

  async form(m) {
    const p = pendingById.get(m.fid)
    const rsid = p?.rsid || m.sid
    const answer = m.answer && !Array.isArray(m.answer) ? m.answer : {}
    try {
      if (p?.api === "question") {
        await api("POST", `/api/session/${encodeURIComponent(rsid)}/question/${encodeURIComponent(m.fid)}/reply`, { body: { answers: questionAnswers(p, answer) } })
      } else {
        await api("POST", `/api/session/${encodeURIComponent(rsid)}/form/${encodeURIComponent(m.fid)}/reply`, { body: { answer } })
      }
      dropPending(m.fid)
    } catch (e) {
      if (e.status === 404 || e.status === 409) dropPending(m.fid)
      toast({ kind: "error", sid: p?.sid || m.sid, title: "Answer not accepted", body: e.message })
      pushSoon() // the question comes back if it is still open
      lastStateJSON = ""
    }
  },

  async form_cancel(m) {
    const p = pendingById.get(m.fid)
    const rsid = p?.rsid || m.sid
    try {
      if (p?.api === "question") await api("POST", `/api/session/${encodeURIComponent(rsid)}/question/${encodeURIComponent(m.fid)}/reject`)
      else await api("DELETE", `/api/session/${encodeURIComponent(rsid)}/form/${encodeURIComponent(m.fid)}`, { query: { message: "Dismissed from Factorio" } })
    } catch (e) {
      if (e.status !== 404) toast({ kind: "error", sid: p?.sid || m.sid, title: "Could not dismiss", body: e.message })
    }
    dropPending(m.fid)
  },

  async abort(m) {
    if (!tracked(m.sid)) return
    R(m.sid).aborting = true
    try {
      await api("POST", `/api/session/${encodeURIComponent(m.sid)}/interrupt`)
    } catch (e) {
      toast({ kind: "error", sid: m.sid, title: "Stop failed", body: e.message })
    }
  },

  async agent(m) {
    const s = tracked(m.sid)
    if (!s || !m.agent || s.agent === m.agent) return
    try {
      await api("POST", `/api/session/${encodeURIComponent(m.sid)}/agent`, { body: { agent: m.agent } })
      s.agent = m.agent
      saveState()
      pushSoon()
    } catch (e) {
      toast({ kind: "error", sid: m.sid, title: "Could not switch agent", body: e.message })
      lastStateJSON = ""
      pushSoon()
    }
  },

  async model(m) {
    const s = tracked(m.sid)
    const ref = modelRef(m.model)
    if (!s || !ref || s.model === m.model) return
    try {
      await api("POST", `/api/session/${encodeURIComponent(m.sid)}/model`, { body: { model: ref } })
      s.model = m.model
      addConsole(m.sid, "info", `model: ${m.model}`)
      saveState()
      pushSoon()
    } catch (e) {
      toast({ kind: "error", sid: m.sid, title: "Could not switch model", body: e.message })
      lastStateJSON = ""
      pushSoon()
    }
  },

  async models() {
    await loadModels()
    sendModels()
  },

  // Open a session that already exists in opencode (e.g. started in the TUI).
  async attach(m) {
    if (!m.sid) return
    if (tracked(m.sid)) return actions.select(m)
    try {
      const info = (await api("GET", `/api/session/${encodeURIComponent(m.sid)}`))?.data
      if (!info?.id) throw new Error("session not found")
      const dir = info.location?.directory ? tildify(info.location.directory) : m.dir || ""
      state.sessions.push({ id: info.id, title: info.title || path.basename(dir), dir, agent: info.agent || "build", model: modelKey(info.model), status: "idle", detail: "", unread: 0 })
      state.active = info.id
      if (dir) state.recent = [dir, ...state.recent.filter((x) => x !== dir)].slice(0, 8)
      saveState()
      log(`Opened existing session ${info.id} (${info.title || ""})`)
      await syncSession(info.id)
      lastViewJSON = ""
      push(false)
      sendGame(viewMessage(info.id))
    } catch (e) {
      toast({ kind: "error", title: "Could not open that session", body: e.message })
    }
  },

  async close(m) {
    const i = state.sessions.findIndex((s) => s.id === m.sid)
    if (i < 0) return
    state.sessions.splice(i, 1)
    delete state.drafts[m.sid]
    rt.delete(m.sid)
    for (const [id, p] of pendingById) if (p.sid === m.sid) pendingById.delete(id)
    if (state.active === m.sid) state.active = state.sessions[0]?.id || null
    saveState()
    lastViewJSON = ""
    push(false)
    if (state.active) sendGame(viewMessage(state.active))
  },

  async new(m) {
    const abs = path.resolve(expandHome(m.dir))
    let st
    try {
      st = await fsp.stat(abs)
    } catch {
      toast({ kind: "error", title: "Folder not found", body: tildify(abs) })
      return
    }
    if (!st.isDirectory()) {
      toast({ kind: "error", title: "Not a folder", body: tildify(abs) })
      return
    }
    try {
      const body = { location: { directory: abs } }
      if (m.agent) body.agent = m.agent
      if (modelRef(m.model)) body.model = modelRef(m.model)
      const info = (await api("POST", "/api/session", { body }))?.data
      if (!info?.id) throw new Error("opencode returned no session id")
      const entry = {
        id: info.id,
        title: info.title || path.basename(abs),
        dir: tildify(abs),
        agent: info.agent || m.agent || "build",
        model: modelKey(info.model) || (modelRef(m.model) ? m.model : null),
        status: "idle",
        detail: "",
        unread: 0,
      }
      state.sessions.push(entry)
      state.active = entry.id
      state.recent = [entry.dir, ...state.recent.filter((d) => d !== entry.dir)].slice(0, 8)
      if (m.make_default) state.default_dir = entry.dir
      R(entry.id).items = [{ k: "info", text: `New session in ${entry.dir}${gitBranch(abs) ? ` (git: ${gitBranch(abs)})` : ""}. Type below to start.` }]
      saveState()
      log(`New session ${entry.id} in ${entry.dir}`)
      lastViewJSON = ""
      push(false)
      sendGame(viewMessage(entry.id))
    } catch (e) {
      toast({ kind: "error", title: "Could not start a session", body: e.message })
    }
  },

  async ls(m) {
    const abs = path.resolve(expandHome(m.path || "~"))
    const reply = { t: "dir", req: m.req, path: tildify(abs), parent: tildify(path.dirname(abs)), entries: [], git: gitBranch(abs), sessions: [] }
    // opencode sessions that live in this folder, newest first (not sub-agent sessions)
    try {
      const list = (await api("GET", "/api/session", { query: { directory: abs, limit: 30, order: "desc" } }))?.data || []
      reply.sessions = list
        .filter((x) => !x.parentID && (!x.location?.directory || path.resolve(x.location.directory) === abs))
        .slice(0, 15)
        .map((x) => ({ id: x.id, title: x.title || x.id, when: ago(x.time?.updated || x.time?.created), open: !!tracked(x.id) }))
    } catch (e) {
      vlog(`Listing sessions for ${abs} failed: ${e.message}`)
    }
    try {
      const ents = await fsp.readdir(abs, { withFileTypes: true })
      reply.entries = ents
        .filter((e) => (e.isDirectory() || e.isSymbolicLink()) && !e.name.startsWith("."))
        .filter((e) => {
          if (!e.isSymbolicLink()) return true
          try {
            return fs.statSync(path.join(abs, e.name)).isDirectory()
          } catch {
            return false
          }
        })
        .map((e) => ({ name: e.name, git: fs.existsSync(path.join(abs, e.name, ".git")) }))
        .sort((a, b) => a.name.localeCompare(b.name))
        .slice(0, 300)
    } catch (e) {
      reply.error = e.code === "ENOENT" ? "Folder not found" : e.message
    }
    sendGame(reply)
  },
}

function onMessage(buf, rinfo) {
  if (rinfo.address !== "127.0.0.1" && rinfo.address !== "::1" && rinfo.address !== "::ffff:127.0.0.1") return
  let text = buf.toString("utf8")
  if (text.startsWith("C|")) {
    const mm = /^C\|(\d+)\|(\d+)\|(\d+)\|/.exec(text)
    if (!mm) return
    const head = Buffer.byteLength(mm[0])
    const [id, i, n] = [mm[1], Number(mm[2]), Number(mm[3])]
    const key = `${rinfo.port}:${id}`
    let c = inChunks.get(key)
    if (!c) {
      c = { n, parts: new Map(), at: Date.now() }
      inChunks.set(key, c)
    }
    c.parts.set(i, buf.subarray(head))
    if (c.parts.size < c.n) return
    inChunks.delete(key)
    text = Buffer.concat([...Array(c.n).keys()].map((k) => c.parts.get(k + 1))).toString("utf8")
  }
  let msg
  try {
    msg = JSON.parse(text)
  } catch {
    return
  }
  vlog("<-", msg.t)
  const fn = actions[msg.t]
  if (fn) fn(msg).catch((e) => log(`Handling "${msg.t}" failed:`, e.message))
}

// ─────────────────────────────────────────────────────────────── main ──

function bindUdp() {
  return new Promise((resolve, reject) => {
    const sock = dgram.createSocket("udp4")
    const onError = (e) => {
      sock.close()
      reject(e)
    }
    sock.once("error", onError)
    sock.bind(config.bridge_udp_port, "127.0.0.1", () => {
      sock.off("error", onError)
      sock.on("error", (e) => log("UDP error:", e.message))
      sock.on("message", onMessage)
      resolve(sock)
    })
  })
}

let chunkTimer = null

/**
 * Start the bridge.
 *   transport: { baseUrl, fetch, headers }  — run inside opencode (plugin)
 *   url/password                            — use an opencode server that is already running
 *   otherwise                               — start `opencode serve` ourselves
 * Rejects with code EADDRINUSE when another bridge already owns the UDP port.
 */
export async function start(o = {}) {
  opts = o
  stopped = false
  if (o.log) logSink = o.log
  HOME = o.home || defaultHome()
  CONFIG_FILE = path.join(HOME, "config.json")
  STATE_FILE = path.join(HOME, "state.json")
  SERVER_DIR = path.join(HOME, "server")
  fs.mkdirSync(SERVER_DIR, { recursive: true })
  let c = loadJSON(CONFIG_FILE, null)
  if (!c) {
    c = structuredClone(DEFAULT_CONFIG)
    writeJSONAtomic(CONFIG_FILE, c)
    log(`Wrote default config to ${CONFIG_FILE}`)
  }
  config = { ...DEFAULT_CONFIG, ...c, opencode: { ...DEFAULT_CONFIG.opencode, ...(c.opencode || {}) } }
  if (o.factorioPort) config.factorio_udp_port = o.factorioPort
  if (o.bridgePort) config.bridge_udp_port = o.bridgePort
  if (o.url) config.opencode.url = o.url
  if (o.password) config.opencode.password = o.password
  if (o.command) config.opencode.command = o.command

  udp = await bindUdp()
  loadState()
  log(`opencode-factorio ${VERSION}`)
  log(`Listening for the mod on udp://127.0.0.1:${config.bridge_udp_port}, talking to Factorio on port ${config.factorio_udp_port}`)
  log(`State: ${STATE_FILE}  (${state.sessions.length} session(s))`)
  log(`Start Factorio with:  --enable-lua-udp ${config.factorio_udp_port}`)
  chunkTimer = setInterval(() => {
    const now = Date.now()
    for (const [k, ch] of inChunks) if (now - ch.at > 30000) inChunks.delete(k)
  }, 10000)
  chunkTimer.unref?.()
  await startOpencode()
  eventLoop()
}

export function stop() {
  if (stopped) return
  stopped = true
  log("Shutting down")
  clearTimeout(saveTimer)
  if (respawnTimer) clearTimeout(respawnTimer)
  respawnTimer = null
  try {
    if (STATE_FILE) writeJSONAtomic(STATE_FILE, state)
  } catch {}
  clearInterval(chunkTimer)
  stopOpencode()
  try {
    udp?.close()
  } catch {}
  udp = null
}

export { VERSION }
