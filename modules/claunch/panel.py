"""クイック設定パネル。状態の取得・変更は別スレッドで行い、表示を待たせない"""

import json
import re
import subprocess
import threading
from pathlib import Path

from gi.repository import Gdk, GLib, Gtk

CSS = b"""
.qs { background: #eef1f4; border: 1px solid #8a8a8a; }
.qs label { color: #202020; }
.qs-tile { background: #ffffff; border: 1px solid #c5ccd3; border-radius: 6px 0 0 6px; padding: 8px; }
.qs-more { background: #ffffff; border: 1px solid #c5ccd3; border-radius: 0 6px 6px 0; padding: 0 6px; }
.qs-on { background: #2f7fb5; border-color: #2f7fb5; }
.qs-on label { color: #ffffff; }
.qs-head { font-size: 9pt; }
"""


def out(*argv, timeout=4):
    try:
        return subprocess.run(argv, capture_output=True, text=True, timeout=timeout).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""


def herdr(cmd):
    return [str(Path.home() / ".config/qtile/herdr_settings.sh"), cmd]


ALL_SETTINGS = [
    ("ディスプレイ配置", ["arandr"]),
    ("マウスの速度", herdr("mouse-speed")),
    ("入力メソッド", ["fcitx5-configtool"]),
    ("テーマ・カーソル", ["lxappearance"]),
    ("マウス・キーボード (Logitech)", ["solaar"]),
    ("その他すべて (settings)", herdr("settings")),
]


class Panel:
    def __init__(self, popups, place, pointer, spawn):
        self.pop = popups()
        self.place, self.pointer, self.spawn = place, pointer, spawn
        self.ddc = None        # [(バス番号, モニタ名)]。調べるのが遅いので一度だけ
        self.timers = {}
        prov = Gtk.CssProvider()
        prov.load_from_data(CSS)
        Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov,
                                                 Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

    def bg(self, fn, then=None):
        """fn を別スレッドで実行し、窓がまだ開いていれば then(結果) を呼ぶ"""
        wins = self.pop.wins

        def done(r):
            if then and self.pop.wins is wins:
                then(r)
            return False

        threading.Thread(target=lambda: GLib.idle_add(done, fn()), daemon=True).start()

    def later(self, key, fn, ms=80):
        """スライダーの連続した変更をまとめる"""
        if key in self.timers:
            GLib.source_remove(self.timers.pop(key))

        def run():
            self.timers.pop(key, None)
            self.bg(fn)
            return False

        self.timers[key] = GLib.timeout_add(ms, run)

    def toggle(self):
        if self.pop.wins:
            self.pop.close()
            return
        w = self.pop.new_window()
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.get_style_context().add_class("qs")
        inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8, margin=12)
        box.add(inner)
        w.add(box)

        self.pop.wins = [w]
        tiles = Gtk.Grid(row_spacing=8, column_spacing=8, column_homogeneous=True)
        self._tile(tiles, 0, 0, "Wi-Fi",
                   lambda: out("nmcli", "radio", "wifi") == "enabled",
                   lambda on: out("nmcli", "radio", "wifi", "on" if on else "off"),
                   ["nm-connection-editor"])
        self._tile(tiles, 1, 0, "Bluetooth",
                   lambda: "Powered: yes" in out("bluetoothctl", "show"),
                   lambda on: out("bluetoothctl", "power", "on" if on else "off"),
                   ["blueman-manager"])
        self._tile(tiles, 0, 1, "通知オフ",
                   lambda: out("dunstctl", "is-paused") == "true",
                   lambda on: out("dunstctl", "set-paused", "true" if on else "false"), None)
        self._tile(tiles, 1, 1, "ミュート",
                   lambda: out("pamixer", "--get-mute") == "true",
                   lambda on: out("pamixer", "--mute" if on else "--unmute"),
                   ["pavucontrol"])
        inner.add(tiles)

        self._head(inner, "音量")
        self._slider(inner, "vol", lambda: int(out("pamixer", "--get-volume") or 0),
                     lambda v: out("pamixer", "--set-volume", str(v)))
        self._sinks(inner)

        self.bright = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        inner.add(self.bright)
        self.bg(self._find_ddc, self._add_brightness)

        self._head(inner, "設定")
        grid = Gtk.Grid(row_spacing=4, column_spacing=4, column_homogeneous=True)
        for i, (label, argv) in enumerate(ALL_SETTINGS):
            b = Gtk.Button(label=label)
            b.connect("clicked", lambda _b, a=argv: self._open(a))
            grid.attach(b, i % 2, i // 2, 1, 1)
        inner.add(grid)

        box.show_all()
        w.set_size_request(360, -1)
        g = Gdk.Display.get_default().get_monitor_at_point(*self.pointer()).get_geometry()
        self.place(w, g.x + g.width - 368, g.y + 36)  # 歯車 (バーの右端) の真下
        w.show()
        self.pop.grab()

    def _open(self, argv):
        self.pop.close()
        try:
            self.spawn(argv)
        except OSError as e:
            subprocess.run(["notify-send", "クイック設定", f"{argv[0]} を開けません: {e}"], check=False)

    def _head(self, box, text):
        lab = Gtk.Label(label=text, xalign=0)
        lab.get_style_context().add_class("qs-head")
        box.add(lab)

    def _tile(self, grid, x, y, label, get, put, more):
        row = Gtk.Box()
        b = Gtk.Button(label=label, hexpand=True)
        b.get_style_context().add_class("qs-tile")
        b.state = None

        def show(on):
            b.state = on
            ctx = b.get_style_context()
            (ctx.add_class if on else ctx.remove_class)("qs-on")

        def click(_b):
            if b.state is None:
                return
            want = not b.state
            show(want)
            self.bg(lambda: (put(want), get())[1], show)  # 実際の状態に合わせ直す

        b.connect("clicked", click)
        row.pack_start(b, True, True, 0)
        if more:
            m = Gtk.Button(label="›")
            m.get_style_context().add_class("qs-more")
            m.connect("clicked", lambda _m: self._open(more))
            row.pack_start(m, False, False, 0)
        grid.attach(row, x, y, 1, 1)
        self.bg(get, show)

    def _slider(self, box, key, get, put):
        s = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
        s.set_value_pos(Gtk.PositionType.RIGHT)
        s.set_digits(0)
        s.get_adjustment().set_page_increment(5)
        s.ready = False

        def init(v):
            s.set_value(v)
            s.ready = True

        s.connect("value-changed", lambda w: w.ready and self.later(
            key, lambda v=int(w.get_value()): put(v)))
        s.connect("scroll-event", self._wheel)
        box.add(s)
        self.bg(get, init)
        return s

    def _wheel(self, s, ev):
        ok, _dx, dy = ev.get_scroll_deltas()
        if not ok:
            dy = {Gdk.ScrollDirection.UP: -1, Gdk.ScrollDirection.DOWN: 1}.get(ev.direction, 0)
        s.set_value(s.get_value() - dy * 5)
        return True

    def _sinks(self, box):
        holder = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        box.add(holder)

        def get():
            try:
                sinks = json.loads(out("pactl", "-f", "json", "list", "sinks") or "[]")
            except ValueError:
                sinks = []
            return out("pactl", "get-default-sink"), [(s["name"], s["description"]) for s in sinks]

        def show(r):
            current, sinks = r
            group = None
            for name, desc in sinks:
                b = Gtk.RadioButton.new_with_label_from_widget(group, desc)
                b.get_child().set_ellipsize(3)
                b.get_child().set_max_width_chars(38)
                group = group or b
                b.set_active(name == current)
                b.connect("toggled", lambda w, n=name: w.get_active() and self.bg(
                    lambda: out("pactl", "set-default-sink", n)))
                holder.add(b)
            holder.show_all()

        self.bg(get, show)

    # 輝度 (DDC/CI)
    def _find_ddc(self):
        if self.ddc is None:
            text = out("ddcutil", "detect", "--brief", timeout=15)
            found = []
            for block in re.split(r"\n\s*\n", text):
                bus = re.search(r"/dev/i2c-(\d+)", block)
                name = re.search(r"Monitor:\s*(.+)", block)
                if block.startswith("Display") and bus:
                    parts = (name[1] if name else "").split(":")
                    found.append((bus[1], parts[1].strip() if len(parts) > 1 else "モニタ"))
            if found:  # 見つからないときは次に開いたとき調べ直す
                self.ddc = found
            return found
        return self.ddc

    def _add_brightness(self, displays):
        for bus, name in displays:
            self._head(self.bright, f"輝度 ({name})")

            def get(bus=bus):
                m = re.search(r"C (\d+) (\d+)", out("ddcutil", "--bus", bus, "getvcp", "10", "--brief"))
                return int(m[1]) if m else 50

            self._slider(self.bright, f"b{bus}", get, lambda v, bus=bus: out(
                "ddcutil", "--bus", bus, "setvcp", "10", str(max(1, v)), "--noverify"))
        self.bright.show_all()
