# opencode HUD for Factorio

Work on your own projects with [opencode](https://opencode.ai) without leaving Factorio.
Chat with your sessions, approve commands, answer opencode's questions and watch the
console from an in-game panel. You also get notified the moment opencode needs you.

The work happens in **your real project folders**. It has nothing to do with Factorio.
The game is just where you happen to be sitting.

![HUD while opencode waits for you](screenshots/01-hud-needs-input.jpg)

> **About the screenshots:** they are design renders of the HUD laid over a real game
> screenshot. The mod builds its windows with Factorio's own GUI styles, so the real
> thing looks like a native Factorio window. Layout and controls match; details such as
> exact colours and spacing differ.

| | |
|---|---|
| ![Panel](screenshots/02-panel.jpg) | ![Permission and question](screenshots/03-permission-and-question.jpg) |
| **Panel**: sessions, chat, tool calls, inline approval | **Dialogs**: allow a command, answer a question |
| ![Pinned console](screenshots/04-pinned-console-and-done.jpg) | ![Folder picker](screenshots/05-new-session-folder-picker.jpg) |
| **Pinned console** + "task finished" notification | **New session**: pick any folder on your disk |
| ![Welcome back](screenshots/06-welcome-back.jpg) | ![Icons](screenshots/07-icon-states.jpg) |
| **Load any save**: your sessions come back | **Icon states** |

---

## For players: setup

A Factorio mod can't install or start programs, so two things live outside the game:
opencode itself, and a small **opencode plugin** that lets the game talk to it.
**The mod walks you through this.** Until everything is connected, the opencode button
opens a *Set up opencode* window. That window lists these steps, ticks each one off as
it detects it, and has every command ready to copy:

1. **Install opencode** and sign in to your AI provider once:
   ```
   npm install -g opencode-ai
   opencode auth login
   ```
   (Other ways to install: see opencode.ai.)
2. **Add the Factorio plugin** to opencode, once:
   ```
   opencode plugin add opencode-factorio
   ```
   Then open opencode as usual (`opencode` in one of your project folders) and keep it
   open while you play. The game finds it by itself.
3. **Add a launch option to Factorio**, then restart the game:
   ```
   --enable-lua-udp 34321
   ```
   Steam: right-click Factorio → Properties → Launch options. This only lets the game
   talk to programs on your own PC.

Then press **Alt+O** → **+ New session** → pick a project folder → type.

**Don't want the plugin?** Run the standalone app instead and leave it open:
`npx opencode-factorio` (needs Node.js 18+). It starts opencode for you.

## What you get

- **Mod button** (top left) with a live icon: idle / working / needs input / done / error / offline.
  The number on it is how many requests are waiting for you.
- **Status chip** next to it: current session, what it's doing right now.
- **Notifications** stacked under the chip:
  - permission requests (`Deny` / `Details` / `Always` / `Allow once`)
  - questions (`Answer`)
  - task finished / task failed
  - "Picked up where you left off" after a load
- **Native alert icon** next to the game's own alerts, and a sound when opencode needs you.
- **Chat log lines** (`[opencode] …`) so you have a history in the game's console.
- **Panel** (Alt+O, the shortcut-bar button, or the mod button):
  - session list with status dots and unread counts
  - chat with streamed replies and tool calls, plus inline approval cards
  - message box with build / plan agent switch; Stop button while it works
  - folder button in the title bar starts a new session in another folder
  - **Console** tab, and a "Pin console over the game" checkbox
- **New session** dialog: type a path or browse your disk, recent folders, "Make this my default folder".
- **Setup window** whenever something is missing (opencode not installed, plugin not
  running, launch option off), with live checks. "Don't show again" is remembered.
- **Hotkeys** (rebindable under Settings → Controls):
  - `Alt+O`: toggle the panel
  - `Alt+Shift+Y`: allow the oldest pending request once (opens the dialog for a question)
  - `Alt+Shift+N`: deny the oldest pending request

## How it works

```
Factorio + opencode HUD mod  ⇄  UDP on 127.0.0.1  ⇄  opencode-factorio plugin, inside opencode
```

Factorio 2.x lets mods send and receive UDP packets on localhost only when the game is
started with `--enable-lua-udp <port>`. The plugin runs inside opencode. It listens on a
localhost UDP port and uses opencode's own API client to follow all sessions, reply to
approvals and questions, and start sessions in any folder.

opencode loads one copy of a plugin per project folder, and you may have opencode open
in several terminals. Only one copy talks to the game; if that opencode closes, another
one takes over within about 15 seconds.

The plugin also **owns your state**: tracked sessions, their folders, unsent drafts,
recent folders and the panel layout. It keeps them in its own `state.json`, never in the
save file. Load any save (or start a new map) and the same sessions come back.

## Requirements

- **Factorio 2.1**
- **opencode 2.x**, logged in to a model provider. The plugin uses opencode 2.x's
  plugin format; older 1.x releases can't load it (run `npm install -g opencode-ai`
  to update).
- Node.js 18+ only if you use the standalone app instead of the plugin.

## Settings

**In game** (Settings → Mod settings → Per player):

| Setting | Default | |
|---|---|---|
| Plugin UDP port | 34320 | must match `bridge_udp_port` in `config.json` |
| Show status chip | on | |
| Notification time | 12 s | finished/info notifications; requests stay until answered |
| Play sounds | on | |
| Post updates in the chat log | on | |
| Show alert icon | on | needs a character (not in remote view) |
| Open the dialog automatically | off | otherwise click *Details* / *Answer* |
| Pause while a dialog waits | off | single player only, with auto-open |

**Plugin / standalone app** (`config.json`, created on first run):

```json
{
  "bridge_udp_port": 34320,
  "factorio_udp_port": 34321,
  "opencode": { "url": null, "password": null, "command": "opencode" }
}
```

- `factorio_udp_port` must match the number after `--enable-lua-udp`.
- `opencode.*` only matters for the standalone app (connect to an existing server, or the
  command it starts). The standalone app also takes `--opencode-url`,
  `--opencode-password`, `--factorio-port`, `--bridge-port`, `--home` and `-v`.

**Where the plugin keeps its files:**

| OS | folder |
|---|---|
| Windows | `%APPDATA%\opencode-factorio\` |
| macOS / Linux | `~/.config/opencode-factorio/` |

In that folder:

- `config.json`: settings
- `state.json`: your sessions, folders, drafts and layout
- `plugin.log`: the plugin's log; it never prints into the opencode window

Override the location with `OPENCODE_FACTORIO_HOME`.

## Saved state: what lives where

| What | Where |
|---|---|
| Sessions you have open, their folders, unread counts, active session | plugin `state.json` |
| Unsent drafts, panel open/position, tab, pinned console | plugin `state.json` |
| Recent folders, default folder | plugin `state.json` |
| Full transcripts, tool calls, file changes | opencode's own session store |
| The save file | nothing about your work (see the note below) |

The mod pings the plugin every 2 seconds. When the plugin sees a new game (first ping, a
different map, or the game was gone for more than 6 seconds), it sends everything back.
The mod reopens the panel and console where they were, refills your draft, and shows
"Picked up where you left off".

> **Note:** while connected, the mod keeps a display copy of what the plugin sent, in
> Factorio's mod storage (that is how Factorio GUIs work). It is wiped as soon as the
> connection drops and replaced on every connect. It is never read back as a source.

## Troubleshooting

Click the opencode button: the setup window shows what's missing. The status chip says:

| Chip says | Fix |
|---|---|
| **Setup needed** | Usually the launch option is missing. Add it and restart Factorio. |
| **opencode not connected** | Open opencode (with the plugin installed) on this PC. If it is open, check the launch option, and that the mod setting "Plugin UDP port" matches `config.json`. |
| **opencode isn't installed** | Standalone app only: `npm install -g opencode-ai`, then restart the app. |
| **opencode not reachable** | The standalone app can't start opencode. Run it with `-v` to see why. |
| A session shows **Error: … model call failed** | opencode couldn't reach your model provider: run `opencode auth login` again, or check your network. |
| **Session gone** | The session was deleted in opencode. Start a new one in the same folder. |

## Publishing checklist

1. **Plugin + standalone app:** `cd bridge && npm publish`. The name `opencode-factorio`
   was free on npm when this was built. The mod's setup window tells players to run
   `opencode plugin add opencode-factorio`, so publish this first.
2. **Mod:** zip `src-mod/` as `opencode-hud_<version>.zip` and upload it on
   mods.factorio.com. Put the three setup
   steps at the top of the mod page as well.

## Limitations

- **Not yet tested in the real game beyond a first launch.** The code is tested in a
  simulated Factorio runtime (see `tests/`), and the plugin against the real opencode
  2.4.6. If a GUI style or property is off, Factorio names it in the error.
- **How the plugin reaches opencode changed in 2.x.** Plugins no longer get an SDK
  client, so the plugin starts a small helper `opencode serve` process of its own and
  talks to it over the local API (sessions are shared through opencode's own storage).
  If a later opencode hands plugins a client again, the plugin will pick it up
  automatically.
- The plugin only runs while opencode is open, so keep a terminal with opencode open
  while you play.
- **Multiplayer:** built for single player or a game you host yourself; untested in multiplayer.
- The chat is plain text (no Markdown), and shows the last 60 items of a session. Older
  history stays in opencode.
- No diff viewer or file attachments yet. The opencode window you have open shares the
  same sessions, so use it for those.
- The `>_` icon is a placeholder drawn for this mod, not opencode's official logo.

## Tests

```bash
pip install lupa
git clone --depth 1 https://github.com/wube/factorio-data   # real style/sprite names + mod-gui.lua
export FACTORIO_DATA=./factorio-data
MODE=plugin FLAVOR=release python3 tests/harness.py   # plugin, opencode 1.x API
MODE=cli    FLAVOR=dev     python3 tests/harness.py   # standalone app, newer v2 API
python3 tests/live_plugin_test.py                     # real opencode on PATH, plugin registered as a
                                                      # local plugin (deploy_local.sh)
```

The harness runs the real mod code (Lua 5.2 via `lupa`) in a strict stand-in for
Factorio's GUI API, wired over real UDP to the real plugin or app, talking to a mock
opencode server. It covers:

- setup-window states
- sessions, streaming replies
- approvals, questions
- large messages, Stop
- drafts and layout surviving a different save
- restarts and offline handling

## License

MIT. See `LICENSE`.
