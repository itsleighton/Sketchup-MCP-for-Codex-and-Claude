"""`layout-mcp register` / `layout-mcp unregister`: add or remove the LayOut connector in
Claude Desktop, Claude Code, and Codex configs. Each file is backed up before it changes,
and an app whose config file doesn't exist is skipped."""

from __future__ import annotations

import json
import os
import re
import shutil
import sys
import time

NAME = "layout"


def _exe() -> str:
    found = shutil.which("layout-mcp")
    if found:
        return os.path.abspath(found)
    return os.path.join(os.environ.get("USERPROFILE", ""), ".local", "bin", "layout-mcp.exe")


def _backup(path: str) -> None:
    shutil.copy2(path, f"{path}.backup-{time.strftime('%Y%m%d-%H%M%S')}")


def _json(path: str, entry: dict | None) -> str:
    if not os.path.exists(path):
        return f"skipped (not found): {path}"
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    servers = data.setdefault("mcpServers", {})
    if entry is None:
        if NAME not in servers:
            return f"not registered: {path}"
        _backup(path)
        del servers[NAME]
    else:
        _backup(path)
        servers[NAME] = entry
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    return f"{'removed from' if entry is None else 'registered in'} {path}"


def _codex(path: str, exe: str | None) -> str:
    if not os.path.exists(path):
        return f"skipped (not found): {path}"
    with open(path, encoding="utf-8") as f:
        text = f.read()
    # drop any existing [mcp_servers.layout] and [mcp_servers.layout.*] tables
    pattern = re.compile(r"(?ms)^\[mcp_servers\.layout(?:\.[^\]]*)?\]\n.*?(?=^\[|\Z)")
    cleaned = pattern.sub("", text).rstrip("\n") + "\n"
    if exe is None and cleaned == text:
        return f"not registered: {path}"
    if exe is not None:
        cleaned += (
            "\n[mcp_servers.layout]\n"
            f"command = '{exe}'\n"
            "startup_timeout_sec = 30\n"
            "tool_timeout_sec = 300\n"
            "\n"
            "# layout_run_ruby runs arbitrary Ruby in SketchUp, so keep it behind a prompt.\n"
            "[mcp_servers.layout.tools.layout_run_ruby]\n"
            'approval_mode = "approve"\n'
        )
    _backup(path)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(cleaned)
    return f"{'removed from' if exe is None else 'registered in'} {path}"


def run(remove: bool = False) -> None:
    home = os.environ.get("USERPROFILE") or os.path.expanduser("~")
    appdata = os.environ.get("APPDATA", os.path.join(home, "AppData", "Roaming"))
    exe = _exe()
    if not remove and not os.path.exists(exe):
        sys.exit(f"Can't find layout-mcp.exe (looked at {exe}). Install it with uv first.")
    print(_json(os.path.join(appdata, "Claude", "claude_desktop_config.json"),
                None if remove else {"command": exe, "args": []}))
    print(_json(os.path.join(home, ".claude.json"),
                None if remove else {"type": "stdio", "command": exe, "args": [], "env": {}}))
    print(_codex(os.path.join(home, ".codex", "config.toml"), None if remove else exe))
    print("Restart Claude and Codex (tray > Quit, then reopen) to load the change.")
