"""CLaunch 風の選択式ランチャー (GTK3 / X11)。使い方は default.nix の先頭を参照。

登録は ~/.config/claunch/items.json:
  {"pages": [{"name": "1", "items": [項目, ...]}]}
  項目 = {"name", "path", "args"?, "dir"?, "icon"?, "pos"?, "type": "submenu"?, "items"?}
ページ直下の項目は pos (0〜19) の位置に固定、サブメニューの中は並び順。
"""

import json
import os
import re
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import threading
from pathlib import Path
from urllib.parse import unquote, urlparse

# このプログラムのためだけの変数。起動するアプリには渡さない
CHILD_ENV = {k: v for k, v in os.environ.items()
             if k not in ("GI_TYPELIB_PATH", "GSETTINGS_SCHEMA_DIR", "CLAUNCH_GIO")}

RUNTIME = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp"))
SOCK = RUNTIME / "claunch.sock"
CHORD_SOCK = "/run/mouse-chord/socket"
CONF = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "claunch"
ITEMS = CONF / "items.json"
HERDR = Path.home() / ".config/qtile/herdr_settings.sh"  # 端末で動くアプリはここで開く

COLS, ROWS, CELL, ICON = 5, 4, 48, 32
HOVER_MS = 250  # サブメニューが開くまで (CLaunch の AutoMenuDelay)
DND_ITEM = "application/x-claunch-item"
WINPATH = re.compile(r"^([A-Za-z]:[\\/]|shell:)")


def send_command(cmd):
    try:
        with socket.socket(socket.AF_UNIX) as s:
            s.connect(str(SOCK))
            s.sendall(cmd.encode())
        return True
    except OSError:
        return False


COMMAND = sys.argv[1] if len(sys.argv) > 1 else "toggle"
if __name__ == "__main__":
    if COMMAND not in ("toggle", "panel", "daemon", "add") or (COMMAND == "add" and len(sys.argv) < 3):
        sys.exit("usage: claunch [toggle|panel|daemon|add <パスか URL>...]")
    if COMMAND == "add":
        ADD = [a if urlparse(a).scheme else os.path.abspath(a) for a in sys.argv[2:]]
        message = "add\n" + "\n".join(ADD)
    else:
        message = "ping" if COMMAND == "daemon" else COMMAND
    if send_command(message):
        sys.exit(0)  # もう常駐している

import gi  # noqa: E402

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GdkPixbuf, Gio, GLib, Gtk  # noqa: E402

CSS = b"""
.cl-panel { background: #f0f0f0; border: 1px solid #8a8a8a; }
.cl-caption { background: #d5dde5; color: #202020; font-size: 9pt; padding: 1px 4px; }
.cl-cell { border: 1px solid transparent; padding: 1px; color: #101010; font-size: 9pt; }
.cl-cell:hover { background: linear-gradient(#f4faff, #c9e2f8); border-color: #7aa7d0;
  box-shadow: inset 1px 1px #ffffff; }
.cl-cell:active { background: #b4cfe6; border-color: #5b86ad; padding: 2px 0 0 2px;
  box-shadow: inset 2px 2px 2px rgba(0, 0, 0, 0.3); }
.cl-cell.cl-drop { background: #ffe3b0; border-color: #d08a20; }
.cl-caption button { padding: 0 6px; min-height: 18px; }
.cl-tab { padding: 1px 8px; min-height: 18px; }
"""


# ---- データ ----------------------------------------------------------------

def load():
    try:
        data = json.loads(ITEMS.read_text())
    except FileNotFoundError:
        data = {}
    if not data.get("pages"):
        data["pages"] = [{"name": "1", "items": []}]
    for page in data["pages"]:
        fix_positions(page["items"])
    return data


def fix_positions(items):
    """pos が無い・重なる・範囲外の項目を空いている所へ置く"""
    used = set()
    for it in items:
        p = it.get("pos")
        if not isinstance(p, int) or p < 0 or p >= COLS * ROWS or p in used:
            p = next((i for i in range(COLS * ROWS) if i not in used
                      and all(o.get("pos") != i for o in items if o is not it)), None)
            if p is None:
                it.pop("pos", None)  # 満杯。データは残す
                continue
            it["pos"] = p
        used.add(p)


def save(data):
    CONF.mkdir(parents=True, exist_ok=True)
    if ITEMS.exists():
        shutil.copy2(ITEMS, ITEMS.with_suffix(".json.bak"))
    tmp = ITEMS.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2))
    os.replace(tmp, ITEMS)


def add_uris(data, uris):
    """空いている所へ登録する (一杯なら次のページ)。登録した名前を返す"""
    names = []
    for u in uris:
        it = item_from_uri(u)
        if not it:
            continue
        for page in data["pages"]:
            used = {i.get("pos") for i in page["items"]}
            pos = next((p for p in range(COLS * ROWS) if p not in used), None)
            if pos is not None:
                break
        else:
            page, pos = {"name": str(len(data["pages"]) + 1), "items": []}, 0
            data["pages"].append(page)
        it["pos"] = pos
        page["items"].append(it)
        names.append(it["name"])
    if names:
        save(data)
    return names


def is_sub(it):
    return it.get("type") == "submenu"


def desktop_info(path):
    """"app:<ID>.desktop" か .desktop ファイルのパスから DesktopAppInfo を得る。
    Nix の更新でパスが変わるので、インストール済みアプリは ID で覚える"""
    try:
        if path.startswith("app:"):
            return Gio.DesktopAppInfo.new(path[4:])
        if path.endswith(".desktop") and os.path.isfile(path):
            return Gio.DesktopAppInfo.new_from_filename(path)
    except TypeError:
        pass
    return None


def supported(it):
    path = it.get("path", "")
    if path.startswith("app:"):
        return desktop_info(path) is not None
    return is_sub(it) or bool(path) and not WINPATH.match(path)


def app_item(info):
    return {"name": info.get_display_name(), "path": "app:" + info.get_id()}


def item_from_uri(uri):
    uri = uri.strip()
    u = urlparse(uri)
    if u.scheme == "file":
        path = unquote(u.path)
        if path.endswith(".desktop"):
            info = desktop_info(path)
            if info:
                same = desktop_info("app:" + os.path.basename(path))
                if same and os.path.realpath(same.get_filename()) == os.path.realpath(path):
                    return app_item(same)
                return {"name": info.get_display_name(), "path": path}
        return {"name": Path(path).stem if os.path.isfile(path) else Path(path).name or path,
                "path": path}
    if u.scheme:
        return {"name": u.netloc or uri, "path": uri}
    if uri.startswith("/"):
        return item_from_uri("file://" + uri)
    return None


# ---- 起動 ------------------------------------------------------------------

def spawn(argv, cwd=None):
    if cwd and not os.path.isdir(cwd):
        cwd = None
    p = subprocess.Popen(argv, cwd=cwd, env=CHILD_ENV, start_new_session=True,
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)
    threading.Thread(target=p.wait, daemon=True).start()  # ゾンビを残さない


def launch(it):
    path = os.path.expanduser(it["path"])
    args = shlex.split(it.get("args", ""))
    cwd = os.path.expanduser(it["dir"]) if it.get("dir") else None
    info = desktop_info(path)
    if info and info.get_boolean("Terminal") and HERDR.exists():
        cmd = re.sub(r"%[a-zA-Z]", "", info.get_commandline() or "")
        spawn([str(HERDR), *shlex.split(cmd), *args])
    elif info:
        path = info.get_filename()
        spawn([os.environ.get("CLAUNCH_GIO", "gio"), "launch", path, *args], cwd)
    elif path.lower().endswith((".exe", ".bat")) and os.path.isfile(path):
        spawn(["wine", path, *args], cwd or os.path.dirname(path))
    elif os.path.isabs(path):
        if os.path.isfile(path) and os.access(path, os.X_OK):
            spawn([path, *args], cwd or os.path.dirname(path))
        else:
            spawn(["xdg-open", path])
    elif urlparse(path).scheme:
        spawn(["xdg-open", path])
    else:
        spawn([path, *args], cwd or str(Path.home()))


# ---- アイコン --------------------------------------------------------------

_icons = {}


def steam_icon(appid):
    base = Path.home() / ".local/share/Steam/appcache/librarycache" / appid
    for f in sorted(base.glob("*.jpg")):
        if re.fullmatch(r"[0-9a-f]{40}", f.stem):
            return str(f)
    return None


def icon_source(it):
    if it.get("icon"):
        return os.path.expanduser(it["icon"])
    path = os.path.expanduser(it.get("path", ""))
    if is_sub(it):
        return "folder"
    if not supported(it):
        return "application-x-executable"
    m = re.match(r"steam://rungameid/(\d+)", path)
    if m:
        return steam_icon(m[1]) or "steam"
    if path.startswith("trash:"):
        return "user-trash"
    info = desktop_info(path)
    if info:
        g = info.get_icon()
        return g.to_string() if g else "application-x-executable"
    if os.path.isdir(path):
        return "folder"
    if os.path.isfile(path):
        ctype, _ = Gio.content_type_guess(path, None)
        return Gio.content_type_get_icon(ctype).to_string()
    if urlparse(path).scheme:
        return "web-browser"
    return path


def icon_pixbuf(it):
    src = icon_source(it)
    if src in _icons:
        return _icons[src]
    pb = None
    theme = Gtk.IconTheme.get_default()
    try:
        if os.path.isabs(src):
            pb = GdkPixbuf.Pixbuf.new_from_file_at_size(src, ICON, ICON)
        else:
            info = theme.lookup_by_gicon(Gio.Icon.new_for_string(src), ICON,
                                         Gtk.IconLookupFlags.FORCE_SIZE)
            pb = info.load_icon() if info else None
    except GLib.Error:
        pass
    if pb is None:
        try:
            pb = theme.load_icon("application-x-executable", ICON, Gtk.IconLookupFlags.FORCE_SIZE)
        except GLib.Error:
            pb = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, True, 8, ICON, ICON)
            pb.fill(0x888888FF)
    _icons[src] = pb
    return pb


def notify_added(names):
    text = "、".join(names) + " を追加しました" if names else "追加できるものがありませんでした"
    try:
        spawn(["notify-send", "CLaunch", text])
    except OSError:
        print(text)


# ---- 窓 --------------------------------------------------------------------

def pointer():
    _, x, y = Gdk.Display.get_default().get_default_seat().get_pointer().get_position()
    return x, y


def place(win, x, y):
    """(x, y) を左上にして、そのモニタからはみ出さない所に置く"""
    g = Gdk.Display.get_default().get_monitor_at_point(*pointer()).get_geometry()
    _, size = win.get_preferred_size()
    x = max(g.x, min(x, g.x + g.width - size.width))
    y = max(g.y, min(y, g.y + g.height - size.height))
    win.move(int(x), int(y))


class Popups:
    """WM に管理されない窓の組。外側クリックと Esc で閉じるためにマウスとキーを掴む"""

    def __init__(self):
        self.wins = []
        self.extra = []  # 一緒に閉じる窓 (アプリ一覧)
        self.pinned = False
        self._retry = 0

    def new_window(self):
        w = Gtk.Window(type=Gtk.WindowType.POPUP)
        w.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.KEY_PRESS_MASK)
        w.connect("button-press-event", self._press)
        w.connect("key-press-event", self._key)
        return w

    def grab(self, tries=200):
        """左+右で開いたときは、左を離すまで元のアプリが掴んでいるので、取れるまで試す"""
        self.cancel_retry()
        if not self.wins or self.pinned:
            return
        seat = Gdk.Display.get_default().get_default_seat()
        st = seat.grab(self.wins[0].get_window(), Gdk.SeatCapabilities.ALL, True, None, None, None)
        if st != Gdk.GrabStatus.SUCCESS and tries > 0:
            self._retry = GLib.timeout_add(15, self._again, tries - 1)

    def _again(self, tries):
        self._retry = 0
        self.grab(tries)
        return False

    def cancel_retry(self):
        if self._retry:
            GLib.source_remove(self._retry)
            self._retry = 0

    def ungrab(self):
        self.cancel_retry()
        Gdk.Display.get_default().get_default_seat().ungrab()

    def close(self):
        if self.wins:
            self.ungrab()
        for w in self.extra + self.wins[::-1]:
            w.destroy()
        self.wins, self.extra = [], []
        self.pinned = False

    def _press(self, _w, ev):
        for w in self.wins + self.extra:
            x, y = w.get_position()
            a = w.get_allocation()
            if x <= ev.x_root < x + a.width and y <= ev.y_root < y + a.height:
                return False
        if not self.pinned:
            self.close()
        return True

    def _key(self, _w, ev):
        if ev.keyval == Gdk.KEY_Escape:
            self.close()
            return True
        return False


class Launcher(Popups):
    def __init__(self):
        super().__init__()
        self.data = load()
        self.page = 0
        self.origin = (0, 0)
        self.pressed = None       # 左ボタンを押しているボタン
        self.drag = None          # (元のリスト, 項目)
        self.lists = []           # wins と並ぶ、各窓が見せているリスト
        self._hover = 0
        self._dialog = False
        self.picker = None        # アプリ一覧を出しているとき {"query", "dest"}

    # 開閉
    def toggle(self):
        if self._dialog:
            return
        if self.wins:
            self.close()
            return
        self.data = load()  # 手で編集されていても反映する
        self.page = min(self.page, len(self.data["pages"]) - 1)
        self.picker = None
        x, y = pointer()
        self.origin = (x - COLS * (CELL + 2) // 2, y - ROWS * (CELL + 2) // 2)
        self.show_root()

    def add(self, uris):
        """claunch add から"""
        if not self.wins and not self._dialog:
            self.data = load()
        notify_added(add_uris(self.data, uris))
        self.reopen()

    def show_root(self):
        self.close()
        items = self.data["pages"][self.page]["items"]
        w = self.new_window()
        box = self._frame(w)
        bar = Gtk.Box()
        bar.get_style_context().add_class("cl-caption")
        bar.pack_start(Gtk.Label(label="CLaunch", xalign=0), True, True, 0)
        pin = Gtk.ToggleButton(label="ピン")
        pin.set_tooltip_text("開いたままにする (他の窓からドロップして登録できます)")
        pin.set_active(self.pinned)
        pin.connect("toggled", self._toggle_pin)
        bar.pack_end(pin, False, False, 0)
        self.pin = pin
        plus = Gtk.Button(label="＋")
        plus.set_tooltip_text("アプリを追加")
        plus.connect("clicked", lambda _b: GLib.idle_add(self.toggle_picker))
        bar.pack_end(plus, False, False, 2)
        box.pack_start(bar, False, False, 0)
        if len(self.data["pages"]) > 1:
            tabs = Gtk.Box()
            for i, p in enumerate(self.data["pages"]):
                b = Gtk.Button(label=p["name"])
                b.get_style_context().add_class("cl-tab")
                b.connect("clicked", lambda _b, i=i: self._set_page(i))
                tabs.pack_start(b, False, False, 0)
            box.pack_start(tabs, False, False, 0)
        grid = Gtk.Grid()
        at = {it["pos"]: it for it in items if "pos" in it}
        for pos in range(COLS * ROWS):
            grid.attach(self._cell(0, items, at.get(pos), pos), pos % COLS, pos // COLS, 1, 1)
        box.pack_start(grid, False, False, 0)
        w.connect("scroll-event", self._scroll)
        w.add_events(Gdk.EventMask.SCROLL_MASK)
        box.show_all()
        place(w, *self.origin)
        w.show()
        self.wins, self.lists = [w], [items]
        if self.picker:
            self._show_picker()
        self.grab()

    def _frame(self, w):
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        box.get_style_context().add_class("cl-panel")
        w.add(box)
        return box

    def close(self):
        self._cancel_hover()
        super().close()
        self.lists = []

    def close_from(self, level):
        for w in self.wins[level:][::-1]:
            w.destroy()
        del self.wins[level:], self.lists[level:]

    def open_sub(self, level, it, cell):
        """level 番目の窓の項目 it のサブメニューを、右隣に出す"""
        if len(self.lists) > level + 1 and self.lists[level + 1] is it["items"]:
            return
        self.close_from(level + 1)
        w = self.new_window()
        box = self._frame(w)
        col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        for i, sub in enumerate(it["items"]):
            col.pack_start(self._cell(level + 1, it["items"], sub, i), False, False, 0)
        if not it["items"] or self.drag:  # 末尾に落とす所
            col.pack_start(self._cell(level + 1, it["items"], None, len(it["items"])), False, False, 0)
        g = Gdk.Display.get_default().get_monitor_at_point(*pointer()).get_geometry()
        sc = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER, propagate_natural_height=True,
                                propagate_natural_width=True, max_content_height=g.height - 40)
        sc.add(col)
        box.pack_start(sc, True, True, 0)
        box.show_all()
        _, cx, cy = cell.get_window().get_origin()
        a = cell.get_allocation()
        base = self.wins[level]
        bx, _ = base.get_position()
        bw = base.get_allocation().width
        _, size = w.get_preferred_size()
        x = bx + bw if level else cx + a.width
        if x + size.width > g.x + g.width:
            x = (bx if level else cx) - size.width
        place(w, x, cy)
        w.show()
        self.wins.append(w)
        self.lists.append(it["items"])

    # アプリの一覧
    def toggle_picker(self, dest=None):
        """dest = (窓の段, リスト, 位置)。無ければ今のページの空いている所へ足す"""
        self.picker = None if self.picker and dest is None else {"query": "", "dest": dest}
        self.show_root()  # 検索のキー入力を受けるため、ピンは外れる
        return False

    def _show_picker(self):
        w = self.new_window()
        box = self._frame(w)
        head = Gtk.Label(xalign=0)
        head.get_style_context().add_class("cl-caption")
        box.pack_start(head, False, False, 0)
        col = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        sc = Gtk.ScrolledWindow(hscrollbar_policy=Gtk.PolicyType.NEVER)
        sc.add(col)
        sc.set_size_request(260, 420)
        box.pack_start(sc, True, True, 0)
        rows = []
        infos = {i.get_id(): i for i in Gio.AppInfo.get_all() if i.should_show() and i.get_id()}
        for info in sorted(infos.values(), key=lambda i: i.get_display_name().lower()):
            it = app_item(info)
            row = self._app_row(it)
            words = [it["name"], info.get_id(), info.get_executable() or "", *(info.get_keywords() or [])]
            rows.append((" ".join(words).lower(), row))
            col.pack_start(row, False, False, 0)

        def apply_filter():
            q = self.picker["query"]
            head.set_text(f"検索: {q}" if q else "アプリを追加 (クリックかドラッグ / 入力で検索)")
            for text, row in rows:
                row.set_visible(all(p in text for p in q.lower().split()))

        self.picker["filter"] = apply_filter
        box.show_all()
        apply_filter()
        g = Gdk.Display.get_default().get_monitor_at_point(*pointer()).get_geometry()
        bx, by = self.wins[0].get_position()
        _, size = w.get_preferred_size()
        x = bx - size.width  # サブメニューは右に開くので左に出す
        place(w, x if x >= g.x else bx + self.wins[0].get_preferred_size()[1].width, by)
        w.show()
        self.extra = [w]

    def _app_row(self, it):
        ev = Gtk.EventBox()
        row = Gtk.Box(spacing=6)
        row.get_style_context().add_class("cl-cell")
        row.pack_start(Gtk.Image.new_from_pixbuf(icon_pixbuf(it)), False, False, 4)
        lab = Gtk.Label(label=it["name"], xalign=0)
        lab.set_max_width_chars(28)
        lab.set_ellipsize(3)
        row.pack_start(lab, True, True, 0)
        ev.add(row)
        ev.set_tooltip_text(it["path"][4:])
        ev.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.BUTTON_RELEASE_MASK
                      | Gdk.EventMask.ENTER_NOTIFY_MASK | Gdk.EventMask.LEAVE_NOTIFY_MASK)
        self._drag_source(ev, None, it)
        ev.connect("enter-notify-event", lambda w, _e: w.get_child().set_state_flags(
            Gtk.StateFlags.PRELIGHT, False))
        ev.connect("leave-notify-event", self._leave)
        ev.connect("button-press-event", self._app_press)
        ev.connect("button-release-event", self._app_release, it)
        return ev

    def _app_press(self, w, ev):
        if ev.button == 1:
            self.pressed, self.press_at = w, (ev.x_root, ev.y_root)
            w.get_child().set_state_flags(Gtk.StateFlags.ACTIVE, False)
        return False

    def _app_release(self, w, ev, it):
        if ev.button == 1:
            self.pressed = None
        w.get_child().unset_state_flags(Gtk.StateFlags.ACTIVE)
        a = w.get_allocation()
        if ev.button != 1 or self.drag or not (0 <= ev.x < a.width and 0 <= ev.y < a.height):
            return False
        level, items, index = self.picker["dest"] or (0, self.data["pages"][self.page]["items"], -1)
        if level == 0 and self._free(items) is None:
            return True
        if level == 0 and index < 0:
            index = self._free(items)
        self.insert(level, items, None, index, dict(it))
        self.picker["dest"] = None  # 続けて足すぶんは空いている所へ
        save(self.data)
        GLib.idle_add(self.reopen)
        return True

    def _key(self, w, ev):
        if self.picker and self.extra:
            q = self.picker["query"]
            ch = Gdk.keyval_to_unicode(ev.keyval)
            if ev.keyval == Gdk.KEY_Escape and q:
                self.picker["query"] = ""
            elif ev.keyval == Gdk.KEY_BackSpace:
                self.picker["query"] = q[:-1]
            elif ch >= 32 and ch != 127 and not ev.state & (Gdk.ModifierType.CONTROL_MASK
                                                           | Gdk.ModifierType.MOD1_MASK
                                                           | Gdk.ModifierType.MOD4_MASK):
                self.picker["query"] = q + chr(ch)
            else:
                return super()._key(w, ev)
            self.picker["filter"]()
            return True
        return super()._key(w, ev)

    def new_window(self):
        w = super().new_window()
        w.add_events(Gdk.EventMask.POINTER_MOTION_MASK | Gdk.EventMask.BUTTON_RELEASE_MASK)
        w.connect("motion-notify-event", self._window_motion)
        w.connect("button-release-event", self._window_release)
        return w

    def _window_motion(self, _w, ev):
        """速く動かして最初の動きでボタンの外へ出ると GTK はドラッグを始めないので、ここで始める"""
        src = self.pressed
        if src is None or self.drag or self.pinned or not ev.state & Gdk.ModifierType.BUTTON1_MASK:
            return False
        x, y = self.press_at
        if src.drag_check_threshold(int(x), int(y), int(ev.x_root), int(ev.y_root)):
            src.drag_begin_with_coordinates(src.drag_source_get_target_list(),
                                            Gdk.DragAction.MOVE, 1, ev, -1, -1)
        return False

    def _press(self, w, ev):
        """外側なら全部閉じる。窓の中なら、その窓から開いたサブメニューを閉じる
        (項目の上では、ドラッグかもしれないので離したときに閉じる)"""
        if super()._press(w, ev):
            return True
        if not self.pressed:
            self._cancel_hover()
            self.close_from((self.wins.index(w) if w in self.wins else 0) + 1)
        return False

    def _window_release(self, _w, ev):
        if ev.button == 1 and self.pressed:
            self.pressed.get_child().unset_state_flags(Gtk.StateFlags.ACTIVE)
            self.pressed = None
        return False

    def _drag_source(self, ev, items, it):
        ev.drag_source_set(Gdk.ModifierType.BUTTON1_MASK,
                           [Gtk.TargetEntry.new(DND_ITEM, Gtk.TargetFlags.SAME_APP, 0)],
                           Gdk.DragAction.MOVE)
        ev.drag_source_set_icon_pixbuf(icon_pixbuf(it))
        ev.connect("drag-begin", self._drag_begin, items, it)
        ev.connect("drag-data-get", lambda _w, _c, sel, _i, _t:
                   sel.set(Gdk.Atom.intern(DND_ITEM, False), 8, b"1"))
        ev.connect("drag-failed", lambda *_: True)
        ev.connect("drag-end", self._drag_end)

    # 項目
    def _cell(self, level, items, it, index):
        ev = Gtk.EventBox()
        ev.add_events(Gdk.EventMask.BUTTON_PRESS_MASK | Gdk.EventMask.BUTTON_RELEASE_MASK
                      | Gdk.EventMask.ENTER_NOTIFY_MASK | Gdk.EventMask.LEAVE_NOTIFY_MASK)
        row = Gtk.Box(spacing=6)
        row.get_style_context().add_class("cl-cell")
        if it:
            img = Gtk.Image.new_from_pixbuf(icon_pixbuf(it))
            if not supported(it):
                img.set_opacity(0.35)
                ev.set_tooltip_text(f"{it['name']}\n未対応: {it.get('path', '')}")
            else:
                ev.set_tooltip_text(it["name"])
            row.pack_start(img, level == 0, level == 0, 0 if level == 0 else 4)
            if level:
                lab = Gtk.Label(label=it["name"], xalign=0)
                lab.set_max_width_chars(36)
                lab.set_ellipsize(3)
                if not supported(it):
                    lab.set_opacity(0.45)
                row.pack_start(lab, True, True, 0)
                if is_sub(it):
                    row.pack_end(Gtk.Label(label="▸"), False, False, 4)
            ev.connect("button-release-event", self._release, level, items, it)
            self._drag_source(ev, items, it)
        ev.set_size_request(CELL if level == 0 else 180, CELL if level == 0 else ICON + 6)
        ev.add(row)
        ev.connect("button-press-event", self._cell_press, level, items, it, index)
        ev.connect("enter-notify-event", self._enter, level, it)
        ev.connect("leave-notify-event", self._leave)
        ev.drag_dest_set(Gtk.DestDefaults(0),
                         [Gtk.TargetEntry.new(DND_ITEM, Gtk.TargetFlags.SAME_APP, 0),
                          Gtk.TargetEntry.new("text/uri-list", 0, 1),
                          Gtk.TargetEntry.new("text/plain", 0, 2)],
                         Gdk.DragAction.MOVE | Gdk.DragAction.COPY | Gdk.DragAction.LINK)
        ev.connect("drag-motion", self._drag_motion, level, it)
        ev.connect("drag-leave", lambda w, *_: w.get_child().get_style_context().remove_class("cl-drop"))
        ev.connect("drag-drop", self._drag_drop)
        ev.connect("drag-data-received", self._drag_received, level, items, it, index)
        return ev

    def _cell_press(self, w, ev, level, items, it, index):
        if ev.button == 3:
            self._cancel_hover()
            self.close_from(level + 1)
            self._menu(ev, level, items, it, index)
            return True
        if ev.button == 1:
            if it:
                self.pressed, self.press_at = w, (ev.x_root, ev.y_root)
                w.get_child().set_state_flags(Gtk.StateFlags.ACTIVE, False)
        return False  # 空きマスは _press が閉じる

    def _release(self, w, ev, level, items, it):
        if ev.button == 1:
            self.pressed = None
            w.get_child().unset_state_flags(Gtk.StateFlags.ACTIVE)
        a = w.get_allocation()
        if ev.button != 1 or self.drag or not (0 <= ev.x < a.width and 0 <= ev.y < a.height):
            return False
        if not is_sub(it):
            self._cancel_hover()
            self.close_from(level + 1)
        if is_sub(it):
            if level == 0 and len(self.lists) > 1 and self.lists[1] is it["items"]:
                self.close_from(1)  # 開いているものをもう一度押したら閉じる
            else:
                self.open_sub(level, it, w)
        elif supported(it):
            if not self.pinned:
                self.close()
            try:
                launch(it)
            except (OSError, ValueError) as e:
                self._dialog_run(lambda: self._error(f"{it['name']} を起動できません\n{e}"))
        else:
            self._dialog_run(lambda: self._edit(it))
        return True

    def _cancel_hover(self):
        if self._hover:
            GLib.source_remove(self._hover)
            self._hover = 0

    def _enter(self, w, _ev, level, it):
        self._cancel_hover()
        row = w.get_child()
        if it:
            row.set_state_flags(Gtk.StateFlags.PRELIGHT, False)
            if self.pressed is w:
                row.set_state_flags(Gtk.StateFlags.ACTIVE, False)
        # 最初の窓のサブメニューはクリックで開く。サブメニューの中ではマウスを乗せれば開く
        if level > 0 and not self.drag:
            self._hover = GLib.timeout_add(HOVER_MS, self._hovered, w, level, it)

    def _leave(self, w, ev):
        self._cancel_hover()
        if ev.mode != Gdk.CrossingMode.GRAB:
            w.get_child().unset_state_flags(Gtk.StateFlags.PRELIGHT | Gtk.StateFlags.ACTIVE)

    def _hovered(self, w, level, it):
        self._hover = 0
        if level >= len(self.wins) or not w.get_realized():
            return False
        if it and is_sub(it):
            self.open_sub(level, it, w)
        else:
            self.close_from(level + 1)
        return False

    # ページ
    def _set_page(self, i):
        self.page = i % len(self.data["pages"])
        pinned = self.pinned
        self.show_root()
        self._set_pinned(pinned)

    def _scroll(self, _w, ev):
        if len(self.data["pages"]) > 1 and ev.direction in (Gdk.ScrollDirection.UP, Gdk.ScrollDirection.DOWN):
            self._set_page(self.page + (1 if ev.direction == Gdk.ScrollDirection.DOWN else -1))
        return True

    def _toggle_pin(self, b):
        self._cancel_hover()
        self.close_from(1)
        if b.get_active() and self.picker:
            self.picker = None
            for w in self.extra:
                w.destroy()
            self.extra = []
        self._set_pinned(b.get_active())

    def _set_pinned(self, on):
        self.pinned = on
        if on:
            self.ungrab()
        else:
            self.grab()

    # ドラッグ
    def _drag_begin(self, w, _ctx, items, it):
        self._cancel_hover()
        self.pressed = None
        w.get_child().unset_state_flags(Gtk.StateFlags.PRELIGHT | Gtk.StateFlags.ACTIVE)
        self.drag = (items, it)

    def _drag_end(self, *_):
        self.drag = None
        GLib.idle_add(self.reopen)

    def reopen(self):
        """編集結果を反映して描き直す"""
        if self.wins and not self._dialog:
            pinned = self.pinned
            self.show_root()
            if pinned:
                self.pin.set_active(True)
        return False

    def _drag_motion(self, w, ctx, _x, _y, time, level, it):
        w.get_child().get_style_context().add_class("cl-drop")
        if it and is_sub(it) and not (self.drag and self.drag[1] is it) and not self._hover \
                and not (len(self.lists) > level + 1 and self.lists[level + 1] is it["items"]):
            self._hover = GLib.timeout_add(HOVER_MS * 2, self._hovered, w, level, it)
        ok = ctx.get_suggested_action()
        if self.drag:
            ok = Gdk.DragAction.MOVE
        Gdk.drag_status(ctx, ok, time)
        return True

    def _drag_drop(self, w, ctx, _x, _y, time):
        self._cancel_hover()
        names = [t.name() for t in ctx.list_targets()]
        for t in (DND_ITEM, "text/uri-list", "text/plain"):
            if t in names:
                w.drag_get_data(ctx, Gdk.Atom.intern(t, False), time)
                return True
        return False

    def _drag_received(self, _w, ctx, _x, _y, sel, info, time, level, items, it, index):
        done = False
        if info == 0 and self.drag:
            src, moving = self.drag
            if src is None:  # アプリ一覧から。一覧の項目はそのまま残す
                moving = dict(moving)
                src = [moving]
            done = self.move(src, moving, level, items, it, index)
        elif info in (1, 2):
            uris = sel.get_uris() if info == 1 else (sel.get_text() or "").splitlines()
            new = [n for n in (item_from_uri(u) for u in uris if u.strip()) if n]
            for k, n in enumerate(new):
                self.insert(level, items, it if k == 0 else None, index, n)
            done = bool(new)
        if done:
            save(self.data)
        Gtk.drag_finish(ctx, done, False, time)
        if done:
            GLib.idle_add(self.reopen)

    @staticmethod
    def contains(it, target):
        """項目 it の中 (子孫) に target のリストがあるか"""
        return is_sub(it) and (it["items"] is target
                               or any(Launcher.contains(c, target) for c in it["items"]))

    def move(self, src, moving, level, items, it, index):
        if it is moving:
            return False
        into = it is not None and is_sub(it) and not is_sub(moving)
        dest = it["items"] if into else items
        if self.contains(moving, dest):
            return False  # 自分の中へは入れられない
        if not into and level == 0 and src is items:  # ページ内: 入れ替え
            if it is not None:
                it["pos"] = moving.get("pos")
            moving["pos"] = index
            return True
        if not into and level == 0 and it is None and self._free(items) is None:
            return False
        if not into and level == 0 and it is not None and self._free(items) is None:
            return False
        old = next(i for i, x in enumerate(src) if x is moving)
        del src[old]
        if dest is src and old < index:
            index -= 1
        self.insert(level, items, it, index, moving)
        return True

    @staticmethod
    def _free(items):
        used = {i.get("pos") for i in items}
        return next((p for p in range(COLS * ROWS) if p not in used), None)

    def insert(self, level, items, it, index, new):
        """index の所へ new を入れる。it がサブメニューならその中へ"""
        new.pop("pos", None)
        if it is not None and is_sub(it) and not is_sub(new):
            it["items"].append(new)
        elif level == 0:
            taken = any(i.get("pos") == index for i in items)
            pos = self._free(items) if taken else index
            if pos is not None:
                new["pos"] = pos
            items.append(new)
        else:
            items.insert(index, new)

    # 右クリック
    def _menu(self, ev, level, items, it, index):
        m = Gtk.Menu()

        def add(label, fn):
            i = Gtk.MenuItem(label=label)
            i.connect("activate", lambda _i: GLib.idle_add(self._dialog_run, fn))
            m.append(i)

        if it:
            add("プロパティ (名前・アイコンなど)…", lambda: self._edit(it))
            if it.get("path") and os.path.exists(os.path.expanduser(it["path"])):
                add("保存場所を開く", lambda: spawn(
                    ["xdg-open", os.path.dirname(os.path.expanduser(it["path"]))]))
            add("削除…", lambda: self._delete(items, it))
            m.append(Gtk.SeparatorMenuItem())
        app = Gtk.MenuItem(label="アプリを追加…")
        app.connect("activate", lambda _i: GLib.idle_add(self.toggle_picker, (level, items, index)))
        m.append(app)
        add("ファイルを追加…", lambda: self._choose(level, items, index, False))
        add("フォルダを追加…", lambda: self._choose(level, items, index, True))
        add("URL・コマンドを追加…", lambda: self._new(level, items, index, {"name": "", "path": ""}))
        add("サブメニューを追加…", lambda: self._new(
            level, items, index, {"name": "サブメニュー", "type": "submenu", "items": []}))
        m.append(Gtk.SeparatorMenuItem())
        page = self.data["pages"][self.page]
        add("ページを追加…", self._add_page)
        add("ページの名前を変更…", lambda: self._ask_name(page))
        if len(self.data["pages"]) > 1 and not page["items"]:
            add("この空のページを削除", self._del_page)
        m.connect("deactivate", lambda _m: GLib.timeout_add(50, self._regrab))
        m.attach_to_widget(self.wins[0], None)
        m.show_all()
        m.popup_at_pointer(ev)

    def _regrab(self):
        if self.wins and not self._dialog:
            self.grab()
        return False

    def _dialog_run(self, fn):
        """パネルを閉じてからダイアログを出し、終わったら同じ場所に出し直す"""
        pinned, was_open = self.pinned, bool(self.wins)
        self._dialog = True
        self.close()
        try:
            fn()
        finally:
            self._dialog = False
        if was_open:
            self.show_root()
            if pinned:
                self.pin.set_active(True)
        return False

    def _error(self, text):
        d = Gtk.MessageDialog(message_type=Gtk.MessageType.ERROR, buttons=Gtk.ButtonsType.OK, text=text)
        d.run()
        d.destroy()

    def _form(self, title, fields):
        d = Gtk.Dialog(title=title)
        d.add_buttons("キャンセル", Gtk.ResponseType.CANCEL, "OK", Gtk.ResponseType.OK)
        d.set_default_response(Gtk.ResponseType.OK)
        grid = Gtk.Grid(row_spacing=6, column_spacing=8, margin=12)
        entries = {}
        for r, (key, label, value) in enumerate(fields):
            e = Gtk.Entry(text=value, width_chars=56, activates_default=True)
            grid.attach(Gtk.Label(label=label, xalign=1), 0, r, 1, 1)
            grid.attach(e, 1, r, 1, 1)
            entries[key] = e
        d.get_content_area().add(grid)
        d.show_all()
        d.present()
        ok = d.run() == Gtk.ResponseType.OK
        out = {k: e.get_text().strip() for k, e in entries.items()}
        d.destroy()
        return out if ok else None

    def _edit(self, it):
        fields = [("name", "名前", it.get("name", ""))]
        if not is_sub(it):
            fields += [("path", "リンク先", it.get("path", "")), ("args", "引数", it.get("args", "")),
                       ("dir", "作業フォルダ", it.get("dir", ""))]
        fields.append(("icon", "アイコン (ファイル / 名前)", it.get("icon", "")))
        out = self._form("プロパティ", fields)
        if not out:
            return False
        for k, v in out.items():
            if v or k == "name":
                it[k] = v
            else:
                it.pop(k, None)
        _icons.clear()
        save(self.data)
        return True

    def _new(self, level, items, index, it):
        if level == 0 and self._free(items) is None:
            self._error("このページは一杯です")
            return
        self.insert(level, items, None, index, it)
        if not self._edit(it):
            items[:] = [x for x in items if x is not it]

    def _choose(self, level, items, index, folder):
        d = Gtk.FileChooserDialog(
            title="フォルダを追加" if folder else "ファイルを追加",
            action=Gtk.FileChooserAction.SELECT_FOLDER if folder else Gtk.FileChooserAction.OPEN)
        d.add_buttons("キャンセル", Gtk.ResponseType.CANCEL, "追加", Gtk.ResponseType.OK)
        d.set_select_multiple(True)
        uris = d.get_uris() if d.run() == Gtk.ResponseType.OK else []
        d.destroy()
        for u in uris:
            n = item_from_uri(u)
            if n:
                self.insert(level, items, None, index, n)
        if uris:
            save(self.data)

    def _delete(self, items, it):
        extra = f"\n(中の {len(it['items'])} 項目も消えます)" if is_sub(it) and it["items"] else ""
        d = Gtk.MessageDialog(message_type=Gtk.MessageType.QUESTION, buttons=Gtk.ButtonsType.OK_CANCEL,
                              text=f"「{it['name']}」の登録を削除しますか?{extra}")
        if d.run() == Gtk.ResponseType.OK:
            items[:] = [x for x in items if x is not it]
            save(self.data)
        d.destroy()

    def _ask_name(self, page):
        out = self._form("ページ", [("name", "名前", page["name"])])
        if out and out["name"]:
            page["name"] = out["name"]
            save(self.data)
            return True
        return False

    def _add_page(self):
        page = {"name": str(len(self.data["pages"]) + 1), "items": []}
        self.data["pages"].append(page)
        if self._ask_name(page):
            self.page = len(self.data["pages"]) - 1
        else:
            self.data["pages"].remove(page)

    def _del_page(self):
        del self.data["pages"][self.page]
        self.page = max(0, self.page - 1)
        save(self.data)


# ---- 常駐 ------------------------------------------------------------------

def watch_chord(on_open):
    """mouse-chord に繋いで待つ。サービスが作り直した仮想マウスには速度の設定も入れ直す"""
    import time
    while True:
        try:
            with socket.socket(socket.AF_UNIX) as s:
                s.connect(CHORD_SOCK)
                time.sleep(2)
                if shutil.which("mouse-speed"):
                    subprocess.run(["mouse-speed", "--restore"], env=CHILD_ENV, check=False,
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                while True:
                    b = s.recv(64)
                    if not b:
                        break
                    GLib.idle_add(on_open)
        except OSError:
            pass
        time.sleep(3)


def main():
    from panel import Panel

    prov = Gtk.CssProvider()
    prov.load_from_data(CSS)
    Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov,
                                             Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
    launcher = Launcher()
    panel = Panel(Popups, place, pointer, spawn)

    def once(fn):
        def run():
            try:
                fn()
            except Exception:  # 1 回の失敗で常駐を落とさない
                import traceback
                traceback.print_exc()
            return False
        return run

    open_launcher, open_panel = once(launcher.toggle), once(panel.toggle)
    SOCK.unlink(missing_ok=True)
    srv = socket.socket(socket.AF_UNIX)
    srv.bind(str(SOCK))
    os.chmod(SOCK, 0o600)
    srv.listen(4)

    def accept(_fd, _cond):
        c, _ = srv.accept()
        with c:
            c.settimeout(0.5)
            buf = b""
            try:
                while len(buf) < 1 << 20:
                    part = c.recv(65536)
                    if not part:
                        break
                    buf += part
            except OSError:
                return True
        cmd, _, rest = buf.decode(errors="replace").partition("\n")
        if cmd == "add":
            once(lambda: launcher.add(rest.splitlines()))()
            return True
        {"toggle": open_launcher, "panel": open_panel}.get(cmd, lambda: None)()
        return True

    GLib.io_add_watch(srv.fileno(), GLib.IO_IN, accept)
    threading.Thread(target=watch_chord, args=(open_launcher,), daemon=True).start()
    for sig in (signal.SIGTERM, signal.SIGINT):
        GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, sig, Gtk.main_quit)
    if COMMAND == "toggle":
        GLib.idle_add(open_launcher)
    elif COMMAND == "panel":
        GLib.idle_add(open_panel)
    Gtk.main()


if __name__ == "__main__":
    if COMMAND == "add":  # 常駐していないとき
        notify_added(add_uris(load(), ADD))
    else:
        main()
