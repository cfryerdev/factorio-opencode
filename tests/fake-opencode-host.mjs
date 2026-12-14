// Loads the opencode-factorio plugin the way opencode does, with a client
// config pointing at the mock server. Lets the harness test the plugin path.
// usage: node fake-opencode-host.mjs <plugin.mjs> <baseUrl> <password> [instances]
import { pathToFileURL } from "node:url"
const [pluginPath, baseUrl, password, n = "2"] = process.argv.slice(2)
const mod = await import(pathToFileURL(pluginPath).href)
const plugin = mod.default
const auth = "Basic " + Buffer.from(`opencode:${password}`).toString("base64")
const hooks = []
for (let i = 0; i < Number(n); i++) {
  // opencode loads one copy per project folder; each gets its own client config
  const input = {
    directory: `/tmp/project-${i}`,
    serverUrl: new URL(baseUrl),
    client: { _client: { getConfig: () => ({ baseUrl, headers: { "content-type": "application/json", authorization: auth, "x-opencode-directory": `%2Ftmp%2Fproject-${i}` }, fetch: (req) => fetch(req) }) } },
  }
  hooks.push(await plugin.setup(input))
}
console.log(`fake opencode host: loaded ${plugin.id} x${n}`)
const bye = async () => { for (const h of hooks) await h?.dispose?.(); process.exit(0) }
process.on("SIGTERM", bye)
process.on("SIGINT", bye)
setInterval(() => {}, 1 << 30)
