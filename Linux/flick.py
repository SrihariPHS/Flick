#!/usr/bin/env python3
"""Flick for Linux: the same pill as on the Mac and Windows, and nothing around it.

It is a button on the taskbar. Pressing that, or opening Flick again, brings the pill. The talk opens inside it.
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
WIDE, TALK, RADIUS = 520, 360, 26


def log(words: str) -> None:
    """What happened, step by step, for whoever starts Flick with FLICK_LOG=1. It holds what was asked, so it is off unless wanted."""
    if os.environ.get("FLICK_LOG"):
        print(words, file=sys.stderr, flush=True)


MODELS = (("sonnet", "Claude Sonnet"), ("haiku", "Claude Haiku"), ("opus", "Claude Opus"))
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")

COLOURS = {
    "light": dict(text="#101828", quiet="#5b6478", card="#f7f9fc", line="#d5dbe8", you="#2457f5", on_you="#ffffff"),
    "dark": dict(text="#f4f7ff", quiet="#a9b8d5", card="#1c2130", line="#343c52", you="#3566ff", on_you="#ffffff"),
}

CSS = """
window.flick {{ background: transparent; }}
.card {{ background: {card}; border: 1px solid {line}; border-radius: 26px; padding: 6px 8px; }}
.flick label {{ color: {text}; }}
.tool {{ background: transparent; background-image: none; border: none; box-shadow: none; border-radius: 17px; min-width: 34px; min-height: 34px; padding: 0; color: {text}; }}
.tool label {{ font-size: 13pt; }}
.tool:hover {{ background: alpha({text}, 0.09); }}
.flick entry {{ background: transparent; border: none; box-shadow: none; color: {text}; caret-color: {text}; font-size: 11.5pt; min-height: 40px; }}
.go {{ background: {you}; background-image: none; border: none; box-shadow: none; border-radius: 17px; min-width: 34px; min-height: 34px; padding: 0; }}
.go image {{ color: {on_you}; }}
.flick .you {{ background: {you}; color: {on_you}; border-radius: 16px; padding: 7px 13px; }}
.quiet, .flick .quiet {{ color: {quiet}; }}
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
            self.set_decorated(False)
            self.set_resizable(False)
            self.set_keep_above(True)
            self.set_size_request(WIDE, -1)
            # See-through round the pill where the desktop can do that; cut to its shape where it cannot.
            visual = self.get_screen().get_rgba_visual()
            if visual is not None and self.get_screen().is_composited():
                self.set_visual(visual)
                self.set_app_paintable(True)
            else:
                self.connect("size-allocate", lambda _, box: self._cut(box.width, box.height))
            self.settings = load_settings()
            self.desktop = None
            self.model = None
            self.task = None
            self.reply = ""
            self.fade = 0
            self._style()
            self._build()
            self.connect("delete-event", self._closing)
            self.connect("focus-in-event", lambda *_: self.entry.grab_focus())
            self.connect("window-state-event", self._state)
            GLib.timeout_add(400, self._notice)

        # -- looks

        def _style(self) -> None:
            settings = Gtk.Settings.get_default()
            dark = settings.props.gtk_application_prefer_dark_theme or "dark" in (settings.props.gtk_theme_name or "").lower()
            provider = Gtk.CssProvider()
            provider.load_from_data(CSS.format(**COLOURS["dark" if dark else "light"]).encode())
            Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

        def _cut(self, width: int, height: int) -> None:
            try:
                import cairo
            except ImportError:
                return  # square corners, and everything else works
            radius = min(RADIUS, height // 2)
            region = cairo.Region()
            for y in range(height):
                edge = radius - y - 0.5 if y < radius else y + 0.5 - (height - radius) if y >= height - radius else 0
                inset = round(radius - (radius * radius - edge * edge) ** 0.5) if edge > 0 else 0
                region.union(cairo.RectangleInt(inset, y, width - 2 * inset, 1))
            self.shape_combine_region(region)

        def _menu(self, event) -> bool:
            """Everything used less often, one right-click away."""
            menu = Gtk.Menu()
            for entry in (("New chat", self.new_chat), ("Copy reply", self.copy_reply), ("Paste", lambda: self.entry.paste_clipboard()), ("Settings…", self.show_settings),
                          ("What Flick can do", lambda: self.note(ABOUT)), None, ("Hide Flick", self.iconify), ("Quit Flick", self.quit)):
                if entry is None:
                    menu.append(Gtk.SeparatorMenuItem())
                    continue
                item = Gtk.MenuItem(label=entry[0])
                item.connect("activate", lambda _, run=entry[1]: run())
                menu.append(item)
            menu.attach_to_widget(self, None)
            menu.show_all()
            menu.popup_at_pointer(event)
            return True

        def _clicked(self, _, event) -> bool:
            if event.button == 3:
                return self._menu(event)
            if event.button == 1:  # the pill is moved by taking hold of it
                self.begin_move_drag(event.button, int(event.x_root), int(event.y_root), event.time)
            return False

        def _tool(self, icon, tip, run) -> Gtk.Button:
            button = Gtk.Button.new_from_icon_name(icon, Gtk.IconSize.MENU)
            button.set_valign(Gtk.Align.CENTER)
            button.get_style_context().add_class("tool")
            button.set_tooltip_text(tip)
            button.get_accessible().set_name(tip)
            button.connect("clicked", lambda _: run())
            return button

        def _build(self) -> None:
            hold = Gtk.EventBox(visible_window=False)
            hold.connect("button-press-event", self._clicked)
            self.add(hold)
            card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
            card.get_style_context().add_class("card")
            hold.add(card)

            self.scroll = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER, propagate_natural_height=True, max_content_height=TALK)
            self.talk = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, margin=10, margin_bottom=4)
            self.scroll.add(self.talk)
            self.scroll.set_no_show_all(True)
            card.pack_start(self.scroll, False, False, 0)

            self.question = Gtk.Box(spacing=8, margin_start=10, margin_end=6, margin_top=4, margin_bottom=6)
            self.question.get_style_context().add_class("ask")
            self.asked = Gtk.Label(xalign=0, wrap=True, max_width_chars=34)
            self.question.pack_start(self.asked, True, True, 0)
            for label, yes in (("Don’t", False), ("Allow", True)):
                button = Gtk.Button(label=label)
                button.connect("clicked", lambda _, yes=yes: self._answer(yes))
                button.show()
                self.question.pack_start(button, False, False, 0)
            self.asked.show()
            self.question.set_no_show_all(True)
            card.pack_start(self.question, False, False, 0)

            row = Gtk.Box(spacing=4, margin_start=12)
            self.entry = Gtk.Entry()
            self.entry.get_accessible().set_name("Ask Flick")
            self.entry.connect("activate", lambda _: self.send())
            self.entry.connect("changed", lambda _: self._go_state())
            self.entry.connect("button-press-event", lambda _, event: event.button == 3 and self._menu(event))
            # GTK drops its own hint as soon as the box has the cursor, so the hint is laid over it.
            self.hint = Gtk.Label(label="Ask Flick…", xalign=0, halign=Gtk.Align.START, margin_start=3)
            self.hint.get_style_context().add_class("quiet")
            holder = Gtk.Overlay()
            holder.add(self.entry)
            holder.add_overlay(self.hint)
            holder.set_overlay_pass_through(self.hint, True)
            row.pack_start(holder, True, True, 0)
            row.pack_end(self._tool("window-close-symbolic", "Hide Flick", self.iconify), False, False, 0)
            self.go = Gtk.Button(valign=Gtk.Align.CENTER)
            self.go.get_style_context().add_class("go")
            self.go.connect("clicked", lambda _: self.stop() if self.task else self.send())
            self.go.set_no_show_all(True)
            row.pack_end(self.go, False, False, 0)
            self.gear = self._tool("preferences-system-symbolic", "Settings", self.show_settings)
            # The same plain gear as on Windows; icon themes disagree about what Settings looks like.
            self.gear.get_child().destroy()
            wheel = Gtk.Label(label="\u2699")
            wheel.show()
            self.gear.add(wheel)
            self.gear.connect("enter-notify-event", lambda *_: self.gear.set_opacity(1))
            self.gear.connect("leave-notify-event", lambda *_: self._quiet_later(1500))
            row.pack_end(self.gear, False, False, 0)
            card.pack_start(row, False, False, 0)
            self.connect("key-press-event", self._pressed)
            self._go_state()

        def _go_state(self) -> None:
            icon = "media-playback-stop-symbolic" if self.task else "go-up-symbolic"
            self.go.set_image(Gtk.Image.new_from_icon_name(icon, Gtk.IconSize.BUTTON))
            self.go.get_accessible().set_name("Stop" if self.task else "Send")
            self.go.set_tooltip_text("Stop" if self.task else "Send")
            self.go.set_visible(bool(self.task or self.entry.get_text().strip()))
            self.hint.set_opacity(0 if self.entry.get_text() else 1)

        def _pressed(self, _, event) -> bool:
            if event.keyval == Gdk.KEY_Escape:
                self.stop() if self.task else self.iconify()
                return True
            if event.state & Gdk.ModifierType.CONTROL_MASK:
                run = {Gdk.KEY_n: self.new_chat, Gdk.KEY_comma: self.show_settings, Gdk.KEY_q: self.quit, Gdk.KEY_w: self.iconify}.get(event.keyval)
                if run:
                    run()
                    return True
            return False

        def _state(self, _, event) -> bool:
            """Brought back from the taskbar, Settings stands out again for a few seconds."""
            if event.changed_mask & Gdk.WindowState.ICONIFIED and not event.new_window_state & Gdk.WindowState.ICONIFIED:
                self.gear.set_opacity(1)
                self.entry.grab_focus()
                self._quiet_later()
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
            first = not self.get_visible()
            self.show_all()
            if first:  # near the top of the screen, in the middle, where the pill sits everywhere else
                display = self.get_display()
                area = (display.get_primary_monitor() or display.get_monitor(0)).get_workarea()
                self.move(area.x + (area.width - WIDE) // 2, area.y + 16)
            self.deiconify()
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
            label = Gtk.Label(label=text, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR, xalign=0, selectable=True, max_width_chars=48)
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
            self.hint.set_text("Ask a follow-up…" if talking else "Ask Flick…")
            if not talking:
                self.resize(WIDE, 1)  # back to just the bar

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
