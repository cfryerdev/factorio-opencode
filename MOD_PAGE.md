# opencode HUD — mod page description

Paste into the description field on mods.factorio.com (Markdown is supported).
Upload the images from `screenshots/` as gallery images; the references below
match their filenames.

---

Work on your own projects with [opencode](https://opencode.ai) without leaving Factorio.
Chat with your sessions, approve commands, answer opencode's questions and watch the
console from an in-game panel. You also get notified the moment opencode needs you.

The work happens in **your real project folders**. It has nothing to do with Factorio.
The game is just where you happen to be sitting.

## Setup (three steps, one time)

A Factorio mod can't install or start programs, so two things live outside the game:
opencode itself, and a small **opencode plugin** that lets the game talk to it.
**The mod walks you through this in game.** Until everything is connected, the opencode
button opens a *Set up opencode* window that ticks each step off as it detects it, with
every command ready to copy:

1. **Install opencode** and sign in to your AI provider once:
   ```
   npm install -g opencode-ai
   opencode auth login
   ```
2. **Add the Factorio plugin** to opencode, once:
   ```
   opencode plugin add opencode-factorio
   ```
   Then open opencode as usual (in one of your project folders) and keep it open while
   you play. The game finds it by itself.
3. **Add a launch option to Factorio**, then restart the game:
   ```
   --enable-lua-udp 34321
   ```
   Steam: right-click Factorio → Properties → Launch options.

Then press **Alt+O** → **+ New session** → pick a project folder → type.

## What you get

- **Mod button** (top left) with a live icon: idle / working / needs input / done / error / offline.
- **Status chip**: current session, what it's doing right now, pending-request count.
- **Notifications** for permission requests, questions and finished tasks; sound and alert icon when opencode needs you.
- **Chat panel** (Alt+O): sessions with model and agent pickers, streamed replies, tool calls, inline approval cards, console tab, pinable console.
- **New session** dialog: browse any folder on your disk, see the opencode sessions already in it, open them with their history.
- **Your sessions survive load games** — state lives in the plugin, not the save.

## Requirements

- Factorio **2.1**
- **opencode 2.x** with a model provider logged in
- Node.js 18+ only if you prefer the standalone app (`npx opencode-factorio`) over the plugin

## How it works

```
Factorio (opencode HUD mod)  ⇄  UDP on 127.0.0.1  ⇄  opencode-factorio plugin, inside opencode
```

Everything stays on your own PC. The plugin only talks to opencode's local API; the mod
only talks to the plugin's localhost UDP port.

## Limitations

- Built for single player or a game you host yourself; untested in multiplayer.
- The chat is plain text (no Markdown) and shows the last 60 items of a session.
- The `>_` icon is a placeholder drawn for this mod, not opencode's official logo.
