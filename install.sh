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


def call_src(iface, method, args, reply_type=None):
    return bus.call_sync(SRC, PATH, iface, method, args, reply_type,
                         Gio.DBusCallFlags.NO_AUTO_START, 2000, None)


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


def on_method(conn, sender, path, iface, method, args, invocation):
    try:
        invocation.return_value(call_src(iface, method, args))
    except GLib.Error as e:
        invocation.return_dbus_error("org.freedesktop.DBus.Error.Failed", e.message)


def on_get(conn, sender, path, iface, prop):
    try:
        res = call_src(PROPS, "Get", GLib.Variant("(ss)", (iface, prop)))
        value = res.get_child_value(0).get_variant()
        return spotify_metadata(value) if prop == "Metadata" else value
    except GLib.Error:
        return None


def on_set(conn, sender, path, iface, prop, value):
    try:
        call_src(PROPS, "Set", GLib.Variant("(ssv)", (iface, prop, value)))
        return True
    except GLib.Error:
        return False


def forward_signal(conn, sender, path, iface, signal, params):
    if signal == "PropertiesChanged":
        name = params.get_child_value(0).get_string()
        changed = params.get_child_value(1)
        props = {}
        for i in range(changed.n_children()):
            entry = changed.get_child_value(i)
            key = entry.get_child_value(0).get_string()
            value = entry.get_child_value(1).get_variant()
            props[key] = spotify_metadata(value) if key == "Metadata" else value
        params = GLib.Variant("(sa{sv}as)", (name, props, params.get_child_value(2).unpack()))
    bus.emit_signal(None, PATH, iface, signal, params)


def src_changed(conn, sender, path, iface, signal, params):
    """Only hold the name 'spotify' while Spotifast is running."""
    set_active(bool(params.unpack()[2]))


def set_active(active):
    global owner_id
    if active and not owner_id:
        owner_id = Gio.bus_own_name_on_connection(
            bus, DST, Gio.BusNameOwnerFlags.NONE,  # wait in line if the name is taken
            lambda *a: print("Bridge active", flush=True),
            lambda *a: print("Name 'spotify' is taken (official app open?), waiting ...",
                             file=sys.stderr, flush=True))
    elif not active and owner_id:
        Gio.bus_unown_name(owner_id)
        owner_id = 0
        print("Spotifast closed, waiting ...", flush=True)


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
set_active(has)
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
