# Cinema

A media server for movies and TV shows, written in Elixir with Phoenix LiveView and SQLite. Files dropped into a library's inbox are matched on TMDB, catalogued, and moved into a standard layout that other players can read. Playback is HLS for Safari, transcoded on the fly when needed.

It has no users or logins. It listens on `127.0.0.1` only and is meant to be reached on the LAN through Caddy (CaddyMan).

## Requirements on the host

- Erlang/OTP and Elixir (versions in `mise.toml`), to build
- `ffmpeg` and `ffprobe`
- `inotify-tools`, so new files in the inboxes are noticed immediately (without it, they're picked up by the periodic rescan)
- VAAPI drivers (`intel-media-driver` or `mesa-va-drivers`) and access to `/dev/dri`, for hardware transcoding

## Install

```sh
make install
```

This builds a release and installs it to `~/.local/lib/cinema/<build>/`, with the `cinema` launcher in `~/.local/bin`. It also does these:

- **Config:** installs `~/.config/cinema/config.json` from `config.template.json`. If one already exists, it asks whether to update it (the default), keep it, or replace it (after a backup, keeping the port).
- **Secrets:** asks where to put the env file (default `~/.secrets/cinema.env`) and creates it from `.env.example`, or offers to add the variables an existing file is missing. Fill in `TMDB_TOKEN`, and the OpenSubtitles variables if you want subtitle search.

Then add the service in ServiceMan (`cinema serviceman-info` fills in the form, including the env file) and a site in CaddyMan. No systemd unit is created here. ServiceMan restarts the service whenever `make install` replaces the launcher.

`make uninstall` removes the launcher and the releases. The config and the env file are kept.

## Config

`~/.config/cinema/config.json` holds only what the server needs to start:

| Setting | Meaning |
|---|---|
| `version` | Config format version (`cinema config version` says whether it's current) |
| `media_dir` | The Media root, on a local disk (default `~/Media`) |
| `port` | `0` until the first start, which picks a free port from 20000 up and saves it here. After that the server always uses it, and stops with an error if it's taken |

Everything else is set on the Config page.

```sh
cinema config version    # the file's version and the current one
cinema config update     # add missing settings; never changes existing ones
cinema config path       # where the file is
cinema config template   # the default config
```

## Media directory

```
Media/
  cinema.db                 the library: titles, files, progress, settings
  Movies/  TV Shows/        organized libraries (only Cinema writes here)
  Inbox/Movies/  Inbox/TV Shows/  Inbox/.trash/
  metadata/metadata.db      every API response, read before any API is called
  metadata/images/          every image, downloaded once
  metadata/subtitles/       subtitles converted to WebVTT
  metadata/opensubtitles/   subtitles downloaded from OpenSubtitles
```

The whole directory can move to another machine: paths in the databases are relative to it.

## Importing

Drop a release (a video, or a folder with videos, subtitles and extras) into a library's inbox, `Media/Inbox/<Library>/`. Cinema notices it right away (with inotify) or at the next rescan. Once the files have stopped changing for 30 seconds, it does the following:

1. It reads the title from the file and folder names. Episode codes (`S01E02`, `S01E02E03`, `1x02`) work, and so do season folders, `Specials`, anime-style absolute numbers (`Show - 137`) and messy, unevenly nested packs. A `{tmdb-N}` tag in a name picks the title without searching.
2. It looks the title up on TMDB. Every response is stored in `metadata/metadata.db`, which is always read before TMDB is asked.
3. It moves the files into the library:

   ```
   Movies/Heat (1995) {tmdb-949}/Heat (1995).mkv
   Movies/Heat (1995) {tmdb-949}/Heat (1995).en.srt
   Movies/Heat (1995) {tmdb-949}/Featurettes/Making Of.mkv
   TV Shows/Dark (2017) {tmdb-70523}/Season 01/Dark (2017) - S01E02-E03 - Lies & Past and Present.mkv
   ```

   Extras go into the folders Plex and Jellyfin expect (`Featurettes`, `Behind The Scenes`, `Deleted Scenes`, `Trailers`, `Other`…). Samples go in `Other`. Everything else (`.nfo`, `.txt`, images) goes to `Inbox/.trash`. Each file's original name is kept in the database.

Releases Cinema can't settle alone wait in the inbox. They're listed on **Config → Import**:

- **Needs a match:** pick the title from the candidates or a search. For shows, you can also set the season and episode.
- **Already in the library:** replace the old files (they go to the trash), keep both as versions, or discard the new release.
- **Failed:** for example, no `TMDB_TOKEN`. Fix the cause and try again.

Images (every poster, backdrop, logo, still and profile photo, at original size, plus the sizes the pages use) download in the background into `metadata/images/`.

## Watching

- **Home:** the shows to continue (at the episode in progress or the next one) on the left, and movies to watch on the right, starting with the one being watched. Below them come each library's newest titles, in the order set on Config → Libraries.
- **Library pages:** every title, with search, genre, sorting and an unwatched filter. The filters are kept in the URL.
- **A movie or show page:** the player first, then the title's information. A show opens on the episode to watch next and lists every episode TMDB knows, greyed out where there's no file.
- **On every title:**
  - mark it watched or unwatched (also a whole season or show);
  - **Fix match** when it was matched to the wrong title: pick the right one, and the files are renamed and moved;
  - refresh its information from TMDB;
  - **Remove** it (the files go to `Inbox/.trash`).

Progress is shared by everyone using Cinema. A title counts as watched once it plays to the end or into its last 5%.

## Playback

Everything plays in Safari as HLS, with Safari's own controls: AirPlay, picture in picture, and the audio and subtitle menus.

- **Copied when Safari can play it:**
  - video: H.264 (8-bit) and HEVC (8/10-bit, including HDR10 and HLG);
  - audio: AAC, AC-3 and E-AC-3.

  Everything else is converted on the fly to H.264 (at most 1080p, HDR tone-mapped to SDR) and AAC.
- **Transcoding hardware:** VAAPI or Intel Quick Sync, else the CPU. *Automatic* tries them in that order; Config → Status shows which is in use.
- **Audio and subtitles:** every audio track is offered. Text subtitles (SRT, ASS, WebVTT, both next to the file and inside it) are offered too. Subtitle tracks inside a file are converted after import and kept in `metadata/subtitles`. Blu-ray and DVD image subtitles can't be shown.
- **Preferred languages** (Config → Settings) choose the audio track and the subtitles that are on at the start.
- **Resuming and autoplay:** playback resumes where it was left. At the end of an episode, the next one starts after a short countdown (Settings: *Next episode after*; 0 turns it off).

**Find subtitles** on a movie or episode searches OpenSubtitles.com for the languages you ask for. This needs `OPENSUBTITLES_API_KEY`, plus `OPENSUBTITLES_USERNAME` and `OPENSUBTITLES_PASSWORD` to download.
- **Ranking:** subtitles made for that exact file (by the OpenSubtitles hash) come first, then those whose release name is closest to the name the file was imported with, then the most downloaded.
- **Saving:** a downloaded subtitle is saved next to the video, like `Heat (1995).es.srt`.
- **Caching:** searches and downloads are kept, so asking again costs nothing. *Search again* looks for new uploads.

Each playback runs ffmpeg for the video and for the audio track being heard. ffmpeg works a few segments ahead of the player and waits there. A seek outside what's ready starts it again at the new position. Working files go in `~/.cache/cinema/hls` and are removed when playback stops.

## Housekeeping

- **Trash:** nothing is ever deleted directly. Removed titles, replaced files and leftovers from imports go to `Inbox/.trash`.
  - **Config → Trash** lists them. *Move back to the inbox* imports one again (a removed title comes back with its `{tmdb-N}` tag). *Delete* removes one for good.
  - Entries older than *Empty the trash after* (default 30 days) are deleted every hour.
- **Missing files:** every hour, and at each rescan of the inboxes, Cinema checks that each file is still on disk. A title whose files are gone (deleted by hand, or on a drive that isn't mounted) disappears from the pages until they're back. Files put into the library folders by hand are never imported; use the inboxes.

## Development

```sh
mix setup
CINEMA_CONFIG=/path/to/dev-config.json iex -S mix phx.server
mix test
```

`mix test` makes small sample videos with ffmpeg (in `tmp/test`) and runs imports and playback against them, with stand-ins for TMDB and OpenSubtitles.

`CINEMA_CONFIG` points the server at a config other than `~/.config/cinema/config.json`, so development can use its own Media root. With `CINEMA_FAKE_TMDB=1`, TMDB requests are answered by a small fixed catalogue (`dev/fake_tmdb.ex`: Heat, Alien, The Matrix, Amélie, Dark, Attack on Titan…), so imports can be tried without a token.
