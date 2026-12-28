#!/usr/bin/env python3
"""Flick for Linux.

The Linux build deliberately has a small dependency surface.  Tk provides the
window, Claude provides the language lane when it is installed, and the desktop
adapter uses the utilities already present on the user's session.  The app is a
normal window, with the same quiet pill treatment as the Mac and Windows builds.
"""

from __future__ import annotations

import argparse
import json
import os
import queue
import re
import shutil
import subprocess
import threading
import time
import tkinter as tk
from dataclasses import dataclass
from pathlib import Path
from tkinter import ttk
from typing import Any, Callable


VERSION = "1.0.0"
BG = "#0b1220"
PANEL = "#131e35"
PANEL_2 = "#1b2b4b"
TEXT = "#f4f7ff"
MUTED = "#a9b8d5"
ACCENT = "#5edcff"
ACCENT_2 = "#72a9ff"
GOOD = "#63e6be"
BAD = "#ff7b9a"


class BackendUnavailable(RuntimeError):
    """The session has no safe utility for the requested desktop action."""


def command(*names: str) -> str | None:
    for name in names:
        path = shutil.which(name)
        if path:
            return path
    return None


@dataclass(frozen=True)
class ActionResult:
    ok: bool
    text: str


class DesktopAdapter:
    """Small, explicit desktop surface for X11 and Wayland sessions."""

    def __init__(self, runner: Callable[..., subprocess.CompletedProcess] | None = None) -> None:
        self.runner = runner or subprocess.run
        self.xdotool = command("xdotool")
        self.wtype = command("wtype")
        self.wmctrl = command("wmctrl")
        self.swaymsg = command("swaymsg")
        self.screenshotter = command("gnome-screenshot", "grim", "scrot", "maim", "import")

    @property
    def tools(self) -> list[str]:
        return [x for x in (self.xdotool, self.wtype, self.wmctrl, self.swaymsg, self.screenshotter) if x]

    def snapshot(self) -> dict[str, Any]:
        windows: list[str] = []
        active = ""
        if self.wmctrl:
            listed = self.runner([self.wmctrl, "-l"], capture_output=True, text=True, check=False)
            windows = [line.strip() for line in listed.stdout.splitlines() if line.strip()]
        if not active and self.xdotool:
            got = self.runner([self.xdotool, "getactivewindow", "getwindowname"], capture_output=True, text=True, check=False)
            active = got.stdout.strip()
        return {"active": active, "windows": windows, "tools": self.tools}

    def open(self, target: str) -> ActionResult:
        if not target.strip():
            return ActionResult(False, "Open needs an app, file or URL.")
        if not re.match(r"^(?:https?://|file://|/|~/?|\.)", target):
            launcher = command("gtk-launch")
            if launcher:
                result = self.runner([launcher, target], capture_output=True, text=True, check=False)
                if result.returncode == 0:
                    return ActionResult(True, f"Opened {target}.")
        opener = command("xdg-open")
        if not opener:
            raise BackendUnavailable("xdg-open is not installed")
        result = self.runner([opener, target], capture_output=True, text=True, check=False)
        if result.returncode:
            return ActionResult(False, result.stderr.strip() or f"Could not open {target}.")
        return ActionResult(True, f"Opened {target}.")

    def focus(self, title: str) -> ActionResult:
        if not self.wmctrl:
            raise BackendUnavailable("wmctrl is not installed, so windows cannot be focused safely")
        result = self.runner([self.wmctrl, "-a", title], capture_output=True, text=True, check=False)
        return ActionResult(result.returncode == 0, f"Focused {title}." if result.returncode == 0 else f"Could not find {title}.")

    def type_text(self, value: str) -> ActionResult:
        if self.xdotool:
            result = self.runner([self.xdotool, "type", "--clearmodifiers", "--delay", "0", value], capture_output=True, text=True, check=False)
        elif self.wtype:
            result = self.runner([self.wtype, "--", value], capture_output=True, text=True, check=False)
        else:
            raise BackendUnavailable("Install xdotool or wtype to type into another app")
        return ActionResult(result.returncode == 0, "Typed the requested text." if result.returncode == 0 else "Typing failed.")

    def key(self, value: str) -> ActionResult:
        if not re.fullmatch(r"[A-Za-z0-9+_\- ]{1,32}", value):
            return ActionResult(False, "That key sequence is not allowed.")
        if not self.xdotool:
            raise BackendUnavailable("Install xdotool for keyboard shortcuts")
        result = self.runner([self.xdotool, "key", value], capture_output=True, text=True, check=False)
        return ActionResult(result.returncode == 0, f"Pressed {value}." if result.returncode == 0 else f"Could not press {value}.")

    def click(self, x: int, y: int) -> ActionResult:
        if not self.xdotool:
            raise BackendUnavailable("Install xdotool for pointer actions")
        result = self.runner([self.xdotool, "mousemove", str(x), str(y), "click", "1"], capture_output=True, text=True, check=False)
        return ActionResult(result.returncode == 0, "Clicked the requested point." if result.returncode == 0 else "The click failed.")

    def volume(self, direction: str) -> ActionResult:
        step = "5%+" if direction == "up" else "5%-"
        wpctl = command("wpctl")
        pactl = command("pactl")
        if wpctl:
            result = self.runner([wpctl, "set-volume", "@DEFAULT_AUDIO_SINK@", step], capture_output=True, text=True, check=False)
        elif pactl:
            result = self.runner([pactl, "set-sink-volume", "@DEFAULT_SINK@", step], capture_output=True, text=True, check=False)
        else:
            raise BackendUnavailable("Install wireplumber's wpctl or PulseAudio's pactl for volume control")
        return ActionResult(result.returncode == 0, "Volume changed." if result.returncode == 0 else "Volume could not be changed.")

    def run(self, action: dict[str, Any]) -> ActionResult:
        kind = action.get("verb", "")
        if kind == "open":
            return self.open(str(action.get("target", "")))
        if kind == "focus":
            return self.focus(str(action.get("target", "")))
        if kind == "type":
            return self.type_text(str(action.get("text", "")))
        if kind == "key":
            return self.key(str(action.get("text", "")))
        if kind == "click":
            point = action.get("point")
            if not isinstance(point, list) or len(point) != 2:
                return ActionResult(False, "A click needs two screen coordinates.")
            return self.click(int(point[0]), int(point[1]))
        if kind == "volume":
            return self.volume(str(action.get("text", "down")))
        if kind == "say":
            return ActionResult(True, str(action.get("text", "")))
        return ActionResult(False, f"I do not have a safe Linux action for {kind or 'that request'}.")


ALLOWED = {"open", "focus", "type", "key", "click", "volume", "say"}
SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": ["actions", "reply"],
    "properties": {
        "reply": {"type": "string"},
        "actions": {"type": "array", "items": {"type": "object", "additionalProperties": False,
            "required": ["verb", "target", "text", "point"],
            "properties": {"verb": {"type": "string", "enum": sorted(ALLOWED)}, "target": {"type": "string"},
                           "text": {"type": "string"}, "point": {"type": "array", "items": {"type": "integer"}, "minItems": 2, "maxItems": 2}}}},
    },
}


def safe_json(raw: str) -> dict[str, Any]:
    """Read a provider response without allowing prose to become an action."""
    try:
        value = json.loads(raw)
    except json.JSONDecodeError:
        start = raw.find("{")
        value = json.loads(raw[start:]) if start >= 0 else {}
    if not isinstance(value, dict):
        return {"actions": [], "reply": "I could not understand that request."}
    if isinstance(value.get("structured_output"), dict):
        value = value["structured_output"]
    actions = []
    for item in value.get("actions", []):
        if not isinstance(item, dict) or item.get("verb") not in ALLOWED:
            continue
        action = {"verb": item["verb"], "target": str(item.get("target", "")), "text": str(item.get("text", "")), "point": item.get("point")}
        if action["verb"] == "click" and (not isinstance(action["point"], list) or len(action["point"]) != 2):
            continue
        actions.append(action)
    return {"actions": actions, "reply": str(value.get("reply", "")).strip()[:2000]}


class Planner:
    """Direct commands first, Claude JSON second, and no arbitrary shell."""

    def __init__(self, adapter: DesktopAdapter, model: str | None = None) -> None:
        self.adapter = adapter
        self.model = model or os.environ.get("FLICK_CLAUDE", "sonnet")

    def direct(self, text: str) -> dict[str, Any] | None:
        words = text.strip()
        match = re.match(r"(?i)^(?:please\s+)?open\s+(.+)$", words)
        if match:
            return {"actions": [{"verb": "open", "target": match.group(1).strip(), "text": "", "point": None}], "reply": ""}
        match = re.match(r"(?i)^(?:please\s+)?type\s+(.+)$", words)
        if match:
            return {"actions": [{"verb": "type", "target": "", "text": match.group(1), "point": None}], "reply": ""}
        match = re.match(r"(?i)^(?:please\s+)?press\s+(.+)$", words)
        if match:
            return {"actions": [{"verb": "key", "target": "", "text": match.group(1).strip(), "point": None}], "reply": ""}
        if re.match(r"(?i)^(?:what|which)\s+windows", words):
            state = self.adapter.snapshot()
            return {"actions": [], "reply": "; ".join(state["windows"]) or "No window list is available in this session."}
        if re.match(r"(?i)^(?:turn|make)\s+(?:the\s+)?sound\s+(?:down|quieter|lower)", words):
            return {"actions": [{"verb": "volume", "target": "default output", "text": "down", "point": None}], "reply": ""}
        if re.match(r"(?i)^(?:turn|make)\s+(?:the\s+)?sound\s+(?:up|louder|higher)", words):
            return {"actions": [{"verb": "volume", "target": "default output", "text": "up", "point": None}], "reply": ""}
        return None

    def ask(self, text: str) -> dict[str, Any]:
        direct = self.direct(text)
        if direct is not None:
            return direct
        claude = command("claude")
        if not claude:
            return {"actions": [], "reply": "Claude is not installed. Install Claude Code, then ask Flick again."}
        prompt = ("You are Flick for Linux. Return JSON only. Use only the allowed actions. "
                  "Do not invent a target, coordinate or success. Use say for questions and answers. "
                  f"Current desktop data: {json.dumps(self.adapter.snapshot(), ensure_ascii=False)}\n"
                  f"User request: {text}")
        args = [claude, "-p", "--model", self.model, "--tools", "", "--strict-mcp-config", "--no-session-persistence",
                "--output-format", "json", "--json-schema", json.dumps(SCHEMA)]
        result = subprocess.run(args, input=prompt, capture_output=True, text=True, timeout=40, check=False)
        if result.returncode:
            return {"actions": [], "reply": "The AI service did not answer. Nothing was changed."}
        return safe_json(result.stdout)

    def execute(self, text: str) -> list[ActionResult]:
        plan = self.ask(text)
        results = [self.adapter.run(action) for action in plan["actions"]]
        if not results and plan["reply"]:
            results.append(ActionResult(True, plan["reply"]))
        if not results:
            results.append(ActionResult(False, "I could not find a safe action for that request."))
        return results


class FlickApp:
    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("Flick")
        # Linux is a normal taskbar app, but its first view follows the Mac
        # version's compact pill instead of opening as a generic chat canvas.
        self.root.geometry("620x160")
        self.root.minsize(520, 150)
        self.root.configure(bg=BG)
        self.planner = Planner(DesktopAdapter())
        self.queue: queue.Queue[tuple[str, bool]] = queue.Queue()
        self.busy = False
        self.pulse = 0
        self._build()
        self.root.after(80, self._drain)

    def _build(self) -> None:
        style = ttk.Style(self.root)
        style.theme_use("clam")
        style.configure("Flick.TButton", background=PANEL_2, foreground=TEXT, borderwidth=0, padding=(12, 8), font=("TkDefaultFont", 10))
        style.map("Flick.TButton", background=[("active", "#29456f")])
        header = tk.Frame(self.root, bg=BG, height=44)
        header.pack(fill="x", padx=16, pady=(10, 6))
        tk.Label(header, text="Flick", bg=BG, fg=TEXT, font=("TkDefaultFont", 13, "bold")).pack(side="left", padx=(0, 22))
        for label in ("File", "Edit", "View", "Window", "Help"):
            tk.Label(header, text=label, bg=BG, fg=MUTED, font=("TkDefaultFont", 10)).pack(side="left", padx=(0, 18))
        self.status = tk.Label(header, text="Ready", bg=BG, fg=MUTED, font=("TkDefaultFont", 10))
        self.settings_button = tk.Button(header, text="⚙", command=self._settings, bg=BG, fg=TEXT, activebackground=PANEL_2, activeforeground=TEXT, relief="flat", borderwidth=0, font=("TkDefaultFont", 12), padx=5)
        self.settings_button.pack(side="right", padx=(10, 0))
        self.status.pack(side="right", pady=5)
        self.root.after(5000, self._quiet_settings)
        body = tk.Frame(self.root, bg=BG)
        body.pack(fill="x", padx=16, pady=(0, 16))
        self.transcript = tk.Text(body, bg=BG, fg=TEXT, insertbackground=TEXT, relief="flat", wrap="word", state="disabled", height=3, padx=18, pady=9, font=("TkDefaultFont", 10))
        # The Mac pill has no empty transcript panel. Show history only once
        # the person has actually asked for something.
        self.pill_canvas = tk.Canvas(body, bg=BG, highlightthickness=0, height=58)
        self.pill_canvas.pack(fill="x", padx=18, pady=(8, 12))
        self.pill_canvas.bind("<Configure>", self._draw_pill)
        pill = tk.Frame(self.pill_canvas, bg=PANEL)
        self._pill_frame = pill
        self.pill_canvas.create_window((0, 29), window=pill, anchor="w", tags="controls")
        self.entry = tk.Entry(pill, bg=PANEL, fg=TEXT, insertbackground=TEXT, relief="flat", font=("TkDefaultFont", 12))
        self.entry.pack(side="left", fill="x", expand=True, padx=(18, 8), ipady=7)
        self.entry.bind("<Return>", lambda _event: self.send())
        self.send_button = ttk.Button(pill, text="Send", style="Flick.TButton", command=self.send)
        self.send_button.pack(side="right", padx=(6, 8), pady=5)
        self.pill_canvas.itemconfigure("controls", width=1)
        self.entry.focus_set()

    def _draw_pill(self, _event: tk.Event | None = None) -> None:
        width = max(self.pill_canvas.winfo_width(), 260)
        height = self.pill_canvas.winfo_height()
        self.pill_canvas.delete("surface")
        radius = min(28, height // 2)
        # Layered rounded cards give Tk the same soft floating edge as the Mac
        # pill without requiring a desktop-specific compositor API.
        for inset, colour in ((4, "#07101d"), (2, "#203457"), (0, PANEL)):
            x1, y1, x2, y2 = inset, inset, width - inset, height - inset
            r = max(radius - inset, 4)
            self.pill_canvas.create_arc(x1, y1, x1 + 2 * r, y2, start=90, extent=180, fill=colour, outline=colour, tags="surface")
            self.pill_canvas.create_arc(x2 - 2 * r, y1, x2, y2, start=270, extent=180, fill=colour, outline=colour, tags="surface")
            self.pill_canvas.create_rectangle(x1 + r, y1, x2 - r, y2, fill=colour, outline=colour, tags="surface")
            self.pill_canvas.create_rectangle(x1, y1 + r, x2, y2 - r, fill=colour, outline=colour, tags="surface")
        self.pill_canvas.tag_lower("surface")
        self.pill_canvas.coords("controls", 2, height / 2)
        self.pill_canvas.itemconfigure("controls", width=max(width - 4, 1))

    def _quiet_settings(self) -> None:
        """Leave Settings discoverable after the taskbar-open moment."""
        self.settings_button.configure(fg="#586783")
        self.settings_button.bind("<Enter>", lambda _event: self.settings_button.configure(fg=TEXT))
        self.settings_button.bind("<Leave>", lambda _event: self.settings_button.configure(fg="#586783"))

    def _settings(self) -> None:
        message = tk.Toplevel(self.root)
        message.title("Flick Settings")
        message.configure(bg=PANEL)
        message.geometry("360x180")
        tk.Label(message, text="Flick Settings", bg=PANEL, fg=TEXT, font=("TkDefaultFont", 15, "bold")).pack(anchor="w", padx=22, pady=(20, 8))
        tk.Label(message, text="The Linux app keeps the same compact pill and taskbar workflow as Mac and Windows.", bg=PANEL, fg=MUTED, wraplength=310, justify="left").pack(anchor="w", padx=22)

    def _fill(self, value: str) -> None:
        self.entry.delete(0, "end")
        self.entry.insert(0, value)
        self.entry.focus_set()

    def _write(self, who: str, text: str) -> None:
        if not self.transcript.winfo_ismapped():
            self.transcript.pack(fill="x", padx=18, pady=(12, 4), before=self.transcript.master.winfo_children()[1])
        self.transcript.configure(state="normal")
        self.transcript.insert("end", f"{who}  {text}\n\n")
        self.transcript.see("end")
        self.transcript.configure(state="disabled")

    def send(self) -> None:
        if self.busy:
            return
        text = self.entry.get().strip()
        if not text:
            return
        self.entry.delete(0, "end")
        self._write("You", text)
        self.busy = True
        self.status.configure(text="Working…", fg=ACCENT)
        self.send_button.configure(state="disabled")
        threading.Thread(target=self._work, args=(text,), daemon=True).start()
        self._animate()

    def _work(self, text: str) -> None:
        try:
            results = self.planner.execute(text)
            self.queue.put((" ".join(result.text for result in results), all(result.ok for result in results)))
        except (BackendUnavailable, OSError, subprocess.SubprocessError) as error:
            self.queue.put((str(error), False))

    def _animate(self) -> None:
        if not self.busy:
            return
        self.pulse = (self.pulse + 1) % 4
        self.status.configure(text="Working" + "." * self.pulse, fg=ACCENT)
        self.root.after(180, self._animate)

    def _drain(self) -> None:
        try:
            text, ok = self.queue.get_nowait()
        except queue.Empty:
            self.root.after(80, self._drain)
            return
        self.busy = False
        self.status.configure(text="Ready" if ok else "Needs attention", fg=GOOD if ok else BAD)
        self.send_button.configure(state="normal")
        self._write("Flick", text)
        self.root.after(80, self._drain)


def self_test() -> int:
    class Fake:
        def snapshot(self) -> dict[str, Any]:
            return {"active": "Terminal", "windows": ["Terminal"], "tools": []}
    planner = Planner(Fake())  # type: ignore[arg-type]
    assert planner.direct("open Firefox")["actions"][0]["target"] == "Firefox"
    assert planner.direct("type hello")["actions"][0]["text"] == "hello"
    assert planner.direct("press ctrl+l")["actions"][0]["text"] == "ctrl+l"
    assert planner.direct("what windows are open?")["reply"] == "Terminal"
    assert safe_json('{"actions":[{"verb":"rm","target":"","text":"","point":null}],"reply":"x"}')["actions"] == []
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Flick for Linux")
    parser.add_argument("--version", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.version:
        print(f"Flick {VERSION}")
        return 0
    if args.self_test:
        return self_test()
    root = tk.Tk()
    FlickApp(root)
    root.mainloop()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
