// A small fake of the opencode HTTP API, enough to drive the bridge.
// FLAVOR=release imitates opencode 1.x as shipped on npm (session.next.* /
// permission.v2.* / question.v2.* events, {prompt:{text}}, {reply}).
// FLAVOR=dev imitates the newer v2 API (session.* / permission.* / form.*).
import http from "node:http"

const PORT = Number(process.argv[2] || 47000)
const PASSWORD = process.argv[3] || "pw"
const FLAVOR = process.argv[4] || "dev"
const REL = FLAVOR === "release"
const AUTH = "Basic " + Buffer.from(`opencode:${PASSWORD}`).toString("base64")

const sessions = new Map()
const perms = new Map()
const asks = new Map() // forms (dev) or questions (release)
const clients = new Set()
const log = []
let n = 0
const waiters = new Map()

function emit(type, data) {
  const ev = { id: `evt_${++n}`, created: Date.now(), type, data }
  for (const res of clients) res.write(`event: message\ndata: ${JSON.stringify(ev)}\n\n`)
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))
const T = (dev, rel) => (REL ? rel : dev)

function started(sid) {
  if (REL) {
    emit("session.next.prompted", { timestamp: Date.now(), sessionID: sid, messageID: "msg_x", prompt: {}, delivery: "queue" })
    emit("session.status", { sessionID: sid, status: { type: "busy" } })
  } else emit("session.execution.started", { sessionID: sid })
}
function finished(sid) {
  if (REL) {
    emit("session.status", { sessionID: sid, status: { type: "idle" } })
    emit("session.idle", { sessionID: sid })
  } else {
    emit("session.execution.succeeded", { sessionID: sid })
    emit("session.idle", { sessionID: sid })
  }
}
function text(sid, mid, ord, t, delta) {
  if (delta) emit(T("session.text.delta", "session.next.text.delta"), REL ? { timestamp: 1, sessionID: sid, assistantMessageID: mid, textID: `t${ord}`, delta: t } : { sessionID: sid, assistantMessageID: mid, ordinal: ord, delta: t })
  else emit(T("session.text.ended", "session.next.text.ended"), REL ? { timestamp: 1, sessionID: sid, assistantMessageID: mid, textID: `t${ord}`, text: t } : { sessionID: sid, assistantMessageID: mid, ordinal: ord, text: t })
}

async function runTurn(sid, prompt) {
  const s = sessions.get(sid)
  started(sid)
  const mid = `msg_${++n}`
  if (/ask/i.test(prompt)) {
    let id, answer
    if (REL) {
      const q = { id: `que_${++n}`, sessionID: sid, questions: [{ question: "Autosave or a Save button?", header: "Pick one", options: [{ label: "Save as you go", description: "" }, { label: "Save button", description: "" }], custom: true }] }
      asks.set(q.id, q)
      id = q.id
      emit("question.asked", { id: q.id, sessionID: sid, questions: q.questions }) // legacy duplicate, must be ignored
      emit("question.v2.asked", q)
    } else {
      const form = { id: `frm_${++n}`, sessionID: sid, title: "Autosave or a Save button?", fields: [{ key: "choice", type: "string", title: "Pick one", options: [{ value: "auto", label: "Save as you go" }, { value: "button", label: "Save button" }], custom: true }] }
      asks.set(form.id, form)
      id = form.id
      emit("form.created", { form })
    }
    answer = await new Promise((r) => waiters.set(id, r))
    const t = `You picked ${JSON.stringify(answer)}`
    s.messages.push({ id: `msg_${++n}`, type: "assistant", time: { created: Date.now() }, content: [{ type: "text", text: t }] })
    text(sid, mid, 0, t)
    finished(sid)
    return
  }
  for (const piece of ["Found it — ", "calcTotal() rounds each line. ", "Fixing and testing."]) {
    text(sid, mid, 0, piece, true)
    await sleep(60)
  }
  text(sid, mid, 0, "Found it — calcTotal() rounds each line. Fixing and testing.")
  if (REL) {
    emit("session.next.tool.input.started", { timestamp: 1, sessionID: sid, assistantMessageID: mid, callID: "call_1", name: "bash" })
    emit("session.next.tool.called", { timestamp: 1, sessionID: sid, assistantMessageID: mid, callID: "call_1", tool: "bash", input: { command: "npm test" }, provider: { executed: false } })
  } else {
    emit("session.tool.input.started", { sessionID: sid, assistantMessageID: mid, id: "call_1", name: "bash" })
    emit("session.tool.called", { sessionID: sid, assistantMessageID: mid, id: "call_1", input: { command: "npm test" }, executed: false })
  }
  const perm = { id: `per_${++n}`, sessionID: sid, action: "bash", resources: ["npm test"], message: "Run the tests" }
  perms.set(perm.id, perm)
  if (REL) {
    emit("permission.asked", { id: perm.id, sessionID: sid, permission: "bash", patterns: ["npm test"] }) // legacy dupe
    emit("permission.v2.asked", perm)
  } else emit("permission.asked", perm)
  const decision = await new Promise((r) => waiters.set(perm.id, r))
  if (decision === "abort") return
  if (decision === "reject") {
    if (REL) emit("session.next.tool.failed", { timestamp: 1, sessionID: sid, assistantMessageID: mid, callID: "call_1", error: { message: "User denied" }, provider: { executed: false } })
    else emit("session.tool.failed", { sessionID: sid, assistantMessageID: mid, id: "call_1", error: { type: "denied", message: "User denied" }, executed: false })
  } else {
    const content = [{ type: "text", text: "✓ tests/tax.test.ts (13)\nTests  13 passed (0.9 s)" }]
    if (REL) emit("session.next.tool.success", { timestamp: 1, sessionID: sid, assistantMessageID: mid, callID: "call_1", structured: {}, content, provider: { executed: true } })
    else emit("session.tool.success", { sessionID: sid, assistantMessageID: mid, id: "call_1", content, executed: true })
  }
  text(sid, mid, 1, "All 13 tests pass.")
  s.messages.push({ id: mid, type: "assistant", agent: s.agent, time: { created: Date.now() }, content: [{ type: "text", text: "All 13 tests pass." }] })
  finished(sid)
}

function json(res, code, body) {
  res.writeHead(code, { "content-type": "application/json" })
  res.end(body === undefined ? "" : JSON.stringify(body))
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, "http://x")
  let body = ""
  for await (const c of req) body += c
  const data = body ? JSON.parse(body) : undefined
  log.push({ method: req.method, path: url.pathname, query: Object.fromEntries(url.searchParams), body: data })
  if (url.pathname === "/__log") return json(res, 200, log)
  if (req.headers.authorization !== AUTH) return json(res, 401, { _tag: "UnauthorizedError", message: "Unauthorized" })
  const p = url.pathname.split("/").filter(Boolean)
  if (url.pathname === "/api/health") {
    if (REL) return json(res, 200, { healthy: true })
    res.writeHead(200, { "content-type": "text/html" })
    return res.end("<!doctype html><html></html>")
  }
  if (url.pathname === "/api/info") {
    if (!REL) return json(res, 200, { name: "mock" })
    res.writeHead(200, { "content-type": "text/html" })
    return res.end("<!doctype html><html></html>")
  }
  if (url.pathname === "/api/event") {
    res.writeHead(200, { "content-type": "text/event-stream" })
    res.write(`data: ${JSON.stringify({ type: "server.connected", data: {} })}\n\n`)
    clients.add(res)
    req.on("close", () => clients.delete(res))
    return
  }
  if (url.pathname === "/api/session/active") return json(res, 200, { data: REL ? {} : [] })
  if (url.pathname === "/api/session" && req.method === "POST") {
    const id = `ses_${++n}`
    const s = { id, title: "New session", location: data.location, agent: data.agent || "build", messages: [] }
    sessions.set(id, s)
    if (REL) emit("session.created", { sessionID: id, info: { id, title: s.title } })
    else emit("session.created", { sessionID: id, location: data.location, slug: id, version: "1" })
    return json(res, 200, { data: { id, title: s.title, agent: s.agent, location: s.location, projectID: "p", cost: 0, tokens: {}, time: { created: 1, updated: 1 } } })
  }
  if (url.pathname === "/api/session" && req.method === "GET") return json(res, 200, { data: [], cursor: {} })
  if (REL && p[0] === "session" && p[2] === "children") return json(res, 200, [])
  if (p[0] === "api" && p[1] === "session" && p[2]) {
    const s = sessions.get(p[2])
    if (!s) return json(res, 404, { _tag: "SessionNotFoundError", message: "Session not found" })
    const rest = p.slice(3).join("/")
    if (rest === "" && req.method === "GET") return json(res, 200, { data: { id: s.id, title: s.title, agent: s.agent, location: s.location } })
    if (rest === "message") return json(res, 200, { data: [...s.messages].reverse(), cursor: {} })
    if (rest === "permission") return json(res, 200, { data: [...perms.values()].filter((x) => x.sessionID === s.id) })
    if (rest === (REL ? "question" : "form") && req.method === "GET") return json(res, 200, { data: [...asks.values()].filter((x) => x.sessionID === s.id) })
    if (rest === "prompt") {
      const t = REL ? data?.prompt?.text : data?.text
      if (typeof t !== "string") return json(res, 400, { message: "bad prompt body" })
      s.messages.push({ id: `msg_${++n}`, type: "user", text: t, time: { created: Date.now() } })
      if (s.title === "New session") {
        s.title = t.slice(0, 24)
        if (REL) emit("session.updated", { sessionID: s.id, info: { id: s.id, title: s.title } })
        else emit("session.renamed", { sessionID: s.id, title: s.title })
      }
      runTurn(s.id, t)
      return json(res, 200, { data: { id: "msg", sessionID: s.id } })
    }
    if (p[3] === "permission" && p[5] === "reply") {
      const id = p[4]
      if (!perms.has(id)) return json(res, 404, { message: "PermissionNotFound" })
      const decision = REL ? data.reply : data.decision
      if (!["once", "always", "reject"].includes(decision)) return json(res, 400, { message: "bad reply body" })
      perms.delete(id)
      emit(T("permission.replied", "permission.v2.replied"), { sessionID: s.id, requestID: id, reply: decision })
      waiters.get(id)?.(decision)
      return json(res, 204)
    }
    if (!REL && p[3] === "form" && p[5] === "reply") {
      const id = p[4]
      if (!asks.has(id)) return json(res, 404, { message: "FormNotFound" })
      if (Array.isArray(data.answer) || typeof data.answer !== "object") return json(res, 400, { message: "answer must be an object" })
      asks.delete(id)
      emit("form.replied", { id, sessionID: s.id, answer: data.answer })
      waiters.get(id)?.(data.answer)
      return json(res, 204)
    }
    if (REL && p[3] === "question" && p[5] === "reply") {
      const id = p[4]
      if (!asks.has(id)) return json(res, 404, { message: "QuestionNotFound" })
      if (!Array.isArray(data.answers)) return json(res, 400, { message: "answers must be an array" })
      asks.delete(id)
      emit("question.v2.replied", { sessionID: s.id, requestID: id, answers: data.answers })
      waiters.get(id)?.(data.answers)
      return json(res, 204)
    }
    if ((REL && p[3] === "question" && p[5] === "reject") || (!REL && p[3] === "form" && p[4] && req.method === "DELETE")) {
      asks.delete(p[4])
      emit(T("form.cancelled", "question.v2.rejected"), REL ? { sessionID: s.id, requestID: p[4] } : { id: p[4], sessionID: s.id })
      return json(res, 204)
    }
    if (rest === "interrupt") {
      for (const [id, pr] of perms) if (pr.sessionID === s.id) { perms.delete(id); waiters.get(id)?.("abort") }
      if (REL) {
        emit("session.error", { sessionID: s.id, error: { name: "MessageAbortedError", data: { message: "aborted" } } })
        emit("session.idle", { sessionID: s.id })
        return json(res, 204)
      }
      emit("session.execution.interrupted", { sessionID: s.id, reason: "user" })
      return json(res, 200, { interrupted: true })
    }
    if (rest === "agent") {
      s.agent = data.agent
      return json(res, 204)
    }
  }
  json(res, 404, { message: `no route ${req.method} ${url.pathname}` })
})
server.listen(PORT, "127.0.0.1", () => console.log(`mock opencode (${FLAVOR}) on ${PORT}`))
