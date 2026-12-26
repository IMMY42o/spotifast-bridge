#!/usr/bin/env bash
# Spotifast bridge: also announces Spotifast as "spotify" on Linux.
# Install:    bash install.sh
# Uninstall:  bash install.sh uninstall
set -e
TARGET="$HOME/.local/bin/spotifast_bridge.py"
START="$HOME/.config/autostart/spotifast-bridge.desktop"

# Stop a running bridge and remove the earlier German-named version
pkill -f 'spotifast_(bridge|bruecke)\.py' || true
rm -f "$HOME/.local/bin/spotifast_bruecke.py" "$HOME/.config/autostart/spotifast-bruecke.desktop"

if [ "$1" = "uninstall" ]; then
    rm -f "$TARGET" "$START"
    echo "Bridge removed."
    exit 0
fi

if ! /usr/bin/python3 -c "from gi.repository import Gio" 2>/dev/null; then
    echo "python3-gi is missing. Mint/Ubuntu: sudo apt install python3-gi"
    exit 1
fi

mkdir -p "$(dirname "$TARGET")" "$(dirname "$START")"
cat > "$TARGET" <<'PYTHON'
#!/usr/bin/env python3
"""Also announces Spotifast as 'spotify' on D-Bus (MPRIS forwarding)."""
import os
import sys
import time
from gi.repository import Gio, GLib

SRC = "org.mpris.MediaPlayer2.spotifast"
DST = "org.mpris.MediaPlayer2.spotify"
PATH = "/org/mpris/MediaPlayer2"
PROPS = "org.freedesktop.DBus.Properties"
IFACES = ("org.mpris.MediaPlayer2", "org.mpris.MediaPlayer2.Player")

XML = """<node>
<interface name="org.mpris.MediaPlayer2">
 <method name="Raise"/><method name="Quit"/>
 <property name="CanQuit" type="b" access="read"/>
 <property name="CanRaise" type="b" access="read"/>
 <property name="HasTrackList" type="b" access="read"/>
 <property name="Identity" type="s" access="read"/>
 <property name="DesktopEntry" type="s" access="read"/>
 <property name="SupportedUriSchemes" type="as" access="read"/>
 <property name="SupportedMimeTypes" type="as" access="read"/>
</interface>
<interface name="org.mpris.MediaPlayer2.Player">
 <method name="Next"/><method name="Previous"/><method name="Pause"/>
 <method name="PlayPause"/><method name="Stop"/><method name="Play"/>
 <method name="Seek"><arg type="x" direction="in"/></method>
 <method name="SetPosition"><arg type="o" direction="in"/><arg type="x" direction="in"/></method>
 <method name="OpenUri"><arg type="s" direction="in"/></method>
 <signal name="Seeked"><arg type="x"/></signal>
 <property name="PlaybackStatus" type="s" access="read"/>
 <property name="LoopStatus" type="s" access="readwrite"/>
 <property name="Rate" type="d" access="readwrite"/>
 <property name="Shuffle" type="b" access="readwrite"/>
 <property name="Metadata" type="a{sv}" access="read"/>
 <property name="Volume" type="d" access="readwrite"/>
 <property name="Position" type="x" access="read"/>
 <property name="MinimumRate" type="d" access="read"/>
 <property name="MaximumRate" type="d" access="read"/>
 <property name="CanGoNext" type="b" access="read"/>
 <property name="CanGoPrevious" type="b" access="read"/>
 <property name="CanPlay" type="b" access="read"/>
 <property name="CanPause" type="b" access="read"/>
 <property name="CanSeek" type="b" access="read"/>
 <property name="CanControl" type="b" access="read"/>
</interface></node>"""

if not sys.stdout.isatty():  # started in the background: write a log file
    os.makedirs(os.path.expanduser("~/.cache"), exist_ok=True)
    sys.stdout = sys.stderr = open(os.path.expanduser("~/.cache/spotifast-bridge.log"), "w", buffering=1)
print("Bridge started, waiting for Spotifast ...", flush=True)

bus = Gio.bus_get_sync(Gio.BusType.SESSION)
loop = GLib.MainLoop()
owner_id = 0


def call_src(dest, iface, method, args, reply_type=None):
    return bus.call_sync(dest, PATH, iface, method, args, reply_type,
                         Gio.DBusCallFlags.NO_AUTO_START, 2000, None)


def ask_bus(method, args):
    return bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus",
                         "org.freedesktop.DBus", method, args, None,
                         Gio.DBusCallFlags.NONE, 2000, None).unpack()[0]


def is_playing(dest):
    try:
        res = call_src(dest, PROPS, "Get", GLib.Variant("(ss)", (IFACES[1], "PlaybackStatus")))
        return res.unpack()[0] == "Playing"
    except GLib.Error:
        return False


official = (0.0, None)  # (time of the last search, connection of the official app)


def find_official():
    """Find the official Spotify app, even though the bridge holds its name."""
    global official
    if time.monotonic() - official[0] < 3:
        return official[1]
    found = None
    for name in ask_bus("ListNames", None):
        if not name.startswith(":") or name == bus.get_unique_name():
            continue
        try:
            pid = ask_bus("GetConnectionUnixProcessID", GLib.Variant("(s)", (name,)))
            with open(f"/proc/{pid}/comm") as f:
                if f.read().strip() != "spotify":
                    continue
            # Only the connection that really offers the player answers this
            bus.call_sync(name, PATH, PROPS, "Get",
                          GLib.Variant("(ss)", (IFACES[1], "PlaybackStatus")), None,
                          Gio.DBusCallFlags.NONE, 300, None)
            found = name
            break
        except (GLib.Error, OSError):
            continue
    official = (time.monotonic(), found)
    return found


def source():
    """Who to show: whoever is playing, Spotifast first."""
    if running and is_playing(SRC):
        return SRC
    other = find_official()
    if other and (not running or is_playing(other)):
        return other
    return SRC if running else None


def spotify_metadata(meta):
    """Rewrites the track ID to the official Spotify format (LabyMod needs this)."""
    data = {k: meta.get_child_value(i).get_child_value(1).get_variant()
            for i in range(meta.n_children())
            for k in [meta.get_child_value(i).get_child_value(0).get_string()]}
    if "mpris:trackid" in data:
        last = data["mpris:trackid"].get_string().rsplit("/", 1)[-1]
        try:
            text = bytes.fromhex(last[1:]).decode()
        except ValueError:
            text = last
        track_id = text.rsplit(":", 1)[-1]
        if track_id.isalnum():
            data["mpris:trackid"] = GLib.Variant("s", "/com/spotify/track/" + track_id)
    return GLib.Variant("a{sv}", data)


running = False  # is Spotifast open right now?
# Shown while Spotifast is closed or has no track, so that LabyMod never gets an error
last_metadata = GLib.Variant("a{sv}", {
    "mpris:trackid": GLib.Variant("s", "/com/spotify/track/" + "0" * 22),
    "mpris:length": GLib.Variant("x", 1000000),
    "xesam:title": GLib.Variant("s", "Spotifast"),
    "xesam:artist": GLib.Variant("as", [""]),
})
NEEDED = {"mpris:trackid", "mpris:length", "xesam:title", "xesam:artist"}


def complete(meta):
    """Return the metadata if it describes a track, otherwise the last good one."""
    global last_metadata
    keys = {meta.get_child_value(i).get_child_value(0).get_string() for i in range(meta.n_children())}
    if NEEDED <= keys:
        last_metadata = spotify_metadata(meta)
    return last_metadata


def on_method(conn, sender, path, iface, method, args, invocation):
    dest = source()
    if not dest:
        invocation.return_value(None)
        return
    try:
        invocation.return_value(call_src(dest, iface, method, args))
    except GLib.Error as e:
        invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", e.message)


def on_get(conn, sender, path, iface, prop):
    value = None
    dest = source()
    if dest:
        try:
            res = call_src(dest, PROPS, "Get", GLib.Variant("(ss)", (iface, prop)))
            value = res.get_child_value(0).get_variant()
        except GLib.Error:
            pass
    if prop == "Metadata":
        return complete(value) if value is not None else last_metadata
    if value is None and prop == "PlaybackStatus":
        return GLib.Variant("s", "Paused")
    if value is None and prop == "Position":
        return GLib.Variant("x", 0)
    return value


def on_set(conn, sender, path, iface, prop, value):
    dest = source()
    if not dest:
        return False
    try:
        call_src(dest, PROPS, "Set", GLib.Variant("(ssv)", (iface, prop, value)))
        return True
    except GLib.Error:
        return False


def forward_signal(conn, sender, path, iface, signal, params):
    if source() != SRC:
        return
    if signal == "PropertiesChanged":
        name = params.get_child_value(0).get_string()
        changed = params.get_child_value(1)
        props = {}
        for i in range(changed.n_children()):
            entry = changed.get_child_value(i)
            key = entry.get_child_value(0).get_string()
            value = entry.get_child_value(1).get_variant()
            props[key] = complete(value) if key == "Metadata" else value
        params = GLib.Variant("(sa{sv}as)", (name, props, params.get_child_value(2).unpack()))
    bus.emit_signal(None, PATH, iface, signal, params)


def src_changed(conn, sender, path, iface, signal, params):
    set_running(bool(params.unpack()[2]))


def set_running(now):
    """Remember whether Spotifast is open."""
    global running
    was, running = running, now
    if was and not now:
        print("Spotifast closed, keeping the connection open ...", flush=True)
        paused = {"PlaybackStatus": GLib.Variant("s", "Paused")}
        bus.emit_signal(None, PATH, PROPS, "PropertiesChanged",
                        GLib.Variant("(sa{sv}as)", (IFACES[1], paused, [])))


def official_open():
    """Is a process of the official Spotify app running?"""
    for pid in os.listdir("/proc"):
        if pid.isdigit():
            try:
                with open(f"/proc/{pid}/comm") as f:
                    if f.read().strip() == "spotify":
                        return True
            except OSError:
                pass
    return False


def update_name():
    """Hold the name 'spotify', but step aside while the official app is open."""
    global owner_id
    official = official_open()
    if official and owner_id:
        Gio.bus_unown_name(owner_id)
        owner_id = 0
        print("Official Spotify opened, stepping aside ...", flush=True)
    elif not official and not owner_id:
        owner_id = Gio.bus_own_name_on_connection(
            bus, DST, Gio.BusNameOwnerFlags.NONE,  # wait in line if the name is taken
            lambda *a: print("Bridge active", flush=True),
            lambda *a: print("Name 'spotify' is taken, waiting ...", file=sys.stderr, flush=True))
    return True  # keep checking


for info in Gio.DBusNodeInfo.new_for_xml(XML).interfaces:
    bus.register_object(PATH, info, on_method, on_get, on_set)

bus.signal_subscribe(SRC, PROPS, "PropertiesChanged", PATH, None,
                     Gio.DBusSignalFlags.NONE, forward_signal)
bus.signal_subscribe(SRC, IFACES[1], "Seeked", PATH, None,
                     Gio.DBusSignalFlags.NONE, forward_signal)
bus.signal_subscribe("org.freedesktop.DBus", "org.freedesktop.DBus", "NameOwnerChanged",
                     "/org/freedesktop/DBus", SRC, Gio.DBusSignalFlags.NONE, src_changed)

has = bus.call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                    "NameHasOwner", GLib.Variant("(s)", (SRC,)), None,
                    Gio.DBusCallFlags.NONE, -1, None).unpack()[0]
set_running(has)
update_name()
GLib.timeout_add(500, update_name)
loop.run()
PYTHON

cat > "$START" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Spotifast Bridge
Exec=/usr/bin/python3 "$TARGET"
DESKTOP

sleep 1
nohup /usr/bin/python3 "$TARGET" >/dev/null 2>&1 &
echo "Done. The bridge is running and will start every time you log in."
