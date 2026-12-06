# Snapcast Bridge for Lyrion Music Server

Every [Snapcast](https://github.com/badaix/snapcast) group shows up in
[Lyrion Music Server](https://lyrion.org) as its own player, the same way the
Chromecast, UPnP and AirPlay bridges work. Pick a Snapcast group in any Lyrion
app, press play, and the music comes out of every speaker in that group, in
sync.

## Install

1. In Lyrion, open **Settings → Plugins**.
2. At the bottom, under **Additional Repositories**, add:

   ```
   https://raw.githubusercontent.com/attiamohammedali-byte/lms-snapcast-bridge/main/repo.xml
   ```

3. Click **Apply**, tick **Snapcast Bridge** in the list, apply again and
   restart Lyrion when asked.
4. Open the plugin's settings and set **Snapserver host** to your Snapserver's
   IP address.

Updates appear in **Settings → Plugins** like any other plugin.

If you installed the plugin by hand before, delete
`<lyrion config>/cache/Plugins/SnapcastBridge` first, so you don't end up
with two copies.

## How it works

The plugin polls Snapserver's JSON-RPC API (port 1780). For each Snapcast group
with a connected speaker it starts a squeezelite player on the Lyrion host and
feeds its audio, paced to real time, into a dedicated Snapserver TCP stream
(`Lyrion_<group>`). Pressing play on that player switches the group to its
stream.

- Squeezelite is built in: static binaries for x86_64, ARM64 and ARMv7, so
  nothing needs installing, Docker included.
- Players are first named after the Snapcast group. Rename them in Lyrion and
  the new name sticks.
- Snapcast versions that block adding streams over the API (0.30, patched
  Debian builds): the plugin settings page shows the `source = tcp://...` lines
  to paste into `snapserver.conf`.

## Releasing a new version

On GitHub: **Actions → Release → Run workflow**, enter the version (e.g.
`0.3.1`) and run it. Or from a terminal:

```
git tag v0.3.1
git push origin v0.3.1
```

Either way the workflow builds `releases/SnapcastBridge-0.3.1.zip` and updates
`repo.xml` on `main`, which is what Lyrion reads.

## Building squeezelite

The binaries in `SnapcastBridge/squeezelite/` are built with
`SnapcastBridge/squeezelite/build.sh` (zig as a cross compiler, musl, static).
`scripts/e2e_test.py` checks a binary end to end with a fake Lyrion and a fake
Snapserver.

## Licence

The plugin code is MIT (see `LICENSE`). The bundled squeezelite binaries are
separate programs under GPL v3; see `SnapcastBridge/squeezelite/LICENSE.txt`
and `SnapcastBridge/squeezelite/README.txt` for their components and source.
