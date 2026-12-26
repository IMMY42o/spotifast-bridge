# Spotifast Bridge for Linux

Shows songs from [Spotifast](https://github.com/crmne/spotifast) in programs that only recognise the official Spotify app, such as the Spotify add-on in LabyMod. The official app does not need to run, and no account linking is required.

## How it works

These programs look for `org.mpris.MediaPlayer2.spotify` on D-Bus, but Spotifast registers as `org.mpris.MediaPlayer2.spotifast`. A small background program also exposes Spotifast under the expected name and rewrites the track ID into the official Spotify format.

## Requirements

- Linux with a D-Bus session and desktop autostart
- `python3-gi` (usually preinstalled on Mint, otherwise `sudo apt install python3-gi`)
- Spotifast

## Install

Download `install.sh`, then run this in the same folder:

```bash
bash install.sh
```

The bridge starts right away and then every time you log in.

## Uninstall

```bash
bash install.sh uninstall
```

## Status

- Tried on Linux Mint with LabyMod.
- Other distributions, games and Flatpak installations are untested.
- The official Spotify app takes the name `spotify` while it is running, so close it first.

## Troubleshooting

```bash
pgrep -af spotifast_bridge
dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames | grep -i mpris
```

## Disclaimer

Unofficial project, not affiliated with Spotify, Spotifast or LabyMod.
