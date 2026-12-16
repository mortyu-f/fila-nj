<p align="center">
  <a href="README.md">English</a> |
  <a href="README_zh-Hans.md">简体中文</a>
</p>

# fila-nj

fila-nj is an independent fork that makes file management on a non-jailbroken iPhone or iPad feel more like using the built-in Files app. It brings Fila Documents, folders authorized through iOS, network shares, and favorites into one place. Thanks to OwnGoal Studio and the Fila contributors. [Original Fila project](https://github.com/owngoal-dev/Fila)

Browse, organize, and edit files on your iPhone or iPad. Install Fila on a supported system environment to access system files with root privileges.

![Preview](./Documentation/screenshots.png)

## Changes in this fork

- Open the iOS folder picker on first launch, name new bookmarks after the selected folders, and revoke access from the sidebar. Fila Documents uses the App Group shared with the save extension.
- Browse and search local, SMB, and WebDAV folders. Manage personal favorites in the sidebar, copy and move files between locations, or share selected files through the iOS share sheet.
- Paste with a progress window that shows the current file and overall progress. Run transfers in the background, pause, resume, or stop them from the clipboard. One clipboard transfer runs at a time and paused transfers are scoped to the current app session.
- Choose Fila Documents, an authorized folder, an SMB or WebDAV folder, or a favorite in **Save to fila-nj**. The network file-sharing server can publish local folders and offer remote favorites as read-only shares.
- Use **Compress as…** and extraction from file menus. RAR is supported for extraction, and ZIP, 7z and TAR variants can be created.

## Install

OwnGoal Studio’s package feed distributes the original Fila. To install fila-nj, use the IPA built by this repository.

**[apt.owngoal.dev](https://apt.owngoal.dev/)**

This fork publishes its development IPA in successful builds of the `fila-macos-ci` branch. [Fork build artifacts](https://github.com/mortyu-f/fila-nj/actions/workflows/ci.yml?query=branch%3Afila-macos-ci) · [Official Fila releases](https://github.com/owngoal-dev/Fila/releases)

| Installation | Package | File access |
| --- | --- | --- |
| [roothide](https://github.com/roothide) bootstrap | `iphoneos-arm64e` `.deb` | Root access |
| Rootless bootstrap (`/var/jb`) | `iphoneos-arm64` `.deb` | Root access |
| TrollStore | `Fila_<version>.tipa` | Files the `mobile` user can reach |
| AltStore, SideStore, or Sideloadly | `Fila_<version>.ipa` | Fila Documents, folders authorized in Files, and network shares |

Requires iOS 15 or later. The `.deb` installs the app together with a root daemon, an archive helper, and a launchd job that starts the daemon on demand. That daemon is what gives Fila root access, so the `.tipa` and `.ipa`, which carry the app alone, do not have it. The `.ipa` is built without the privileged, Applications and Music modules, so it contains no private API.

When sideloading, provision the same App Group for fila-nj and its Save to fila-nj extension.

## Features

- **Organize**: Copy, move, rename, and delete files. Deleted items go to Trash by default, where you can restore them. Keep folders open in tabs, drag items between tabs and into other apps, and return to saved locations through Favorites.
- **Search**: Find files and folders by name. Search does not look inside file contents.
- **Network shares**: Add SMB or WebDAV servers in Settings → Servers. Saved shares appear in the sidebar and browse like any other folder. Included in every package, the `.ipa` as well.
- **Apps**: Browse installed apps and open their bundle or data folder when your installation allows it. Install `.deb`, `.tipa`, and `.ipa` packages straight from the file list.
- **View and edit**: Edit text with syntax highlighting, find and soft wrap, and edit property lists. Preview images and PDFs, play audio and video, inspect binaries in hex, and read Mach-O details. Browse the Music library, import audio into it, and delete tracks.
- **Archives**: Browse and extract ZIP, TAR, 7z, RAR, xar, cpio, ISO, CAB, LHA, and ar; RAR is read-only. Create ZIP, 7z, and TAR archives, with gzip, bzip2, xz, LZMA, lzip, Zstandard, or LZ4 compression and a choice of three compression levels. A ZIP archive can be encrypted with AES-256 or ZipCrypto.
- **Share**: Import files and photos, download from a URL, share with other apps, or publish a folder over the network through a browser or WebDAV client. Save to fila-nj in another app’s share sheet opens a destination picker.
- **Files app**: Open files in Fila or grant access to folders with the system picker. Fila Documents is managed in Fila.
- **Terminal**: With the `.deb`, run an executable or open a shell in the current folder. A session as root asks for Face ID, Touch ID, or your passcode. The `.tipa` and `.ipa` have no terminal.
- **Inspect**: Read and change permissions, owner, flags, and extended attributes in Properties, and calculate checksums. Watch copies and downloads in Tasks, and read Fila’s own log in Settings.
- **Deletion protection**: Fila refuses to delete, move, or replace key system folders. Everything inside them stays editable, and the daemon enforces the rule regardless of settings.

Available folders and actions depend on how you install Fila. The interface is available in 13 languages: Arabic, English, French, German, Italian, Japanese, Korean, Portuguese (Brazil), Russian, Simplified Chinese, Spanish, Traditional Chinese, and Vietnamese.

## Using Fila

Tap a folder to browse it or a file to open it. Tapping a ZIP, 7z, RAR, or TAR archive extracts it into the same folder; to look inside instead, touch and hold it and choose Preview. Packages such as `.deb` and `.ipa` open on a tap. Touch and hold an item for Copy, Move, Rename, and Properties. Use Select to work with several items at once.

Deleted items go to Trash by default. Open Trash and choose Put Back to restore an item. To delete without the Trash, turn off Settings → General → File Operations → Use Trash. Delete Permanently and Empty Trash cannot be undone.

To share a folder with another device, open Settings → File Sharing. Choose a folder, set a user name, password, and port, and turn on sharing. The user name is `fila` and the port is 8080 unless you change them. Fila shows the resulting address and a QR code to scan. On the other device connected to the same network, open that address in a browser or WebDAV client and sign in. Turn on Keep Sharing in Background to keep serving while Fila is not on screen. The connection is not encrypted, so share only on a network you trust.

To reach a network share, open Settings → Servers, add an SMB or WebDAV server with its address and credentials, and it appears in the sidebar. The same page edits and removes saved servers.

## Links and Shortcuts

Use `fila://` links in Shortcuts or other apps to open a folder, file, or screen. The destination must be reachable in your Fila installation. A `fila://` link only navigates or inspects; no link modifies or deletes files.

| Link | Opens |
| --- | --- |
| `fila://` | Fila, keeping the current screen or restoring it on launch |
| `fila://view/var/mobile/Documents` | A folder directly; a file is selected in its parent folder without preview |
| `fila:///var/mobile/Documents` | The Documents folder; a file is selected in its parent folder |
| `fila://open?path=/var/mobile` | The specified folder; a file is selected in its parent folder |
| `fila://open?path=/var/mobile&tab=new` | The folder in a new tab, or the tab already showing it; a file's parent folder is opened the same way, and the file is selected in a new tab |
| `fila://reveal?path=/etc/hosts` | The folder that contains the file |
| `fila://view?path=/etc/hosts` | The file in its viewer |
| `fila://info?path=/etc/hosts` | The file’s properties |
| `fila://search?query=hosts` | A name search starting at `/` |
| `fila://search?query=hosts&path=/etc` | A name search within `/etc` |
| `fila://app?bundle=com.example.thing` | The app’s bundle folder |
| `fila://app?bundle=com.example.thing&container=data` | The app’s data folder |
| `fila://apps` | Applications |
| `fila://settings` | Settings |

For `fila://view/…`, an explicit `path` query parameter takes precedence and keeps the existing viewer behavior. URL paths are decoded once.

Fila also adds twelve actions to Shortcuts. Seven of them read: Open in Fila, Reveal in Fila, Open App Container, Get File Info, List Folder, Find Files, and Get Text from File. Five of them write: Create Folder, Copy Item, Move Item, Delete Item, and Write Text to File.

## Build from Source

```sh
make check            # project and packaging validation
make harness          # the test suite, on the Mac
make packages         # roothide and rootless .deb, TrollStore .tipa, and sideload .ipa
make deb              # roothide .deb
make deb-rootless     # rootless .deb
make tipa
make ipa
make sim              # Debug build onto the booted simulator
make install          # build for a connected device and update it
```

`make check` needs xcodebuild, ldid, dpkg-deb, and zip; building the web UI also needs npm.

Contributor notes are in [AGENTS.md](AGENTS.md).

## License

Fila's original copyright notice is **Copyright (c) 2026 OwnGoal Studio**. The full notice and MIT terms accompany the source and are embedded in the IPA. [MIT License](LICENSE)

Third-party components retain their own licenses. The IPA embeds `Licenses.json`, available in Settings → About Fila → Licenses. IPA downloads from CI and releases also include `LICENSE.txt` and `Third-Party-Licenses.json`. The dependency review documents upstream provenance limitations. [Third-party notices](Licenses/README.md) · [Dependency review](Licenses/Compatibility.md)

The `.deb` packages are not for the App Store.

Join the community on [Discord](https://discord.gg/vqhDEep2mN).
