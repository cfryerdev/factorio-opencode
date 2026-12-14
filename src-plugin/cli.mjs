#!/usr/bin/env node
// opencode-factorio — standalone companion app.
//
// Most players don't need this: install the opencode plugin instead
// (opencode plugin add opencode-factorio) and just keep opencode open.
// This app is for running without the plugin; it starts `opencode serve` itself.

import { start, stop, defaultHome, VERSION } from "./core.mjs"

const HELP = `opencode-factorio ${VERSION} — standalone companion app

Usage: npx opencode-factorio [options]

  --home DIR               Where config.json and state.json live
                           (default ${defaultHome()})
  --opencode-url URL       Use an opencode server that is already running
                           (default: start "opencode serve" for you)
  --opencode-password PW   Password for that server (or set OPENCODE_SERVER_PASSWORD)
  --opencode-command CMD   opencode executable to start (default "opencode")
  --factorio-port N        Port given to Factorio's --enable-lua-udp (default 34321)
  --bridge-port N          Port this app listens on; must match the mod
                           setting "Bridge UDP port" (default 34320)
  -v, --verbose            Log every message
  --version, --help

Tip: you can skip this app entirely by installing the opencode plugin:
  opencode plugin add opencode-factorio
`

function parseArgs(argv) {
  const out = {}
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    const next = () => argv[++i]
    if (a === "--help" || a === "-h") out.help = true
    else if (a === "--home") out.home = next()
    else if (a === "--opencode-url") out.url = next()
    else if (a === "--opencode-password") out.password = next()
    else if (a === "--opencode-command") out.command = next()
    else if (a === "--factorio-port") out.factorioPort = Number(next())
    else if (a === "--bridge-port") out.bridgePort = Number(next())
    else if (a === "--verbose" || a === "-v") out.verbose = true
    else if (a === "--version") out.version = true
    else {
      console.error(`Unknown option ${a}. Try --help.`)
      process.exit(2)
    }
  }
  return out
}

const args = parseArgs(process.argv.slice(2))
if (args.help) {
  console.log(HELP)
  process.exit(0)
}
if (args.version) {
  console.log(VERSION)
  process.exit(0)
}

function shutdown() {
  stop()
  process.exit(0)
}
process.on("SIGINT", shutdown)
process.on("SIGTERM", shutdown)

try {
  await start(args)
} catch (e) {
  if (e.code === "EADDRINUSE") {
    console.error(
      `Port ${args.bridgePort || 34320} is already in use. Is opencode with the Factorio plugin (or another copy of this app) already running?\n` +
        `If so, you don't need this app. Otherwise pick another port with --bridge-port (and change the mod setting to match).`,
    )
    process.exit(1)
  }
  throw e
}
