Built-in squeezelite for Snapcast Bridge
========================================

These are statically linked (musl) squeezelite binaries, used by the plugin
unless a different path is set in its settings:

  x86_64-linux/   PCs, NAS boxes, most Docker hosts
  aarch64-linux/  64-bit ARM (Raspberry Pi 3/4/5 with a 64-bit OS)
  armhf-linux/    32-bit ARMv7 (Raspberry Pi 2/3/4 with a 32-bit OS)

They are built for this plugin only: audio output is to stdout (-o -) and
there is no sound card support (PortAudio built with every backend off).

Decoders: FLAC, PCM/WAV/AIFF, MP3 (mpg123), AAC (faad2), Ogg Vorbis, Opus.
Lyrion transcodes anything else (ALAC, DSD, WMA, ...) before sending it.

Versions
--------
squeezelite  2.0.0-1612, commit cc7ee7c0d00bd2aa691a574a7d429d5cd13c858b
             https://github.com/ralph-irving/squeezelite
libogg 1.3.6, libFLAC 1.5.0, libvorbis 1.3.7, libopus 1.6.1, opusfile 0.12,
faad2 2.11.4, mpg123 1.30.0, PortAudio 19.7.0

Licence
-------
squeezelite is GPL v3 (see LICENSE.txt). faad2 is GPL v2 or later, mpg123 is
LGPL 2.1, the Xiph libraries and PortAudio are BSD/MIT style. The complete
source is available from the projects above; build.sh rebuilds these exact
binaries:

  ./build.sh x86_64-linux-musl      x86_64-linux
  ./build.sh aarch64-linux-musl     aarch64-linux
  ./build.sh arm-linux-musleabihf   armhf-linux
