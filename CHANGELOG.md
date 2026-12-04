# Changelog

## 1.0.0 — 2026-12-04

First public release.

- Animated popup for the `Stop` ("Claude is done") and `Notification` ("Claude needs you") hooks.
- Clawd, drawn from the Claude Code terminal logo: drops in, walks, jumps with sparkles, waves; a pixel "!" bubble when Claude needs you.
- Click to jump back to the session's window (Windows Terminal, classic console, VS Code).
- Hover keeps the popup open; a newer popup replaces an older one.
- Four themes, optional background picture, English and Vietnamese, settings in `~/.claude/clawd-popup.json`.
- About 1 s from hook to popup: parent processes via the kernel instead of WMI, Win32 helpers cached in a DLL.
- `-Preview` and `-Record` modes for screenshots and demo GIFs.
