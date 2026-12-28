#!/usr/bin/env python3
"""Flick for Linux: an app window holding the same pill as on the Mac and Windows.

It opens short, with only the bar in it, and makes room once there is a talk.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import sys
import threading
from pathlib import Path

VERSION = "1.0.0"
APP_ID = "io.github.srihariphs.Flick"
SHORT, TALL, WIDE = 220, 560, 620


def log(words: str) -> None:
    """What happened, step by step, for whoever starts Flick with FLICK_LOG=1. It holds what was asked, so it is off unless wanted."""
    if os.environ.get("FLICK_LOG"):
        print(words, file=sys.stderr, flush=True)


MODELS = (("sonnet", "Claude Sonnet"), ("haiku", "Claude Haiku"), ("opus", "Claude Opus"))
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")

COLOURS = {
    "light": dict(top="#d6ddff", bottom="#c3e6ff", text="#101828", quiet="#5b6478", card="#ffffff", you="#2457f5", on_you="#ffffff", shade="rgba(6,24,58,0.16)"),
    "dark": dict(top="#131c3a", bottom="#0e2a44", text="#f4f7ff", quiet="#a9b8d5", card="#1c2c55", you="#3566ff", on_you="#ffffff", shade="rgba(0,0,0,0.45)"),
}

CSS = """
window.flick {{ background-image: linear-gradient(to bottom, {top}, {bottom}); }}
window.flick label {{ color: {text}; }}
.name {{ font-weight: bold; font-size: 10.5pt; }}
.flick menubar {{ background: transparent; border: none; box-shadow: none; padding: 0; }}
.flick menubar > menuitem {{ padding: 3px 9px; border-radius: 6px; color: {quiet}; }}
.flick menubar > menuitem label {{ color: {quiet}; font-size: 9.5pt; }}
.flick menubar > menuitem:hover {{ background: alpha({text}, 0.09); }}
.tool {{ background: transparent; border: none; box-shadow: none; border-radius: 16px; min-width: 30px; min-height: 30px; padding: 0; color: {text}; }}
.tool:hover {{ background: alpha({text}, 0.09); }}
.pill {{ background: {card}; border-radius: 26px; padding: 5px 6px 5px 18px; box-shadow: 0 4px 18px {shade}; }}
.pill entry {{ background: transparent; border: none; box-shadow: none; color: {text}; caret-color: {text}; font-size: 11.5pt; min-height: 40px; }}
.go {{ background: {you}; background-image: none; border: none; box-shadow: none; border-radius: 20px; min-width: 40px; min-height: 40px; padding: 0; }}
.go label, .go image {{ color: {on_you}; }}
.go:disabled {{ opacity: 0.35; }}
.you {{ background: {you}; border-radius: 18px; padding: 9px 15px; }}
.flick .you {{ color: {on_you}; }}
.quiet, .flick .quiet {{ color: {quiet}; }}
.ask {{ background: {card}; border-radius: 16px; padding: 10px 14px; }}
.ask button {{ border-radius: 14px; padding: 4px 16px; }}
scrolledwindow, viewport {{ background: transparent; border: none; }}
"""


def load_settings() -> dict:
    try:
        value = json.loads((CONFIG / "flick/settings.json").read_text())
    except (OSError, ValueError):
        value = {}
    model = value.get("model") if isinstance(value, dict) else None
    return {"model": model if model in dict(MODELS) else os.environ.get("FLICK_CLAUDE", "sonnet")}


def save_settings(value: dict) -> None:
    (CONFIG / "flick").mkdir(parents=True, exist_ok=True)
    (CONFIG / "flick/settings.json").write_text(json.dumps(value))


def starts_at_sign_in(on: bool | None = None) -> bool:
    entry = CONFIG / "autostart/flick.desktop"
    if on is True:
        entry.parent.mkdir(parents=True, exist_ok=True)
        entry.write_text(f"[Desktop Entry]\nType=Application\nName=Flick\nExec={sys.executable} {Path(__file__).resolve()} --quiet\n")
    elif on is False:
        entry.unlink(missing_ok=True)
    return entry.exists()


def window_class():
    """Built on first use, so the checks run on a machine without GTK."""
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import Gdk, GLib, Gtk, Pango

    from agent import Claude, Desktop, Task

    class Window(Gtk.ApplicationWindow):
        def __init__(self, app) -> None:
            super().__init__(application=app, title="Flick")
            self.get_style_context().add_class("flick")
            self.set_default_size(WIDE, SHORT)
            self.set_size_request(440, SHORT)
            self.set_position(Gtk.WindowPosition.CENTER)
            self.settings = load_settings()
            self.desktop = None
            self.model = None
            self.task = None
            self.reply = ""
            self.grown = False
            self.fade = 0
            self.keys = Gtk.AccelGroup()
            self.add_accel_group(self.keys)
            self._style()
            self._build()
            self.connect("delete-event", self._closing)
            self.connect("focus-in-event", lambda *_: self.entry.grab_focus())
            GLib.timeout_add(400, self._notice)

        # -- looks

        def _style(self) -> None:
            settings = Gtk.Settings.get_default()
            dark = settings.props.gtk_application_prefer_dark_theme or "dark" in (settings.props.gtk_theme_name or "").lower()
            provider = Gtk.CssProvider()
            provider.load_from_data(CSS.format(**COLOURS["dark" if dark else "light"]).encode())
            Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

        def _item(self, menu, label, run, key=""):
            item = Gtk.MenuItem(label=label)
            item.connect("activate", lambda _: run())
            if key:
                value, mods = Gtk.accelerator_parse(key)
                item.add_accelerator("activate", self.keys, value, mods, Gtk.AccelFlags.VISIBLE)
            menu.append(item)
            return item

        def _menus(self) -> Gtk.MenuBar:
            bar = Gtk.MenuBar()
            for title, items in (
                ("File", (("New chat", self.new_chat, "<Control>n"), ("Settings…", self.show_settings, "<Control>comma"), None,
                          ("Quit Flick", self.quit, "<Control>q"))),
                ("Edit", (("Copy reply", self.copy_reply, ""), ("Paste into the bar", lambda: self.entry.paste_clipboard(), ""),
                          ("Clear the bar", lambda: self.entry.set_text(""), ""))),
                ("View", (("Stop", self.stop, ""), ("New chat", self.new_chat, ""))),
                ("Window", (("Minimise", self.iconify, "<Control>m"), ("Close window", self.close, "<Control>w"))),
                ("Help", (("What Flick can do", lambda: self.note(ABOUT), ""),)),
            ):
                top, menu = Gtk.MenuItem(label=title), Gtk.Menu()
                for entry in items:
                    if entry is None:
                        menu.append(Gtk.SeparatorMenuItem())
                    else:
                        self._item(menu, *entry)
                top.set_submenu(menu)
                bar.append(top)
            return bar

        def _tool(self, icon, tip, run) -> Gtk.Button:
            button = Gtk.Button.new_from_icon_name(icon, Gtk.IconSize.MENU)
            button.get_style_context().add_class("tool")
            button.set_tooltip_text(tip)
            button.get_accessible().set_name(tip)
            button.connect("clicked", lambda _: run())
            return button

        def _build(self) -> None:
            page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
            self.add(page)
            head = Gtk.Box(spacing=6, margin_start=16, margin_end=10, margin_top=6)
            name = Gtk.Label(label="Flick", margin_end=8)
            name.get_style_context().add_class("name")
            head.pack_start(name, False, False, 0)
            head.pack_start(self._menus(), False, False, 0)
            self.gear = self._tool("preferences-system-symbolic", "Settings", self.show_settings)
            self.gear.connect("enter-notify-event", lambda *_: self.gear.set_opacity(1))
            self.gear.connect("leave-notify-event", lambda *_: self._quiet_later(1500))
            head.pack_end(self.gear, False, False, 0)
            self.fresh = self._tool("document-edit-symbolic", "New chat", self.new_chat)
            self.fresh.set_no_show_all(True)
            head.pack_end(self.fresh, False, False, 0)
            page.pack_start(head, False, False, 0)

            self.scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
            self.talk = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14, margin=20, margin_bottom=8)
            self.scroll.add(self.talk)
            self.scroll.set_no_show_all(True)
            page.pack_start(self.scroll, True, True, 0)

            self.question = Gtk.Box(spacing=10, margin_start=26, margin_end=26, margin_bottom=8)
            self.question.get_style_context().add_class("ask")
            self.asked = Gtk.Label(xalign=0, wrap=True)
            self.question.pack_start(self.asked, True, True, 0)
            for label, yes in (("Don’t", False), ("Allow", True)):
                button = Gtk.Button(label=label)
                button.connect("clicked", lambda _, yes=yes: self._answer(yes))
                button.show()
                self.question.pack_start(button, False, False, 0)
            self.asked.show()
            self.question.set_no_show_all(True)
            page.pack_start(self.question, False, False, 0)

            pill = Gtk.Box(spacing=8, margin_start=22, margin_end=22, margin_top=4, margin_bottom=22)
            pill.get_style_context().add_class("pill")
            self.entry = Gtk.Entry()
            self.entry.get_accessible().set_name("Ask Flick")
            self.entry.connect("activate", lambda _: self.send())
            self.entry.connect("changed", lambda _: self._go_state())
            # GTK drops its own hint as soon as the box has the cursor, so the hint is laid over it.
            self.hint = Gtk.Label(label="Ask Flick…", xalign=0, halign=Gtk.Align.START, margin_start=3)
            self.hint.get_style_context().add_class("quiet")
            holder = Gtk.Overlay()
            holder.add(self.entry)
            holder.add_overlay(self.hint)
            holder.set_overlay_pass_through(self.hint, True)
            pill.pack_start(holder, True, True, 0)
            self.go = Gtk.Button()
            self.go.get_style_context().add_class("go")
            self.go.connect("clicked", lambda _: self.stop() if self.task else self.send())
            pill.pack_end(self.go, False, False, 0)
            # The bar sits in the middle of the short window and at the foot of the tall one.
            self.bottom = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, valign=Gtk.Align.CENTER)
            self.bottom.pack_start(pill, False, False, 0)
            page.pack_start(self.bottom, True, True, 0)
            self.page = page
            self.connect("key-press-event", self._pressed)
            self._go_state()

        def _go_state(self) -> None:
            icon = "media-playback-stop-symbolic" if self.task else "go-up-symbolic"
            self.go.set_image(Gtk.Image.new_from_icon_name(icon, Gtk.IconSize.BUTTON))
            self.go.get_accessible().set_name("Stop" if self.task else "Send")
            self.go.set_tooltip_text("Stop" if self.task else "Send")
            self.go.set_sensitive(bool(self.task or self.entry.get_text().strip()))
            self.hint.set_opacity(0 if self.entry.get_text() else 1)

        def _pressed(self, _, event) -> bool:
            if event.keyval == Gdk.KEY_Escape and self.task:
                self.stop()
                return True
            return False

        # -- settings, quiet a few seconds after opening

        def _quiet_later(self, ms: int = 5000) -> None:
            if self.fade:
                GLib.source_remove(self.fade)
            def quiet() -> bool:
                self.fade = 0
                self.gear.set_opacity(0.18)
                return False
            self.fade = GLib.timeout_add(ms, quiet)

        def bring(self) -> None:
            self.gear.set_opacity(1)
            self.show_all()
            self.present()
            self.entry.grab_focus()
            self._quiet_later()

        def show_settings(self) -> None:
            dialog = Gtk.Dialog(title="Flick Settings", transient_for=self, modal=True)
            dialog.add_button("Done", Gtk.ResponseType.CLOSE)
            grid = Gtk.Grid(row_spacing=12, column_spacing=18, margin=18)
            model = Gtk.ComboBoxText()
            for key, label in MODELS:
                model.append(key, label)
            model.set_active_id(self.settings["model"])
            model.get_accessible().set_name("Model")
            login = Gtk.Switch(active=starts_at_sign_in(), halign=Gtk.Align.START)
            login.get_accessible().set_name("Start at sign-in")
            for row, (label, control) in enumerate((("Model", model), ("Start at sign-in", login))):
                grid.attach(Gtk.Label(label=label, xalign=0), 0, row, 1, 1)
                grid.attach(control, 1, row, 1, 1)
            dialog.get_content_area().add(grid)
            dialog.show_all()
            dialog.run()
            chosen = model.get_active_id()
            if chosen != self.settings["model"]:
                self.settings["model"] = chosen
                save_settings(self.settings)
                self._end_model()
            starts_at_sign_in(login.get_active())
            dialog.destroy()

        # -- the talk

        def _add(self, text: str, mine: bool = False, quiet: bool = False) -> Gtk.Label:
            label = Gtk.Label(label=text, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR, xalign=0, selectable=True, max_width_chars=58)
            label.set_can_focus(False)
            label.set_halign(Gtk.Align.END if mine else Gtk.Align.START)
            if mine or quiet:
                label.get_style_context().add_class("you" if mine else "quiet")
            self.talk.pack_start(label, False, False, 0)
            label.show()
            self._make_room()
            GLib.idle_add(self._to_end)
            return label

        def _to_end(self) -> bool:
            a = self.scroll.get_vadjustment()
            a.set_value(a.get_upper())
            return False

        def _make_room(self) -> None:
            talking = bool(self.talk.get_children())
            self.scroll.set_visible(talking)
            self.talk.set_visible(talking)
            self.fresh.set_visible(talking and not self.task)
            self.page.child_set_property(self.bottom, "expand", not talking)
            self.bottom.set_valign(Gtk.Align.END if talking else Gtk.Align.CENTER)
            self.hint.set_text("Ask a follow-up…" if talking else "Ask Flick…")
            if talking != self.grown and not self.is_maximized():
                width, height = self.get_size()
                if talking and height < TALL:
                    self.grown = True
                    self.resize(width, TALL)
                elif not talking:
                    self.grown = False
                    self.resize(width, SHORT)

        def note(self, text: str) -> None:
            self._add(text)

        def copy_reply(self) -> None:
            if self.reply:
                Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD).set_text(self.reply, -1)

        def _end_model(self) -> None:
            if self.model:
                self.model.close()
                self.model = None

        def new_chat(self) -> None:
            if self.task:
                return
            self._end_model()
            self.reply = ""
            for child in self.talk.get_children():
                child.destroy()
            self._make_room()
            self.entry.grab_focus()

        # -- doing

        def _notice(self) -> bool:
            if self.task is None:
                try:
                    if self.desktop is None:
                        self.desktop = Desktop()
                    self.desktop.notice()
                except Exception:  # no accessibility bus yet; a request will say so
                    self.desktop = None
            return True

        def send(self) -> None:
            text = self.entry.get_text().strip()
            if not text or self.task:
                return
            self.entry.set_text("")
            self._add(text, mine=True)
            status = self._add("On it…", quiet=True)
            stop = threading.Event()
            self.task = stop
            self._go_state()
            self.fresh.hide()
            threading.Thread(target=self._work, args=(text, status, stop), daemon=True).start()

        def _work(self, text: str, status: Gtk.Label, stop: threading.Event) -> None:
            def say(words: str) -> None:
                log("step: " + words)
                GLib.idle_add(status.set_text, words + "…")

            def allow(question: str) -> bool:
                self.decided = threading.Event()
                self.allowed = False
                GLib.idle_add(self._question, question)
                while not self.decided.wait(0.2):
                    if stop.is_set():
                        break
                GLib.idle_add(self.question.hide)
                return self.allowed and not stop.is_set()

            try:
                if self.desktop is None:
                    self.desktop = Desktop()
                if self.model is None:
                    self.model = Claude(self.settings["model"])
                task = Task(self.desktop, self.model, say, allow)
                task.stop = stop
                words = task.run(text)
            except Exception as error:  # shown to the person rather than lost in a thread
                words = "Stopped." if stop.is_set() else str(error) or type(error).__name__
                self._end_model()
            GLib.idle_add(self._finished, status, words)

        def _question(self, words: str) -> None:
            self.asked.set_text(words)
            self.question.show()
            self.present()

        def _answer(self, yes: bool) -> None:
            self.allowed = yes
            self.decided.set()

        def _finished(self, status: Gtk.Label, words: str) -> None:
            status.destroy()
            self.task = None
            self.reply = words
            log("done: " + words.replace("\n", " "))
            self._add(words)
            self._go_state()
            self.present()
            self.entry.grab_focus()

        def stop(self) -> None:
            if self.task:
                self.task.set()
                self._end_model()

        def quit(self) -> None:
            self.stop()
            self._end_model()
            self.get_application().quit()

        def _closing(self, *_) -> bool:
            if self.task:  # nothing it is in the middle of ends by surprise
                self.iconify()
                return True
            self._end_model()
            return False

    class App(Gtk.Application):
        def __init__(self, quiet: bool) -> None:
            super().__init__(application_id=APP_ID)
            self.window = None
            self.quiet = quiet

        def do_activate(self) -> None:
            fresh = self.window is None
            if fresh:
                self.window = Window(self)
            self.window.bring()
            if fresh and self.quiet:
                self.window.iconify()

    return App


ABOUT = ("Ask in your own words: open an app, fill in a form, write something down, change the sound, or ask a question. "
         "Flick reads the window, acts, and reads it again to check. It asks before it sends, deletes or buys, and never types passwords. "
         "Press Escape to stop.")


def missing() -> list[str]:
    """What this computer lacks, in words that can be acted on."""
    lacks = []
    try:
        import gi
        gi.require_version("Gtk", "3.0")
        gi.require_version("Atspi", "2.0")
        from gi.repository import Atspi, Gtk  # noqa: F401
    except (ImportError, ValueError):
        lacks.append("GTK and AT-SPI for Python (python3-gi, gir1.2-gtk-3.0, gir1.2-atspi-2.0)")
    if not shutil.which("xdotool"):
        lacks.append("xdotool")
    return lacks


def main() -> int:
    parser = argparse.ArgumentParser(description="Flick for Linux")
    parser.add_argument("--version", action="store_true")
    parser.add_argument("--check", action="store_true", help="say what this computer is missing")
    parser.add_argument("--quiet", action="store_true", help="start on the taskbar")
    args = parser.parse_args()
    if args.version:
        print(f"Flick {VERSION}")
        return 0
    lacks = missing()
    if args.check or any(item.startswith("GTK") for item in lacks):
        print("Flick has everything it needs." if not lacks else "Flick needs: " + "; ".join(lacks))
        return 1 if lacks else 0
    os.environ.setdefault("NO_AT_BRIDGE", "0")
    return window_class()(args.quiet).run([sys.argv[0]])


if __name__ == "__main__":
    raise SystemExit(main())
