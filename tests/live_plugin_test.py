"""The real opencode (npm opencode-ai) loads the opencode-factorio plugin
(registered as a local plugin with deploy_local.sh); the simulated game connects to
it. No model provider is reachable from the test machine, so a prompt can't
complete; the check is that everything up to the model call works."""
import os, sys, time, json, tempfile, subprocess, signal, urllib.request, base64
sys.path.insert(0, os.path.dirname(__file__))
import harness as H

def main():
    home = tempfile.mkdtemp(prefix="ocf-plugin-")
    json.dump({"bridge_udp_port": H.BRIDGE_PORT, "factorio_udp_port": H.GAME_PORT, "opencode": {}}, open(os.path.join(home, "config.json"), "w"))
    proj = tempfile.mkdtemp(prefix="plugin-proj-")
    subprocess.run(["git", "init", "-q", proj])
    env = dict(os.environ, OPENCODE_FACTORIO_HOME=home, OPENCODE_SERVER_PASSWORD="pw")
    oc = subprocess.Popen(["opencode", "serve", "--hostname", "127.0.0.1", "--port", "47520"], cwd=proj, env=env,
                          stdout=open("/tmp/oc-plugin.log", "w"), stderr=subprocess.STDOUT)
    try:
        time.sleep(5)
        # `opencode` in a terminal opens its project folder right away; `serve` opens one on first use
        req = urllib.request.Request(f"http://127.0.0.1:47520/session?directory={proj}", headers={"authorization": "Basic " + base64.b64encode(b"opencode:pw").decode()})
        urllib.request.urlopen(req, timeout=30).read()
        g = H.Game("plugin-live")
        g.setting_defaults["opencode-bridge-port"] = H.BRIDGE_PORT
        g.init()
        ok = g.run_for(30, lambda: g.find_caption("No sessions") is not None)
        H.check(ok, "game connected to the plugin running inside real opencode")
        plog = open(os.path.join(home, "plugin.log")).read() if os.path.exists(os.path.join(home, "plugin.log")) else ""
        H.check("setup: " in plog or "Running inside opencode" in plog, "plugin started inside opencode (plugin.log)")
        H.check("opencode is up" in plog, "plugin connected to opencode")
        H.check(g.player.gui.screen.oc_setup is None, "no setup window when everything is connected")
        g.fire("opencode-toggle")
        H.check(g.player.gui.screen.oc_main is not None, "Alt+O opens the panel")
        g.click(g.find_tag("new_session"))
        tf = g.find(lambda e: e.name == "oc_ns_dir")
        tf.text = proj
        g.fire("on_gui_text_changed", tf)
        g.click(g.find_tag("ns_start"))
        ok = g.run_for(20, lambda: g.find_caption("Type below to start") is not None)
        H.check(ok, "session created through the plugin")
        inp = g.find(lambda e: e.name == "oc_input")
        inp.text = "say hi"
        g.click(g.find_tag("send"))
        ok = g.run_for(40, lambda: g.find_caption("model call failed") is not None)
        H.check(ok, "prompt reached the model step (fails here: no provider) and the error shows in-game")
        g.close()
    finally:
        oc.send_signal(signal.SIGTERM)
        time.sleep(1.5)
        print("--- plugin.log ---")
        p = os.path.join(home, "plugin.log")
        print(open(p).read()[-1500:] if os.path.exists(p) else "(none)")
    print("\n[live plugin]", "ALL CHECKS PASSED" if H.failures == 0 else f"{H.failures} CHECK(S) FAILED")

if __name__ == "__main__":
    main()
    sys.exit(1 if H.failures else 0)
