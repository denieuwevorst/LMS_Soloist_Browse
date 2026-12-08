# Soloist Browse

Soloist Browse is a Lyrion Music Server (LMS) plugin that combines SpotOn-style
Spotify browsing with LMS_Soloist's direct S16LE PCM path. It is independent of
both installed plugins. Browse, Search, Library and metadata requests never
start or communicate through Soloist; Soloist is playback-only.

## Architecture

```text
LMS menus
  -> Login5 / SpClient / Pathfinder
  -> selected spotify:track or spotify:episode
  -> account lifecycle lock
       one lazy Soloist process per active account
       one player owner, safe player transfer
       explicit idle timeout
  -> loopback WebSocket: play(uri, position_ms)
  -> preload PCM shim
  -> account audio.pcm FIFO (44.1 kHz, stereo, S16LE)
  -> protocol handler + native WAV header
  -> selected LMS player
```

Soloist is never started while loading the app, browsing, searching, minting a
Login5 token, fetching library data, or switching accounts. The first
`getNextTrack` for an LMS-selected item acquires the account record. Startup is
coalesced and concurrent player requests resolve to the newest owner. A
transfer pauses the old owner before issuing `play` for the new player. Stop
pauses and arms a configurable idle shutdown timer; a new request cancels that
timer and reuses the warm process.

The WebSocket is bound to `127.0.0.1`, URIs are limited to `spotify:track` and
`spotify:episode`, and seek positions are integers in milliseconds. PCM is
the final stream: no encoder is involved, metadata reports 16-bit stereo
44.1 kHz PCM, and protocol gain is fixed at 0 dB. FLAC/MP3 are intentionally
not enabled because this first vertical slice has a lossless direct player
path.

## Requirements

- LMS 8 or newer
- Linux
- a separately installed Spotify Soloist executable and valid Soloist key
- PulseAudio development headers and a compiler on the LMS host to build the
  shim (`build-essential libpulse-dev`)
- Spotify Premium as required by Soloist

No Soloist, SpotOn, or LMS_Soloist binary is redistributed.

Build the shim:

```sh
cd contrib/pcm-shim
make
```

Configure the Soloist binary, shim directory, API key and idle timeout in LMS
Settings. The shim is optional only as an implementation choice for future
backends; this plugin's PCM path requires it.

## Stored credentials and pairing

The adapted SpotOn account layer supports stored Keymaster-style
`credentials.json`, Login5 bearer minting, account switching, and credential
validation. For a safe zero-path import, copy a valid credential file to:

```text
<LMS cache>/soloistbrowse/__DISCOVER__/credentials.json
```

Reload the settings page. The plugin refuses symlinks, validates the file,
moves it to the account directory with private permissions, and derives the
account ID from the username. In-plugin mDNS `--discover-once` is intentionally
not advertised because the independently configured Soloist executable is
not verified to implement SpotOn helper's discovery command.

## Verified Soloist control capability

The upstream SpotOn control implementation emits Soloist's WebSocket command:

```json
{"type":"command","command":"play","uri":"spotify:track:<id>","position_ms":0}
```

Evidence in the referenced upstream source:

- `Soloist/Control.pm::requestTrack` normalizes arbitrary LMS-selected
  track/episode URIs.
- `_reconcile` plans `play` with `uri` and `position_ms`.
- `Unified/SoloistWS.pm::sendCommand` validates track/episode URIs and serializes
  `position_ms` as an integer.

Therefore no external Spotify app is needed to select or submit normal LMS
menu items. A playback daemon still must hold a valid, account-scoped Soloist
login. If Soloist's installed build cannot consume the imported stored
credentials, runtime fails closed with a pairing message; it is not faked.
This compatibility is the remaining real-host integration check because the
Soloist binary itself is not redistributed here.

## Scope and menus

Implemented menu/data contracts cover Home, Search, Library, Podcasts,
Recently Played, Made For You, Top Tracks, liked tracks, saved albums, followed
artists, playlists, saved shows, album/artist/playlist/show drill-down,
track/episode playback, and per-player account selection. Search and library
metadata use SpClient and Pathfinder, not Soloist.

## Tests and package

```sh
prove -I. -r t
sh -n contrib/pcm-shim/check-symbols.sh
make -C contrib/pcm-shim -n
sh tools/package.sh
sh tools/check-archive.sh dist/LMS_Soloist_Browse-0.1.0.zip
```

The isolated tests cover on-demand start, one-instance coalescing, start
failure, idle stop, player transfer, URI/seek dispatch, S16/WAV protocol
contracts, menu/API contracts, and exact archive layout.

## License

Plugin code is MIT. Adapted SpotOn and LMS_Soloist files retain their upstream
MIT notices under `LICENSES/`; see `LICENSES/NOTICE.md`.
