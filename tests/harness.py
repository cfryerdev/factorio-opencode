"""Run the real opencode-hud Lua code in a strict Factorio stand-in, wired over
real UDP to the real bridge, which talks to a mock opencode server.

Usage: python3 harness.py   (exits non-zero on the first failed check)
"""
import json, os, re, socket, subprocess, sys, tempfile, time, shutil, signal
from lupa import lua52

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
MOD = os.environ.get("MOD_DIR", os.path.join(ROOT, "src-mod"))
BRIDGE_DIR = os.environ.get("BRIDGE_DIR", os.path.join(ROOT, "src-plugin"))
BRIDGE = os.path.join(BRIDGE_DIR, "cli.mjs")
PLUGIN = os.path.join(BRIDGE_DIR, "plugin.mjs")
# MODE=plugin runs the bridge as an opencode plugin inside a fake opencode host;
# MODE=cli runs the standalone app.
MODE = os.environ.get("MODE", "plugin")
# A checkout of https://github.com/wube/factorio-data (for real style/sprite names and mod-gui.lua)
FACTORIO_DATA = os.environ.get("FACTORIO_DATA", os.path.join(ROOT, "factorio-data"))

def load_names():
    st = open(os.path.join(FACTORIO_DATA, "core/prototypes/style.lua")).read()
    ut = open(os.path.join(FACTORIO_DATA, "core/prototypes/utility-sprites.lua")).read()
    return {"styles": sorted(set(re.findall(r"^    ([a-z0-9_]+) =", st, re.M))),
            "utility": sorted(set(re.findall(r"^    ([a-z0-9_]+) =", ut, re.M)))}
NAMES = load_names()

OC_PORT, OC_PW = 47011, "s3cret"
FLAVOR = os.environ.get("FLAVOR", "dev")
REL = FLAVOR == "release"
VAL = "Save button" if REL else "button"
PICKED = '[["Save button"]]' if REL else '{"choice": "button"}'
def reply_body(dec): return {"reply": dec} if REL else {"decision": dec}
def prompt_text(b): return (b.get("prompt") or {}).get("text") if REL else b.get("text")
BRIDGE_PORT, GAME_PORT = 47320, 47321

failures = 0
def check(cond, what):
    global failures
    print(("  PASS " if cond else "  FAIL ") + what)
    if not cond:
        failures += 1

# ---------------------------------------------------------------- Lua <-> JSON
def lua_to_py(L, v):
    if lupa_type(L, v) != "table":
        return v
    keys = list(v.keys())
    if not keys:
        return []  # Factorio-ish: an empty table has no way to say "object"
    if all(isinstance(k, (int, float)) for k in keys) and sorted(keys) == list(range(1, len(keys) + 1)):
        return [lua_to_py(L, v[i]) for i in range(1, len(keys) + 1)]
    return {str(k): lua_to_py(L, v[k]) for k in keys}

def lupa_type(L, v):
    return L.globals().type(v)

def py_to_lua(L, v):
    if isinstance(v, dict):
        t = L.table()
        for k, x in v.items():
            if x is not None:
                t[k] = py_to_lua(L, x)
        return t
    if isinstance(v, list):
        t = L.table()
        i = 1
        for x in v:
            t[i] = py_to_lua(L, x)
            i += 1
        return t
    return v

# ---------------------------------------------------------------- the "game"
class Game:
    def __init__(self, label, udp=True):
        self.label = label
        self.udp = udp
        self.L = lua52.LuaRuntime(unpack_returned_tuples=True)
        L = self.L
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(("127.0.0.1", GAME_PORT))
        self.sock.setblocking(False)
        self.sent = []
        self.printed = []
        self.sounds = []
        self.alerts = []
        self.handlers = {}
        self.nth = {}
        L.execute(f'package.path = "{MOD}/?.lua;{HERE}/?.lua;{FACTORIO_DATA}/core/lualib/?.lua;" .. package.path')
        L.execute('STUB = require("factorio_stub")')
        stub = L.globals().STUB
        for s in NAMES["styles"]:
            stub.known_styles[s] = True
        for s in NAMES["utility"]:
            stub.known_sprites["utility/" + s] = True
        # prototypes from data.lua -> known sprites / settings defaults
        protos = self.run_data_stage()
        for p in protos:
            if p["type"] == "sprite":
                stub.known_sprites[p["name"]] = True
        self.setting_defaults = {p["name"]: p["default_value"] for p in self.run_settings_stage()}

        g = L.globals()
        g.storage = L.table()
        events = ["on_tick", "on_udp_packet_received", "on_gui_click", "on_gui_checked_state_changed",
                  "on_gui_text_changed", "on_gui_confirmed", "on_gui_selection_state_changed",
                  "on_gui_selected_tab_changed", "on_gui_location_changed", "on_gui_closed", "on_lua_shortcut",
                  "on_player_created", "on_player_joined_game", "on_runtime_mod_setting_changed"]
        self.event_ids = {e: i + 1 for i, e in enumerate(events)}
        g.defines = py_to_lua(L, {"events": self.event_ids, "alert_type": {"custom": 99}})
        g.log = lambda *a: print("[lua log]", *a)

        game = self

        def on_event(name, fn):
            game.handlers[name] = fn
        def on_nth_tick(n, fn):
            game.nth[n] = fn
        script = L.table()
        script.on_event = lambda name, fn: on_event(name, fn)
        script.on_nth_tick = lambda n, fn: on_nth_tick(n, fn)
        script.on_init = lambda fn: setattr(game, "init_fn", fn)
        script.on_configuration_changed = lambda fn: setattr(game, "config_fn", fn)
        g.script = script

        helpers = L.table()
        def send_udp(port, data, for_player=None):
            if not game.udp:
                raise Exception("UDP is not enabled. Start the game with --enable-lua-udp.")
            if isinstance(data, str):
                data = data.encode("utf-8")
            game.sock.sendto(bytes(data), ("127.0.0.1", int(port)))
        def recv_udp(for_player=None):
            if not game.udp:
                raise Exception("UDP is not enabled. Start the game with --enable-lua-udp.")
            while True:
                try:
                    data, addr = game.sock.recvfrom(70000)
                except BlockingIOError:
                    break
                ev = L.table()
                ev.name = game.event_ids["on_udp_packet_received"]
                ev.tick = game.tick
                ev.payload = data.decode("utf-8", errors="surrogateescape")
                ev.source_port = addr[1]
                ev.player_index = 1
                game.handlers[game.event_ids["on_udp_packet_received"]](ev)
        helpers.send_udp = send_udp
        helpers.recv_udp = recv_udp
        helpers.table_to_json = lambda t: json.dumps(lua_to_py(L, t))
        helpers.json_to_table = lambda s: py_to_lua(L, json.loads(s))
        g.helpers = helpers

        g.settings = L.table()
        g.settings.get_player_settings = lambda p: py_to_lua(L, {k: {"value": v} for k, v in game.setting_defaults.items()})

        self.tick = 0
        self.player = L.eval("{}")
        pl = self.player
        pl.index = 1
        pl.name = "engineer"
        pl.gui = L.table()
        pl.gui.top = stub.root(pl, "top")
        pl.gui.left = stub.root(pl, "left")
        pl.gui.screen = stub.root(pl, "screen")
        pl.character = L.table()
        pl.display_resolution = py_to_lua(L, {"width": 1920, "height": 1080})
        pl.print = lambda msg, *a: game.printed.append(str(msg))
        pl.play_sound = lambda spec: game.sounds.append(spec.path)
        pl.add_custom_alert = lambda *a: game.alerts.append("add")
        pl.remove_alert = lambda *a: game.alerts.append("remove")
        pl.set_shortcut_toggled = lambda name, v: None
        # writable per-user settings, like LuaPlayer.mod_settings
        ms = L.eval("function(store) return setmetatable({}, {__newindex = function(_, k, v) store(k, v.value) end}) end")
        pl.mod_settings = ms(lambda k, v: game.setting_defaults.__setitem__(k, v))

        gm = L.table()
        gm.players = py_to_lua(L, {})
        gm.players[1] = pl
        gm.connected_players = L.table()
        gm.connected_players[1] = pl
        gm.get_player = lambda i: pl if i == 1 else None
        gm.is_multiplayer = lambda: False
        gm.surfaces = L.table()
        gm.surfaces[1] = py_to_lua(L, {"map_gen_settings": {"seed": 12345}})
        gm.tick = 0
        g.game = gm
        self.gm = gm

        # load control.lua like Factorio does
        L.execute(f'dofile("{MOD}/control.lua")')

    def run_data_stage(self):
        L = self.L
        L.execute('_protos = {}; data = { extend = function(self, list) for _, p in ipairs(list) do table.insert(_protos, p) end end }')
        L.execute(f'dofile("{MOD}/data.lua")')
        protos = lua_to_py(L, L.globals()._protos)
        for p in protos:
            if p["type"] in ("sprite",) or "icon" in p:
                for key in ("filename", "icon", "small_icon"):
                    if key in p:
                        f = p[key].replace("__opencode-hud__", MOD)
                        assert os.path.exists(f), f"missing graphic {f}"
        return protos

    def run_settings_stage(self):
        L = self.L
        L.execute('_protos = {}')
        L.execute(f'dofile("{MOD}/settings.lua")')
        return lua_to_py(L, L.globals()._protos)

    # ---- running
    def init(self):
        self.init_fn()

    def step(self, n=1):
        for _ in range(n):
            self.tick += 1
            self.gm.tick = self.tick
            ev = self.L.table()
            ev.tick = self.tick
            self.handlers[self.event_ids["on_tick"]](ev)
            for k, fn in self.nth.items():
                if self.tick % k == 0:
                    e = self.L.table(); e.tick = self.tick; e.nth_tick = k
                    fn(e)

    def run_for(self, seconds, until=None):
        end = time.time() + seconds
        while time.time() < end:
            self.step(4)
            if until and until():
                return True
            time.sleep(0.01)
        return until() if until else True

    # ---- GUI helpers
    def all_roots(self):
        g = self.player.gui
        return [g.top, g.left, g.screen]

    def find(self, pred):
        for r in self.all_roots():
            e = self.L.globals().STUB.find(r, pred)
            if e is not None:
                return e
        return None

    def find_tag(self, oc, **kw):
        def pred(e):
            t = e.tags
            if not t or t.oc != oc:
                return False
            return all(t[k] == v for k, v in kw.items())
        return self.find(pred)

    def find_caption(self, text):
        return self.find(lambda e: e.type in ("label", "button") and e.caption is not None and text in str(e.caption))

    def dump(self, root=None):
        return self.L.globals().STUB.dump(root or self.player.gui.screen)

    def fire(self, event, element=None, **fields):
        ev = self.L.table()
        ev.player_index = 1
        ev.tick = self.tick
        if element is not None:
            ev.element = element
        for k, v in fields.items():
            setattr(ev, k, v)
        self.handlers[self.event_ids[event] if event in self.event_ids else event](ev)

    def click(self, el):
        assert el is not None, "click on missing element"
        self.fire("on_gui_click", el)

    def close(self):
        self.sock.close()

# ---------------------------------------------------------------- processes
def start(cmd, log):
    return subprocess.Popen(cmd, stdout=open(log, "w"), stderr=subprocess.STDOUT)

def main():
    home = tempfile.mkdtemp(prefix="ocf-home-")
    proj = tempfile.mkdtemp(prefix="invoice-api-")
    os.makedirs(os.path.join(proj, ".git"))
    open(os.path.join(proj, ".git", "HEAD"), "w").write("ref: refs/heads/main\n")
    os.makedirs(os.path.join(proj, "src"))
    os.makedirs(os.path.join(proj, "tests"))

    mock = start(["node", f"{HERE}/mock-opencode.mjs", str(OC_PORT), OC_PW, FLAVOR], "/tmp/mock.log")
    time.sleep(0.6)
    if MODE == "plugin":
        os.environ["OPENCODE_FACTORIO_HOME"] = home
        json.dump({"bridge_udp_port": BRIDGE_PORT, "factorio_udp_port": GAME_PORT, "opencode": {}}, open(os.path.join(home, "config.json"), "w"))
        bridge_cmd = ["node", f"{HERE}/fake-opencode-host.mjs", PLUGIN, f"http://127.0.0.1:{OC_PORT}", OC_PW, "3"]
    else:
        bridge_cmd = ["node", BRIDGE, "--home", home, "--opencode-url", f"http://127.0.0.1:{OC_PORT}",
                      "--opencode-password", OC_PW, "--bridge-port", str(BRIDGE_PORT), "--factorio-port", str(GAME_PORT), "-v"]
    global BRIDGE_PROC
    bridge = BRIDGE_PROC = start(bridge_cmd, "/tmp/bridge.log")
    time.sleep(0.8)
    try:
        run(home, proj, bridge_cmd)
    finally:
        for p in (BRIDGE_PROC, mock):
            p.send_signal(signal.SIGTERM)
        time.sleep(0.3)
        print("\n--- bridge log (tail) ---")
        print("".join(open("/tmp/bridge.log").readlines()[-25:]))

BRIDGE_PROC = None
def bridge_pid_restart(bridge_cmd):
    global BRIDGE_PROC
    BRIDGE_PROC.send_signal(signal.SIGTERM)
    BRIDGE_PROC.wait(timeout=10)
    time.sleep(0.6)
    BRIDGE_PROC = start(bridge_cmd, "/tmp/bridge2.log")
    return BRIDGE_PROC

def run(home, proj, bridge_cmd):
    print("1. Game starts with the mod, bridge already running")
    g = Game("first")
    # override setting default port to our test port
    g.setting_defaults["opencode-bridge-port"] = BRIDGE_PORT
    g.init()
    btn = g.find(lambda e: e.name == "oc_toggle")
    check(btn is not None and btn.sprite == "opencode-icon-offline", "mod button exists, offline before contact")
    ok = g.run_for(5, lambda: g.find_caption("No sessions") is not None)
    check(ok, "chip says 'No sessions' once the bridge answers")
    check(g.find(lambda e: e.name == "oc_toggle").sprite == "opencode-icon-idle", "button switches to idle icon")

    print("2. Open the panel and start a session in a folder")
    g.fire("opencode-toggle")
    check(g.player.gui.screen.oc_main is not None, "Alt+O opens the panel")
    g.click(g.find_tag("new_session"))
    ns = g.player.gui.screen.oc_newsession
    check(ns is not None, "New session dialog opens")
    tf = g.find(lambda e: e.name == "oc_ns_dir")
    tf.text = proj
    g.fire("on_gui_text_changed", tf)
    g.click(g.find_tag("ns_browse"))
    ok = g.run_for(3, lambda: g.find_caption("src") is not None and g.find_caption("Git repo") is not None)
    check(ok, "Browse lists sub-folders and shows git branch")
    g.click(g.find_tag("ns_into", dir=proj.replace(os.path.expanduser("~"), "~") + "/src") or g.find_caption("src"))
    g.run_for(1.5, lambda: g.find_caption("No sub-folders") is not None)
    g.click(g.find_tag("ns_up"))
    g.run_for(1.5, lambda: g.find_caption("tests") is not None)
    g.click(g.find_tag("ns_start"))
    ok = g.run_for(4, lambda: g.find_caption("Type below to start") is not None)
    check(ok, "session created and shown in the chat")
    check(g.player.gui.screen.oc_newsession is None, "dialog closed")

    print("3. Send a prompt, approve the command from the toast")
    inp = g.find(lambda e: e.name == "oc_input")
    inp.text = "Invoices with mixed tax rates are a cent off. Fix it."
    g.fire("on_gui_text_changed", inp)
    g.click(g.find_tag("send"))
    ok = g.run_for(6, lambda: g.find_caption("opencode needs your input") is not None)
    check(ok, "permission toast appears")
    check(any("wants to" in p for p in g.printed), "chat line posted for the request")
    check("utility/new_objective" in g.sounds, "sound played")
    check("add" in g.alerts, "alert added")
    check(g.find(lambda e: e.name == "oc_toggle").number == 1, "button badge shows 1")
    check(g.find_caption("calcTotal() rounds each line") is not None, "streamed assistant text is in the transcript")
    before = g.L.eval("__scroll_calls or 0")
    g.run_for(1.5)
    check(g.L.eval("__scroll_calls or 0") > before, "transcript scrolls to the bottom after an update (deferred)")
    g.click(g.find_tag("perm", decision="once"))
    ok = g.run_for(6, lambda: g.find_caption("finished") is not None)
    check(ok, "'finished' toast after approval")
    check(g.find_caption("opencode needs your input") is None, "permission toast gone")
    check(g.find_caption("All 13 tests pass.") is not None, "final text shown")

    print("4. Console tab + pin")
    g.click(g.find_tag("pin_console")) if False else None
    pin = g.find_tag("pin_console")
    pin.state = True
    g.fire("on_gui_checked_state_changed", pin)
    g.run_for(1.5)
    con = g.player.gui.screen.oc_console
    check(con is not None, "pinned console window exists")
    check(g.find(lambda e: e.type == "label" and e.caption and "13 passed" in str(e.caption)) is not None, "console shows tool output")

    print("5. A question (form)")
    inp.text = "ask me something"
    g.click(g.find_tag("send"))
    ok = g.run_for(6, lambda: g.find_tag("open_dialog") is not None)
    check(ok, "question toast with Answer button")
    g.click(g.find_tag("open_dialog"))
    check(g.player.gui.screen.oc_dialog is not None, "question dialog opens")
    rb = g.find_tag("form_radio", value=VAL)
    rb.state = True
    g.fire("on_gui_checked_state_changed", rb)
    g.click(g.find_tag("form_submit"))
    plain = PICKED.replace("[", "(").replace("]", ")")  # the mod escapes rich-text brackets
    ok = g.run_for(6, lambda: g.find_caption("You picked " + plain) is not None or g.find_caption("You picked " + plain.replace(" ", "")) is not None)
    check(ok, "answer reached opencode: " + PICKED)

    print("5b. Big message (chunked both ways) + deny with hotkey + Stop")
    big = "x" * 15000 + " end-marker"
    inp.text = big
    g.click(g.find_tag("send"))
    ok = g.run_for(6, lambda: g.find_caption("opencode needs your input") is not None)
    check(ok, "big prompt went through (permission asked again)")
    g.fire("opencode-deny")
    ok = g.run_for(6, lambda: g.find_caption("opencode needs your input") is None and g.find(lambda e: e.type == "label" and e.caption and "User denied" in str(e.caption)) is not None)
    check(ok, "Alt+Shift+N denied it (console shows the denial)")
    g.click(g.find_tag("abort"))
    g.run_for(1.5)
    import urllib.request as _u
    _reqs = json.load(_u.urlopen(f"http://127.0.0.1:{OC_PORT}/__log"))
    check(any(r["path"].endswith("/prompt") and (prompt_text(r["body"]) or "").endswith("end-marker") and len(prompt_text(r["body"])) > 15000 for r in _reqs), "15 KB prompt arrived whole at opencode")
    check(any(r["path"].endswith("/reply") and r["body"] == reply_body("reject") for r in _reqs), "deny sent " + json.dumps(reply_body("reject")))
    check(any(r["path"].endswith("/interrupt") for r in _reqs), "Stop called /interrupt")

    print("6. Draft + layout are saved by the bridge, not the save")
    inp.text = "half-typed thought"
    g.fire("on_gui_text_changed", inp)
    g.fire("on_gui_confirmed", inp, shift=True)  # Shift+Enter: newline in the box, no send
    g.run_for(2)
    st = json.load(open(os.path.join(home, "state.json")))
    check(len(st["sessions"]) == 1 and st["ui"]["panel_open"] is True and st["ui"]["console_pinned"] is True, "state.json has session, open panel, pinned console")
    check(list(st["drafts"].values()) == ["half-typed thought"], "state.json has the unsent draft")
    check(st["recent"] and st["recent"][0].endswith(os.path.basename(proj)), "folder is in recent list")
    g.close()

    print("7. Load a *different* save (fresh storage) — everything comes back")
    time.sleep(6.5)  # game was closed for a while
    g2 = Game("second")
    g2.setting_defaults["opencode-bridge-port"] = BRIDGE_PORT
    g2.init()
    ok = g2.run_for(6, lambda: g2.find_caption("Picked up where you left off") is not None)
    check(ok, "welcome-back toast")
    check(g2.player.gui.screen.oc_main is not None, "panel re-opened because it was open before")
    check(g2.player.gui.screen.oc_console is not None, "pinned console restored")
    inp2 = g2.find(lambda e: e.name == "oc_input")
    check(inp2 is not None and inp2.text == "half-typed thought", "unsent draft restored into the input box")
    check(g2.find_caption("All 13 tests pass.") is not None, "chat history restored")
    check(any("restored 1 session" in p for p in g2.printed), "chat line: restored 1 session")
    # Shift+Enter must not send; plain Enter sends the restored draft
    n_before = len(json.load(_u.urlopen(f"http://127.0.0.1:{OC_PORT}/__log")))
    g2.fire("on_gui_confirmed", inp2, shift=True)
    g2.run_for(2)
    n_after = len(json.load(_u.urlopen(f"http://127.0.0.1:{OC_PORT}/__log")))
    check(n_after == n_before, "Shift+Enter does not send")
    g2.fire("on_gui_confirmed", inp2)
    ok = g2.run_for(6, lambda: len(json.load(_u.urlopen(f"http://127.0.0.1:{OC_PORT}/__log"))) > n_after)
    check(ok, "Enter sends the message")
    g2.close()

    print("8. Restart the bridge itself — state.json carries over")
    proc = bridge_pid_restart(bridge_cmd)
    time.sleep(1.0)
    g3 = Game("third")
    g3.setting_defaults["opencode-bridge-port"] = BRIDGE_PORT
    g3.init()
    ok = g3.run_for(6, lambda: g3.find_caption("Picked up where you left off") is not None)
    check(ok, "sessions come back after a bridge restart")
    g3.close()
    proc.send_signal(signal.SIGTERM)
    proc.wait(timeout=10)

    print("9. Bridge goes away -> HUD shows offline and drops the cached copy")
    g4 = Game("fourth")
    g4.setting_defaults["opencode-bridge-port"] = BRIDGE_PORT
    g4.init()
    g4.run_for(2)
    check(g4.find(lambda e: e.name == "oc_toggle").sprite == "opencode-icon-offline", "offline icon with no bridge")
    check(g4.find_caption("opencode not connected") is not None, "chip explains opencode isn't connected")
    ok = g4.run_for(4, lambda: g4.player.gui.screen.oc_setup is not None)
    check(ok, "setup window opens by itself when nothing answers")
    check(g4.find_caption("Not found") is not None, "setup: step 2 says the companion app was not found")
    check(g4.find_caption("Not confirmed yet") is not None, "setup: step 3 is honest that UDP isn't confirmed")
    g4.click(g4.find_tag("setup_close"))
    g4.fire("opencode-toggle")
    check(g4.player.gui.screen.oc_setup is not None and g4.player.gui.screen.oc_main is None, "Alt+O opens setup (not an empty panel) while not set up")
    g4.click(g4.find_tag("setup_hide"))
    check(g4.setting_defaults["opencode-setup-hidden"] is True, "Don't show again stores the hidden setting")
    g4.close()

    print("10. Factorio started without --enable-lua-udp")
    g5 = Game("noudp", udp=False)
    g5.setting_defaults["opencode-bridge-port"] = BRIDGE_PORT
    g5.init()
    ok = g5.run_for(4, lambda: g5.player.gui.screen.oc_setup is not None)
    check(ok, "setup window opens")
    check(g5.find_caption("Off") is not None, "setup: step 3 says the launch option is Off")
    check(g5.find_caption("Checked once step 3 is done") is not None, "setup: step 2 waits for step 3")
    check(g5.find_caption("Setup needed") is not None, "chip says setup needed")
    g5.close()

    print("11. Companion running but opencode not installed")
    home2 = tempfile.mkdtemp(prefix="ocf-noopencode-")
    nb = start(["node", BRIDGE, "--home", home2, "--opencode-command", "definitely-not-opencode-xyz", "--bridge-port", str(BRIDGE_PORT), "--factorio-port", str(GAME_PORT)], "/tmp/bridge3.log")
    time.sleep(1.0)
    g6 = Game("noopencode")
    g6.setting_defaults["opencode-bridge-port"] = BRIDGE_PORT
    g6.init()
    ok = g6.run_for(6, lambda: g6.player.gui.screen.oc_setup is not None)
    check(ok, "friendly setup window opens by itself")
    check(g6.find_caption("Not installed") is not None, "setup: step 1 says opencode is not installed")
    check(g6.find(lambda e: e.type == "textfield" and e.text == "npm install -g opencode-ai") is not None, "setup shows the install command to copy")
    check(g6.find(lambda e: e.type == "textfield" and e.text == "opencode plugin add opencode-factorio") is not None, "setup shows the plugin install command")
    check(g6.find_caption("Connected") is not None, "setup: step 2 shows the companion app is connected")
    check(g6.find_caption("opencode isn't installed") is not None, "chip says opencode isn't installed")
    g6.close()
    nb.send_signal(signal.SIGTERM)

    # requests the mock saw
    import urllib.request
    reqs = json.load(urllib.request.urlopen(f"http://127.0.0.1:{OC_PORT}/__log"))
    replies = [r for r in reqs if r["path"].endswith("/reply")]
    check(any(r["body"] == reply_body("once") for r in replies), "permission reply body was " + json.dumps(reply_body("once")))
    want = {"answers": [["Save button"]]} if REL else {"answer": {"choice": "button"}}
    check(any(r["body"] == want for r in replies), "question reply body was " + json.dumps(want))
    created = [r for r in reqs if r["path"] == "/api/session" and r["method"] == "POST"]
    check(created and created[0]["body"]["location"]["directory"] == proj, "session created with location.directory = project folder")

    print(f"\n[{MODE}/{FLAVOR}] {'ALL CHECKS PASSED' if failures == 0 else str(failures) + ' CHECK(S) FAILED'}")

if __name__ == "__main__":
    main()
    sys.exit(1 if failures else 0)
