# opencode-factorio

Connects the **opencode HUD** Factorio mod to [opencode](https://opencode.ai), so you can
work on your own projects with opencode from inside Factorio. Needs opencode 2.x.

## As an opencode plugin (recommended)

```
opencode plugin add opencode-factorio
```

Then keep opencode open while you play. Factorio must be started with the launch option
`--enable-lua-udp 34321`. The mod's setup window walks you through everything.

## As a standalone app

```
npx opencode-factorio
```

This starts `opencode serve` for you. It needs Node.js 18+. Run `npx opencode-factorio --help` for options.

State (sessions, folders, drafts, layout) lives in `~/.config/opencode-factorio/`
(`%APPDATA%\opencode-factorio\` on Windows), not in your Factorio saves.
