<div align="center">

# clawd-popup

**Know the moment Claude Code is done — or needs you.**

A small animated popup above your taskbar, with Clawd walking along the top.<br>
Click it and you're back in the terminal that's running the session.

<img src="assets/demo-done.gif" width="600" alt="Popup saying 'Claude is done · my-app · 20:15' while the pixel mascot Clawd drops in, walks left, jumps with sparkles and walks back">

<img src="assets/demo-waiting.gif" width="600" alt="Popup saying 'Claude needs you' while Clawd hops and waves under a pixel exclamation bubble">

![Windows 10/11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4?logo=windows&logoColor=white)
![Claude Code plugin](https://img.shields.io/badge/Claude%20Code-plugin-D97757)
![No dependencies](https://img.shields.io/badge/dependencies-none-2ea44f)
![License: MIT](https://img.shields.io/badge/license-MIT-blue)

[Tiếng Việt](README.vi.md)

</div>

---

You hand Claude Code a long task, switch to the browser, and forget about it. Or worse: it stopped two minutes in to ask for a permission and has been waiting ever since.

`clawd-popup` fixes that with a popup you actually notice:

- **Claude is done** — Clawd drops in, walks across, does a happy jump with sparkles, walks back and waves.
- **Claude needs you** (permission prompts, questions) — a different color and a pixel **!** bubble, so you can tell them apart from across the room.
- **Click to jump back** to the Windows Terminal window running that session (VS Code and classic consoles work too).
- **Hover to keep it open.** A newer popup politely replaces an older one instead of stacking.
- **Smooth.** Animations are driven by the screen's own refresh (~60 fps); Clawd snaps to whole pixels so the art stays crisp.
- **Zero dependencies.** One PowerShell script using what Windows already ships (WPF). No Node, no Python, no installer, no network calls.
- **Zero tokens.** It is hooks only: nothing is added to Claude's context, so it costs nothing per session.

## Install

In Claude Code:

```
/plugin marketplace add KenPTNK/clawd-popup
/plugin install clawd-popup@clawd-popup
```

Restart Claude Code. The next time Claude finishes a reply, the popup appears.

> **Already have a notification hook?** Remove it from `~/.claude/settings.json`, or you'll get two alerts.

<details>
<summary><b>Manual install (without the plugin system)</b></summary>

1. Save [`scripts/clawd-popup.ps1`](scripts/clawd-popup.ps1) as `%USERPROFILE%\.claude\hooks\clawd-popup.ps1`.
2. Add this to `%USERPROFILE%\.claude\settings.json` (merge with any `hooks` you already have):

```json
{
  "hooks": {
    "Stop": [{ "hooks": [{ "type": "command", "async": true, "timeout": 15,
      "command": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"$HOME/.claude/hooks/clawd-popup.ps1\" -Event Stop" }] }],
    "Notification": [{ "hooks": [{ "type": "command", "async": true, "timeout": 15,
      "command": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"$HOME/.claude/hooks/clawd-popup.ps1\" -Event Notification" }] }]
  }
}
```

</details>

### Try it right away

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\clawd-popup.ps1 -Event Stop
powershell -ExecutionPolicy Bypass -File .\scripts\clawd-popup.ps1 -Event Notification
```

## Configure

Create `%USERPROFILE%\.claude\clawd-popup.json` (any key is optional — see [`clawd-popup.example.json`](clawd-popup.example.json)). It lives outside the plugin, so updates never overwrite it.

| Key | Default | What it does |
|---|---|---|
| `theme` | `"light"` | `light`, `paper`, `dark` or `navy` |
| `seconds` | `7.5` | How long the popup stays (hovering keeps it open longer) |
| `mascot` | `true` | `false` hides Clawd and keeps just the card |
| `sound` | `true` | Plays the Windows notification sound |
| `lang` | auto | `en` or `vi`; by default follows your Windows display language |
| `background` | none | Path to a picture for the card. Or drop `clawd-popup-bg.jpg` into `%USERPROFILE%\.claude\` |
| `pill` | `0.78` | Opacity of the frosted label over a background picture |
| `border` | `2` | Border thickness in pixels |

**Background pictures:** the card is about 3.5 : 1, so pick a wide image (2560×1080 is ideal) whose interesting part sits in the middle band. Calm images (sky, water, gradients) read best.

## How it works

1. Claude Code runs the plugin's `Stop` / `Notification` hooks (asynchronously, so Claude is never slowed down).
2. The hook starts `scripts/clawd-popup.ps1`, which reads the hook's JSON for the project folder name.
3. It walks up the process tree to `claude.exe` (via the kernel, not WMI: ~1 s faster) and attaches to its console to find the exact terminal window to bring back on click.
4. A borderless, transparent, always-on-top WPF window draws the card. Clawd is 30-odd pixel rectangles redrawn every frame from a pure function of time, built from the Claude Code terminal logo `▐▛███▜▌`.

Nothing leaves your machine. The script reads the hook input and writes a short log to `%TEMP%\clawd-popup.log`.

## Troubleshooting

| Problem | Fix |
|---|---|
| No popup at all | Open `%TEMP%\clawd-popup.log`. No new lines means the hook didn't run: check `/hooks` in Claude Code and restart it. |
| Popup appears but no sound | Windows "Focus" / Do Not Disturb mutes it, or `"sound": false` is set. |
| Clicking brings the wrong tab forward | Windows Terminal doesn't let other apps pick a tab, so the right *window* comes forward. One session per window always lands exactly. |
| It feels choppy | The log's `fps=` value shows how smooth each popup was. Heavy CPU load or a 30 Hz remote desktop session will lower it. |
| Not on Windows | Windows only for now (it uses WPF). PRs for macOS/Linux are welcome. |

## Uninstall

```
/plugin uninstall clawd-popup@clawd-popup
```

Optional cleanup: `%USERPROFILE%\.claude\clawd-popup.json`, `%LOCALAPPDATA%\clawd-popup\`.

## Contributing

Issues and PRs are welcome. Ideas: more Clawd moves, multi-monitor placement, macOS/Linux ports.

To record the demo GIFs after a change, render frames offscreen and encode them with ffmpeg:

```powershell
powershell -File .\scripts\clawd-popup.ps1 -Event Stop -Record .\frames
ffmpeg -framerate 30 -i frames\f%04d.png -vf "scale=600:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4" assets\demo-done.gif
```

## Credits

Clawd is the Claude Code mascot by Anthropic, drawn here from the logo Claude Code prints in your terminal. This is an unofficial fan project, not affiliated with or endorsed by Anthropic.

MIT © KenPTNK
