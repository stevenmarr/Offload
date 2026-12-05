# Offload

Offload is Performance Video LLC's verified file-transfer app. It copies camera cards, loose files, and recorder clips onto one or more drives and checks that every copy matches. It is meant for a live-event video engineer who needs a master, a backup, and a client drive, and a report they can hand over at the end of the night.

xxHash64 is the default checksum. MD5 and SHA-1 are there when a delivery spec still asks for them.

## What runs where

This environment is Linux, so the Mac app was not compiled and not opened. The transferable part of the app is a Swift package. That package was built and its tests were run here with Swift 6.4.3.

Tested here:

- xxHash64, MD5, and SHA-1, including hashing a file in small pieces
- Copying a folder to two drives, keeping the folder structure, and hashing the source and each destination
- A checksum mismatch is flagged and that drive is copied again
- A destination that cannot be written does not stop the other destinations
- A job that is stopped halfway resumes from the partial file and still matches
- HyperDeck record/clip parsing, and a mock HyperDeck plus FTP server: a clip that is still recording is not downloaded, a closed clip is downloaded and verified, and the same clip is skipped the next time
- A file whose size is still growing is left alone
- Ki Pro transport and clip list: the open clip is not requested, and the app will not switch the deck into Data-LAN while it is recording
- Client-drive sync waits until a file stops changing, then copies and verifies it
- The queue can pause, resume, finish, and reload after a restart
- PDF, CSV, and ASC MHL reports include the client, show, venue, operator, notes, file list, and checksums. The PDF overview follows the ShotPut card layout and is branded Performance Video LLC
- Choosing a folder, individual files, or a mix of both, and removing a finished job from the queue without deleting the copied media
- ffprobe's JSON output is parsed into codec, size, frame rate, timecode, and duration

Not run here, because there is no Mac:

- The SwiftUI app (`App/Offload.xcodeproj`)
- `xcodebuild`
- AVFoundation metadata and thumbnails
- macOS notification banners
- A real HyperDeck or Ki Pro

The SwiftUI screens, the AVFoundation probe, and the notification code are written and wired to the same library. They still need a Mac with Xcode 15 or later to compile.

## Run the tests

Install Swift from [swift.org](https://www.swift.org/install/) if you do not already have it. From the project folder:

```
swift test
```

## Copy a card from the terminal

This uses the same engine as the app. Run it again with the same `--state` folder if a copy was interrupted.

```
swift run offload copy \
  --source /Volumes/CARD \
  --dest Master=/Volumes/MASTER/Show \
  --dest Backup=/Volumes/BACKUP/Show \
  --dest Client=/Volumes/CLIENT/Show \
  --hash xxh64 \
  --client "Northwind" \
  --show "Opening Night" \
  --venue "Hall A" \
  --operator "Riley Chen" \
  --notes "Night 1"
```

Checksum choices are `xxh64` (default), `md5`, and `sha1`.

Hash one file:

```
swift run offload hash /Volumes/CARD/A001/clip.mov
```

Turn a saved journal into a report:

```
swift run offload report \
  --journal /path/to/journal.json \
  --format pdf \
  --output /tmp/offload.pdf \
  --client "Northwind" --show "Opening Night"
```

`--format` can be `pdf`, `csv`, or `mhl`. If `ffprobe` is on your PATH, the copy command fills in codec, resolution, frame rate, timecode, and duration. Without it, those fields are left blank and the checksum report is still written.

## Open the Mac app

On a Mac with Xcode 15 or newer and macOS 14 or newer:

1. Open `App/Offload.xcodeproj`.
2. Choose the Offload scheme and My Mac.
3. Press Run.

Or from the terminal, in the `App` folder:

```
xcodebuild -project Offload.xcodeproj -scheme Offload -destination 'platform=macOS' build
```

The app is not sandboxed, so it can read cards and write to any drive you pick. The first time a deck is contacted, macOS may ask for local network access.

Signing is left off in the project so it builds without an Apple Developer team. Turn signing on in Xcode if you want to ship it.

### A show, in the app

1. Open Show in the sidebar and fill in client, show, venue, operator, and notes. Those fields are printed on every report.
2. Queue → New file transfer. Add a folder, individual files, or both, and at least two destinations (master and backup). You can also drop a card, folder, or files onto the sidebar. Start.
3. The queue shows each file and each drive, with speed and an ETA. Pause, resume, or cancel from the toolbar. Remove takes a paused, canceled, failed, or finished job off the list and leaves the copied files on the drives. A finished job, or a failed drive, raises a notification.
4. Decks. Add a HyperDeck (IP, port 9993, FTP 21) or a Ki Pro (IP, port 80). Choose the drives it should land on. Turn on Auto pull if the deck should keep feeding those drives during the show. Pull completed downloads whatever has already closed.
5. Client drives. Add a watch folder and the client drive. Files are copied after their size stops changing, then verified. The card shows what is current, pending, or still growing.
6. Reports. Each finished job is listed. Export PDF, CSV, or an ASC MHL for one job, or export a show PDF and CSV for every job that shares the current show name.

If you quit in the middle of a copy, open Offload again and press Resume. The partial file and the journal are kept in Application Support.

## How verification works

Offload reads the source once and writes that data to every destination at the same time. It hashes the source while it reads. When a file is finished it reads each destination back and hashes that. The destination hash has to match the source hash. If it does not, that destination is deleted and copied again, up to three tries. The other drives keep going.

An interrupted copy leaves `filename.ext.offload-partial` and a journal. The next run continues from the last full chunk and still checks the whole file at the end. Hidden files, `.DS_Store`, AppleDouble `._` files, and symlinks are skipped so a card cannot point the copy outside itself.

## Recorders

HyperDeck, over TCP 9993, is the text protocol documented by Blackmagic (`transport info`, `clips get: version: 2`, and the `508` status pushes). Files are downloaded with FTP. While `status` is `record`, the current clip id is never fetched. When the deck leaves record, that clip becomes eligible. A clip whose size changes between two checks is treated as still open.

Ki Pro Ultra, Ki Pro Ultra Plus, Ki Pro Go, and Ki Pro Mini are read through the AJA web API:

- `GET /config?action=get&paramid=eParamID_TransportState`
- `GET /config?action=get&paramid=eParamID_CurrentClipName`
- `GET /clips?action=get_clips`
- `GET /media/<filename>` for the file transfer

AJA's own notes say a download wants Data-LAN mode, and entering that mode is not safe during a record. Offload will switch a Ki Pro to Data-LAN only when the transport is not recording. It will not send that command while the deck is rolling. Completed clips can still be requested over `/media/` without that switch; if a particular firmware refuses, the error is reported and the record is left running.

## Reports

A job report lists every file, its size, duration, codec, resolution, frame rate, timecode, checksum, and the verify result on each drive, plus errors, totals, and start and end times. Thumbnails are included when AVFoundation or a probe can make one.

The ASC MHL is version 2.0 (`urn:ASC:MHL:v2.0`). Each destination that verified files gets an `ascmhl` folder with a first-generation manifest and a chain file. xxHash64 values are 16 hex characters, seed 0. Client, show, venue, operator, and notes are in the creator comment, and the operator and venue also fill the author and location fields.

CSV has one row per file per destination, with the show fields on every row, so it opens in a spreadsheet.

## Layout

- `Sources/OffloadCore` is the library: hashing, copy, decks, sync, reports, queue.
- `Sources/offload` is the `offload` command.
- `Tests/OffloadCoreTests` are the tests that ran on Linux.
- `App` is the SwiftUI Mac app and the Xcode project. It links the library as a local Swift package.
