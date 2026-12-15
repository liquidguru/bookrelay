# BookRelay

Select a book in Calibre, click **Send to Kindle**, and pick it up in KOReader the next time your device is online. The button writes a copy to a folder you control. KOReader downloads it over WebDAV. Nothing goes through Amazon, and the button works for other KOReader devices too.

Each device can collect the same book. Optional reading position sync uses KOReader's separate Progress sync service (KOSync). BookRelay never turns on Wi-Fi.

## What you need

- Calibre 8 or later, Python 3.8+ to build the plugin ZIP, and a book KOReader can open.
- KOReader already installed, with access to its `plugins/` directory. On a Kindle, this assumes you've already set up KOReader.
- A dedicated inbox that Calibre can write to and your devices can read over HTTPS WebDAV. The example uses Docker Compose, rclone and your own HTTPS reverse proxy or tunnel.
- A downloaded, extracted copy of this repository. Run the build and test commands from its top directory.

**Testing so far:** one Kindle Paperwhite (12th gen) running KOReader v2026.07.2, one Pixel phone, and Calibre on Windows. The Calibre plugin also allows macOS and Linux, both untested. On the Kindle I also checked that a locally deleted book stays deleted, that sleeping during a download leaves no partial file and the next check completes it, and that the position is pushed when the Kindle sleeps. The Docker example in section 1 was run once on a test machine: it refuses requests without the login, lists the inbox, serves a file and refuses uploads. It has not been tried behind every kind of reverse proxy or tunnel.

## 1. Serve the inbox

On the Docker host, create an empty directory for this setup. Inside it, create `share/inbox/` and save the following as `compose.yaml`. Serve the **parent** (`share`) so that the WebDAV root contains a folder named `inbox`. Keep everything else out of `share`.

```yaml
services:
  webdav:
    image: rclone/rclone:latest
    command:
      - serve
      - webdav
      - /data
      - --addr=:8080
      - --read-only
      - "--user=${DAV_USER:?Set DAV_USER}"
      - "--pass=${DAV_PASS:?Set DAV_PASS}"
    volumes:
      - ./share:/data:ro
    ports:
      - "127.0.0.1:8080:8080"
    restart: unless-stopped
```

1. Beside `compose.yaml`, create a private `.env` file. Put `DAV_USER=` and `DAV_PASS=` on separate lines and fill in a dedicated username and a long random password. Keep this file out of Git. Anyone with Docker inspection access can see the command arguments.
2. Run `docker compose up -d` there. Make sure rclone can read the folder and its files.
3. Point your own HTTPS reverse proxy or tunnel on that host at `http://127.0.0.1:8080`. Use a dedicated HTTPS address with a certificate your reader trusts. Forward the root path unchanged, including the Authorization header and WebDAV methods such as PROPFIND and GET. Avoid redirects and browser login pages. Keep the plain HTTP port local.

**Connect Calibre to the same files.** If Calibre runs on the Docker host, use the absolute path to `share/inbox`. Otherwise, share `share` privately over SMB with write access for the Calibre computer. Map or mount that share on the computer and use the absolute path to its `inbox` subfolder. Check that a file created there appears in the host's `share/inbox`. Calibre needs filesystem access. The WebDAV endpoint is read-only.

Use a dedicated inbox because after a successful send, Calibre deletes files older than 60 days that match its export naming pattern, such as `Title - Author [a1b2c3d4].epub`. The filename is its only ownership check.

## 2. Install the Calibre plugin

1. Run `python build.py` (or `python3 build.py`). This creates `dist/BookRelay-calibre.zip`.
2. In Calibre, open **Preferences → Plugins → Load plugin from file**, choose that ZIP and restart Calibre.
3. Under **Preferences → Plugins**, find **BookRelay**, choose **Customize** and enter the existing inbox folder's absolute path. It starts empty.
4. Under **Preferences → Toolbars & menus**, select the main toolbar and add **Send to Kindle**. Apply the change.

## 3. Set up each KOReader device

1. Exit KOReader. Copy the entire `bookrelay.koplugin` folder into KOReader's `plugins/` directory. Check that the result is `plugins/bookrelay.koplugin/main.lua`. Restart KOReader and connect to Wi-Fi.
2. From the file browser, open **Cloud storage → + → WebDAV**. Enter a distinct display name, your HTTPS root address (without `/inbox`), and the username and password in their separate fields. Leave **Start folder** blank. Tap **Save**, then open the account and check that you see `inbox`.
3. Open **Tools → BookRelay**. A single WebDAV account is selected automatically. If you have several, select **WebDAV** with the right display name.
4. Leave **Remote folder** at `inbox`. It's relative to the server address, independent of Cloud storage's start folder. **Local folder** defaults to KOReader's home folder. To change it, enter an absolute writable path on the device.

## 4. Send and read

Select one or more books and click **Send to Kindle**. Wait for Calibre's report. It copies the first available format per book in this order: EPUB, AZW3, MOBI, PDF, CBZ. It updates metadata in the copy where supported. There is no conversion.

On the connected reader, tap **BookRelay → Check now**. Look for the titles in the notification and open them from the local folder. If you see **Nothing new**, check the inbox in Cloud storage and the destination in KOReader's file browser. Manual checks also show transfer errors.

BookRelay checks shortly after the plugin loads, when the network connects and on resume if online. It doesn't poll continuously. You can assign **BookRelay: Check now** to a gesture.

## Optional reading position sync

With a book open, go to **Progress sync** on each device. Register once and log in to the same KOSync account on the same server. These credentials are separate from WebDAV.

- For this setup, select **Document matching method → Filename** on every device. Use the **same export** on all of them. Different folders are fine. Sending again creates a new random suffix, and a local collision can add ` (2)`. Either change gives the book a different sync identity.
- In KOReader v2026.07.2, KOSync's `getDocumentDigest()` in `plugins/kosync.koplugin/main.lua` defaults to **Binary** (a partial file checksum). **Filename** hashes the exact filename including its extension. BookRelay uses KOSync's selected method and doesn't enforce it. Binary can also match identical copies.
- On devices where you want BookRelay to handle sync, turn off **Automatically keep documents in sync** and leave **BookRelay → Sync reading position** enabled (the default). If KOSync automatic sync is on, BookRelay leaves position sync to KOSync on that device. Downloads work either way.

While connected, BookRelay asks KOSync for progress on book open, connection and resume. KOSync's forward and backward settings control whether to jump or ask. BookRelay tries to push on close or suspend only if the position changed since opening or syncing. Offline moves aren't queued for upload. To check a handoff, close the book while online, then open the same export on the other connected reader.

## Limits and removal

- BookRelay expects a flat rclone-style WebDAV listing with a directory entry and file sizes. It skips subfolders and never deletes remote books. A listing has 90 seconds and each download has 10 minutes. An interruption can leave a `.part` file or an empty reserved filename. A retry may use a numbered suffix.
- KOReader records downloads by inbox URL and filename in `settings/bookrelay.json`. Keeping this file is intended to prevent re-downloading deleted books. A complete listing clears entries for absent files. Replacing content under the same name can go unnoticed.
- To uninstall, remove the toolbar action and BookRelay plugin in Calibre, then restart it. Exit KOReader, remove `plugins/bookrelay.koplugin/` and restart. Downloaded books and settings remain. Remove the Cloud storage account if unused. Deleting `settings/bookrelay.json` resets download history. To stop the example server, run `docker compose down` beside the Compose file and remove its proxy or tunnel route. The inbox files remain.

## Offline checks

```sh
python -m unittest discover -s tests -v
luajit tests/test_core.lua
luajit tests/test_worker.lua
luajit tests/test_sync.lua
```

The worker and sync tests simulate device and network operations. The code was written with AI assistance. Licensed under [AGPL-3.0](LICENSE).
