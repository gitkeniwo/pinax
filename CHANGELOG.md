# Changelog

All notable changes to Pinax. Versions are published on the [Releases page](https://github.com/gitkeniwo/pinax/releases); versions up to 0.3.3 are on the [homebrew-pinax Releases page](https://github.com/gitkeniwo/homebrew-pinax/releases). The procedure is in [docs/RELEASING.md](docs/RELEASING.md).

Entries marked **Upgrade note** need action before or after upgrading.

## Unreleased

## 0.4.12 — 2027-01-02

### Added
- In Upload review, each reviewed card and the summary pill have a settings button that opens one popover for compression quality, Downscale and Keep metadata. A change applies to that review alone and makes only the affected copies again.
- Settings › Compress adds a Transparent images setting: leave transparent images as they are, flatten those at most 0.1% transparent (the default), convert them to JPEG, or convert them to WebP. The command line and Library Optimize behave as before.
- The Compress zone's quick menu offers compression quality in 5% steps plus the current value, adds Keep metadata, and names the submenu Compression Quality when the quality scale is shown.
- The Compress zone's quick menu adds Convert All to, which sets every card's format as its own pill would without changing settings, for this run only; cards without a format pill are skipped.
- The Upload Zone and Compress Zone fit small panels: under 260 pt wide the header keeps the pill, Pin and Close, with Gallery and Settings in the pill's menu. Small panels get a smaller tablet, brackets and title, and a drag takes the whole panel.

### Changed
- Compress Images ends with Done, or Compress Remaining after a cancelled run. History moved to the toolbar, and Trash Compressed Copies and Restore Originals to a ⋯ menu. The Save rows are now named Same format and New format.
- Compressing a batch of JPEGs is faster: up to four files are compressed at once, depending on the Mac, and JPEGs of 256 KB or more are written as progressive without also trying baseline, except at very low quality.

### Fixed
- Drop zone panels stranded on an inactive Space recover, a panel shown again while fading out resizes correctly, and the side preview fades out before its window closes.
- The Drop Zone's side preview no longer takes keyboard focus and closes with its panel.
- The Drop Zone opens a live target when reading the catalog from the menu bar fails.
- Compact Drop Zone panels show the empty state, and Drop Zone settings previews follow Compact layout changes.
- In Drop Zone headers, the library name hides before the project name truncates.
- In Compress Images, waiting images line up with the other rows, names no longer shift when a run ends, and the table's columns stay in line. Adaptive shows as off when unused.
- In the Compress Zone, a batch shows its stack at the size of a single thumbnail.
- Disabled controls in Upload review stay readable.
- Low compression values stay readable on the slider.

## 0.4.11 — 2026-12-27

### Added
- `pinax-sync`, the tool that syncs with the iPhone, is now a download of its own. Settings › Devices › Install fetches it from the release, checks it and puts it in `~/.local/bin`; nothing is downloaded until you click. Pinax keeps a tool it finds there up to date.
- `brew install gitkeniwo/pinax/pinax-sync` installs the tool with Homebrew, for a Mac without the app. Pinax also finds and uses that copy, and leaves updating it to Homebrew.

### Fixed
- 0.4.9 and 0.4.10 were missing `pinax-sync`, although their notes said Pinax bundles it, so Settings › Devices could not install it. Update Pinax to get it.

## 0.4.10 — 2026-12-27

### Added
- Settings › Devices now saves an iPhone pairing token in the Keychain (with an `iPhone token` row to add, change, or remove it, and a "Remember for other iPhones" toggle when pairing), allowing future pairings to issue a QR code directly after Touch ID or password verification, or using a one-off token instead.
- The pairing QR code view adds a Copy Code button (marked concealed on the pasteboard and cleared automatically after a minute or on quit), plus clear recovery cards when the saved token is refused, locked, or offline.
- Paired device details now note when an access key is shared with other paired iPhones ("Shared with …").

## 0.4.9 — 2026-12-26

### Added
- View › Refresh (⌘R) and a Refresh button in the main window's toolbar read the library again, and sync with paired iPhones when sync is enabled.
- Settings › Devices sets up library sync, pairs iPhones with a QR pairing code, and manages paired devices (rename, pause or resume, update access tokens, allow or block deletions, forget, or reset). Pinax bundles `pinax-sync` and installs or updates it from the pane.
- Settings › Compress › Show scale as switches compression sliders and labels between Quality (positive percentages) and Compression (negative reduction percentages), while keeping the bar direction and Normal/Aggressive ticks consistent across Settings, the Compress zone, Batch Compress, Projects, and Optimize.
- Settings › Drop Zone › Look adds a per-zone Separate size while dragging toggle and Dragging & Empty size setting.

### Changed
- The Upload Zone and Compress Zone can now be resized down to 280 pt tall.

### Fixed
- Dragging unsupported files (such as videos, archives, or macOS packages) no longer wakes up or highlights the Upload or Compress drop zones, and unsupported files are rejected immediately before reading them into memory.

## 0.4.8 — 2026-12-23

### Fixed
- Changes another process made to the catalog now show in the gallery, sidebar counts and inspector by themselves, within a few seconds or when Pinax becomes active.
- With several images selected, the inspector shows the Add Tag… and Archive (or Put Back) buttons' labels again; Add to Project… no longer takes the whole row.

## 0.4.7 — 2026-12-20

### Added
- WebP output and recompression across local compression (Settings › Compress, Batch Compress, Drop Zone cards, and `pinax compress --convert webp`) and project uploads (Settings › Projects › Compression, `pinax project set --output-format webp`, and `pinax upload --output-format webp`), preserving transparency and Display P3 color profiles.
- Bundled `jpegoptim` (linked with MozJPEG), `pngquant`, and `cwebp` encoders alongside `cjpeg` and `oxipng` in both the app and the CLI, with Display P3 `iCCP` and optional metadata preservation for quantized PNGs.
- Compress Zone cards can set compression and downscale for one image. Hover a card's compression button for preset pills, click it for an inline slider, or right-click for the Compression and Downscale menus; changing either recompresses from the original backup. Downscale adds 90%, 85%, 80%, 70%, 60% and 40%.
- Homebrew cask and formula now warn when the installed `pinax` CLI and Pinax app versions differ or when only one is installed.

### Changed
- Compression strength now uses a unified 5%–100% scale (default 30% Normal, 64% Aggressive; higher compresses harder) across Settings, Drop Zone, Batch Compress, Optimize, and the CLI (`--compression`, with legacy `--quality` still accepted). Previously saved quality settings migrate automatically.
- Local compression now accepts any smaller copy instead of requiring 10% and 20 kB savings, and strips EXIF, IPTC and XMP metadata by default while keeping color profiles and orientation (toggle Keep metadata in Settings › Compress or pass `--keep-metadata`).
- Drop Zone and Compress Zone cards redraw less and scroll more smoothly, especially during drags and in large batches.
- Closed format choosers no longer block nearby buttons, and the Shelf action bar is centered.

### Fixed
- Dragging images into the app no longer races with clipboard reads, which could crash the app or miss a drag.

## 0.4.6 — 2026-12-18

### Added
- Drop images from other apps on the upload zone, the compress zone and the batch window: photos from Photos at full size, images from Safari and Chrome, and the screenshot thumbnail. Dragging one shows the zones, as a file does. Videos are left out, and a Live Photo gives its still.
- Compressed images from other apps are saved in Downloads, or the folder set in Settings › Compress › Images from other apps. The original is kept like any other, so Restore Original and Compress Again work.
- Settings › Compress › Images from Photos can add the compressed copy of a photo dragged from Photos to Photos as a new item, with the original's date taken, instead of saving it to a folder. The original photo is never changed. If Photos does not allow it, the copy is saved to the folder. Off by default.
- Compress, beside Upload on the menu bar's clipboard card, compresses the image on the clipboard on your Mac. Copied files follow your placement settings; a copied image is saved with the images from other apps.
- A photo from Photos that is uploaded as it is loses its GPS position first, without being encoded again. If that fails, so does the upload.
- Settings › Drop Zone › Look adds a Compact layout and a Transparency slider, and shows a live preview beside the page.
- Settings › Drop Zone › Uploads › Default compression preference sets whether reviewed uploads start with Compress all or Keep originals.
- The Drop Zone header adds buttons to open the Gallery and Drop Zone settings.

### Changed
- Settings › Compress names where copies go in plainer words: Not converted, Converted and Save next to original.
- Refreshed the Drop Zone and Compress Zone panels with glass header and bottom pills, progressive edge blur as cards scroll, floating review controls, and updated card and shelf layouts.
- Updated the app icon and Dock icon choices (`Linenas`, `Linenas*`, `Museumas*`, `Glyphas`).

### Fixed
- A PNG with a few almost opaque pixels, which look no different, now becomes a JPEG like any other opaque PNG.
- Compressing a HEIC, TIFF or other converted file on your Mac leaves it as it is when the JPEG would not be smaller. Choosing JPEG or PNG, or turning on Keep if larger, still converts it. Uploads are unchanged.

## 0.4.5 — 2026-12-14

### Changed
- Changing compression settings now compresses the images made under the old ones again, each from the original Pinax kept. Compress Again does the same on an Already compressed card or batch row, and `pinax compress` has `--force` for it.
- The upload and compress rings are animated with Core Animation, so they run without work on the main thread.
- Lower memory use and idle CPU: thumbnails are capped at 64 MB and decode in two tiers, the Gallery frees its content when its window closes, Settings builds a page only while it is open, and the app hands back freed memory once it is menu-bar-only.

## 0.4.4 — 2026-12-13

### Changed
- The zones are more compact: smaller headers, cards and bottom bars fit more in the same panel, and each card stays on one line as its format pill shortens to “→ JPEG”. Compress Again and Show Original are icons.
- A finished card, and a finished batch, takes a ✕ on hover, also in the context menu, that removes it from the zone.
- A card's format is read from the file itself, so a renamed file shows the format it really holds.
- A zone is resized by dragging its edge; the corner grip is gone and the edges show resize cursors. A zone stops at the height that fits beside the other one.
- An unpinned zone hides after the configured delay however it was shown, from the menu bar or ⌘⇧D included, and each interaction with it starts the delay over.
- Settings pages keep their content below the title band at every window size.

### Fixed
- The Drop Zone and Compress Zone panels no longer flash or jump when you switch Spaces or apps.
- Show Original in Finder brings Finder to the front.

## 0.4.3 — 2026-12-12

### Added
- Compressed uploads and Optimize use mozjpeg for JPEG and oxipng for PNG. Both come with the app and the CLI. The CLI zip now holds `bin/pinax` and `libexec/pinax/`.
- Convert to JPEG: each project picks which formats a compressed upload converts, from HEIC, WebP, AVIF, JPEG XL, BMP, TIFF and PNG, in Settings › Projects › Compression or with `pinax project set --convert-to-jpeg`. All but WebP and AVIF are on by default. Transparent images become PNG instead.
- The Drop Zone review can change that choice for one image before it is uploaded.
- Compress images on your Mac without uploading them. A Compress drop zone sits beside the upload zone; drops larger than the Settings threshold open a batch window with a table, grid and inspector; and Window › Compress Images… (⇧⌘K) opens it directly. Settings › Compress sets quality, format, adaptive encoding, metadata, downscaling, where copies go and how long originals are kept. The zone is off by default.
- Compress History (⌥⇧⌘K) lists each run and image with before and after sizes, and can restore originals, delete backups or move compressed copies to the Trash.
- Optimize shrinks PNGs in place too. A PNG stays a PNG at the same URL; one a 256-color palette can't hold without visible change is left alone as "too many colors". `pinax optimize --only jpeg|png` picks one format, and the JSON report adds `formats`, `selected_formats`, `untouched.by_format` and the `too_many_colors` skip reason.
- Local compression in the CLI (`pinax compress`): follows Settings ▸ Compress by default (or `--builtin-defaults`), adds `--beside`, `--same-format`, `--new-format`, `--scale`, `--adaptive`/`--no-adaptive`, `--keep-metadata`, `--no-keep-larger`, `--format json` (`pinax.compress.v1`), and `--index` on `compress restore`/`redo`; adds `compress history ls|show|rm|prune` (with `--confirm`/`--dry-run`, `--record-only`, `--trash`, `--keep-record`, and `--all`), `doctor` external encoder checks (`cjpeg`/`oxipng`), and `backup`/`restore` compress history support (`--include-compress-history`/`--no-compress-history`).

### Changed
- With compression on, JPEG XL, BMP and TIFF uploads are now converted, and a transparent HEIC becomes PNG instead of a JPEG on white.
- AVIF, JPEG XL and BMP files can be uploaded as they are.
- Reports › Optimize keeps one layout before and after measuring: the settings card holds the buttons, and the summary by format and the table show from the start.
- An Optimize run's recorded options no longer include the upload convert set.
- The Drop Zone panel and the new Compress zone each keep their own placement, size, layout and appearance.

## 0.4.2 — 2026-12-08

**Upgrade note:** adds catalog migration `v9_performance_indexes`. Back up the catalog before upgrading (Settings › Maintenance › Backup); older versions cannot restore backups made after the upgrade.

### Added
- Settings › Backends › All Backends › Keep all keys in a file stores backend credentials in `credentials.json` (mode `0600`) instead of Keychain, which avoids the keychain password prompt after updates. Other apps running as you can read the file. Switching moves every key, both ways, and the CLI follows. Keychain stays the default.

### Changed
- Faster library opening, queries, and CLI commands: catalog inspection checks the database and WAL in place without copying when safe, `v9_performance_indexes` speeds up filtering and lookups, and run-log writes are batched.
- Faster usage scans, rewrites, and network operations: usage scans skip unchanged files using an incremental scan cache, while usage sync, rewrite planning, image compression, and S3/HTTP requests run concurrently.
- Smoother Library and Gallery responsiveness: debounced search, isolated UI state updates, cached view snapshots, and faster scrolling, selection, and grid/table rendering.
- Faster launch and media loading: cold startup loads the first view in parallel, Quick Look opens immediately with off-main placeholder generation and neighbor prefetching, thumbnails prioritize visible items and coalesce duplicate requests, and background folder watching and drag tracking avoid main-thread work.

## 0.4.1 — 2026-12-05

**Upgrade note:** only `pinax init` and `pinax restore` create a catalog now. Scripts that relied on another command creating one must run `pinax init` first.

### Added
- Several libraries on one Mac, one open at a time. File › New Library…, Open Library… and Switch Library, and Settings › Libraries, which also renames and locates them and removes them from the list without deleting files. Switching relaunches Pinax and is refused while a task runs. Not available when the app is started with `PINAX_DB`. Quit Pinax before you move a library's folder.
- The sidebar and the path bar show the library's name. The Drop Zone and the menu bar panel show it when there is more than one.
- First-run setup sheet on the main window: connect an R2 or other S3 bucket, enter its keys, check the connection, then optionally create a first project. The connection can be filled in from PicGo's config, and when PicGo's gallery file is present the sheet offers to preview and import its images before the project step with progress in the status bar. The menu bar's and the Drop Zone's Set Up Backend… open it.
- `pinax init` on a terminal offers to connect a bucket: it asks for the endpoint, bucket, public URL and keys, runs the connection check, and saves only after you agree. It can import PicGo's settings and create a first project. On an existing catalog it reports what is missing. `--no-input`, a non-terminal or `--format json` keep the old behavior: only the catalog is created.
- `pinax backend check --slug S` checks a backend's endpoint, access key, bucket and public URL. It only reads.
- `--library PATH` on every CLI command chooses the library by its folder or database file. It comes before `PINAX_DB`.
- `pinax project add` may omit `--backend` when there is only one backend. `upload` and `doctor` say how to add a backend when there is none.

### Changed
- The app opens the library that was current when it last ran. If that one is missing, newer, read-only, unreadable or not a Pinax library, the window says so and offers Try Again, Locate… or Show in Finder, another library and the default one; no library is created and the default one is not opened instead. Only a first launch creates the default library. Started with `PINAX_DB`, the app no longer creates a missing catalog either.
- The app asks before it opens a library in a synced folder or on a network drive, and before it upgrades one made by an older version. It asks once. The default library of an existing installation opens as before the first time.
- Settings › General and Reveal Library in Finder show the library that is open.
- The app calls the database you open a library, not a catalog: the File menu, Settings › General, the backup and restore dialogs and empty-state texts say Library. The file is still `catalog.sqlite`, and the CLI is unchanged. Missing objects' review counts records, not “library”.
- `pinax restore` into a catalog that is not empty now suggests `--library` with a new folder, not moving `catalog.sqlite` away.
- Settings › Backends › New Backend takes the access keys, and checks the connection before saving.
- Without a backend the Drop Zone says so and takes no drops.
- CLI commands other than `init` and `restore` exit 66 when the catalog is missing instead of creating an empty one.
- A SQLite database that is not a Pinax catalog is refused and left unchanged. So are a catalog made by a newer version, now also its `-wal` and `-shm`, and one whose file or folder is read-only.
- Documents and Desktop folders that macOS reports as synced by iCloud count as synced storage, and so does a folder reached through a symbolic link. An empty file there no longer lets a catalog be created.
- Each new backend gets its own Keychain item, `backend.<slug>.<random>`, so libraries with the same slug no longer share keys. Existing items keep working. Changing the credentials of a backend with an old item writes a new one and keeps the old one; removing such a backend with the CLI keeps its item. If the catalog cannot be changed, the Keychain stays as it was. `--replace-credentials` is accepted and no longer needed.
- The current project, the Drop Zone's Upload into, automatic scan marks, allowed command sources, and Optimize Images' prefixes and Originals folder are kept per library. The values so far go to the default library; the app started with `PINAX_DB` keeps its own for that path, so command sources there must be allowed again.
- Removing a backend in the app also removes its old-format Keychain item when no other library on this Mac's list uses it. Started with `PINAX_DB`, the app keeps such items.
- After `pinax reindex` recreates a lost backend, store its credentials with `pinax backend set-credentials`.
- Command sources run with `PINAX_DB` set to the open catalog.
- A backend's fields are validated the same way in the app and the CLI. A bucket at the end of a pasted R2 endpoint is taken off.

### Fixed
- Two libraries no longer overwrite each other's rewrite backups or delete each other's migration downloads. An external image migration prepared before this version must be prepared again.
- The menu bar's first-run panel shows on a first launch, and follows backends as they are added and removed.
- Settings › Projects without projects or a backend no longer overflows its window, and offers Add Backend….

## 0.4.0 — 2026-12-03

### Added
- **In-place image optimization:**
  - Settings › Maintenance › Optimize Images measures eligible JPEG images per backend and prefix with a quality slider, summarizes estimated savings by filename, folder and individual image in a Measurement Report sheet, and overwrites objects in place after saving originals to a chosen folder.
  - `pinax optimize --apply --from-run ID --originals-dir DIR [--limit N] --confirm` overwrites selected JPEGs in place using conditional `If-Match` uploads, saves the originals first, and recovers interrupted runs on the next launch or command.
- **Missing objects reconciliation:**
  - Settings › Backends › Tools › Missing objects checks a backend's bucket for objects deleted outside Pinax, shows removable records, still-used document references and unverified errors in a review sheet, and cleans up stale local records and unfinished deletions without deleting remote objects.
  - `pinax missing [--backend SLUG] [--apply]` previews or removes confirmed-missing unused records from the local catalog.
- **Public link health checks:**
  - Settings › Backends › Domains shows whether the backend's current public URL opens, with error-specific guidance (DNS, TLS, 403, 404, timeout or 5xx) and Check / Check Again.
  - Drop Zone cards, the Gallery Inspector and a dismissible Gallery banner surface unreachable public links; thumbnails and original downloads fall back to signed S3 reads when public links fail or serve stale bytes.
- **Catalog management operations:** delete projects (`pinax project rm`, Settings › Projects `−`), delete unused backends (`pinax backend rm`, Settings › Backends `−`), edit backend connection settings (`pinax backend set`, Settings › Backends › Connection `Edit…`), rename projects in Settings › Projects, and rename, merge or delete tags (`pinax tag rename`, `pinax tag delete`, Sidebar › Tags).
- **Activity Panel expansion and log export:**
  - Run logging now covers Maintenance (`usage scan`, `usage sync`, command source tests, `missing`, `doctor`, `reindex`, `backup`, `restore`, schema upgrades) and Library operations (uploads, imports, permanent deletions), coalescing single-file uploads into a daily run per backend.
  - Filter runs by category, previews or warnings in the Activity Panel and with `--category`, `--kind`, `--state`, `--warnings-only` and `--no-previews` in `pinax runs ls` / `pinax runs show`.
  - Export any run's full log as `.log` or `.jsonl` from the Activity Panel or run row context menu.
- **Complete `--format json` coverage:** all remaining `pinax` CLI commands (`usage scan`, `usage sync`, `get`, `object get`, `url`, `init`, `backend`, `project`, `note`, `tag`, `missing` and `runs`) now support structured JSON output.

### Changed
- **Library Inspector redesign:** reorganized into grouped floating cards with a single-line size and dimensions strip under the preview, full-width Source & Link fields with a split Copy button, inline Note editor, native project switches, and copy buttons for Key and SHA-256.
- **Quality slider:** Settings › Projects › Compression and Settings › Maintenance › Optimize Images share a slim capsule quality slider (`40–100%`) with preset ticks (`60 / 75 / 85`, Low / Medium / High).
- **Plaintext Access key ID:** `Access key ID` is shown in plain text when entered in Settings › Backends › Credentials and `pinax backend set-credentials` (Secret access key remains hidden).
- **S3 deletion diagnostics:** unexpected `HEAD` errors during deletion probe the S3 XML error code and message so the Archived deletion banner shows actionable reasons.

### Fixed
- Long event details in the Activity Panel truncate cleanly instead of overflowing log rows, and the panel adapts at minimum window width with improved selection, empty states and pagination for large runs.
- Domain `HEAD` health probes in the Inspector only run after a signed thumbnail fallback succeeds.

## 0.3.5 — 2026-11-29

**Upgrade note:** adds catalog migrations `v6_asset_source_sha256`, `v7_domain` and `v8_domain_default_port`. Back up the catalog before upgrading (Settings › Maintenance › Backup); older versions cannot restore backups made after the upgrade. `ls --project` and the project image counts now include more images; scripts that need the old list pass `--members-only`. Domains of one backend that differ only by their default port (`https://img.example.com` and `https://img.example.com:443`) are merged on upgrade: the current domain is kept, otherwise the older entry in the list of old domains. If two backends have such a pair, the catalog does not open and the error names both; remove one of them before upgrading, with `pinax backend old-domain rm BACKEND URL`.

### Added
- Upload compression per project (format, quality percentage, maximum dimensions and metadata stripping) in Settings › Projects, on Drop Zone cards and as an option when migrating external images.
- Drop Zone review before uploading, animated Drop Zone panel and a live preview with Replay in Settings › Drop Zone.
- Automatic scans via folder watching, schedules and approved command sources, configurable in Settings › Projects and the CLI.
- `pinax optimize` (with `--dry-run` and `--match GLOB`) to measure or recompress stored images in place.
- CLI curation and inspection commands: `archive`, `unarchive`, `favorite`, `unfavorite`, `label`, `project link`/`unlink`/`move`, `delete --permanent` for archived assets, `asset show`, `tag ls`, `label ls`, `get`, `object head`/`get`, `usage used-in`/`stats`, copy templates, and gallery-style filters on `ls`.
- `pinax ls --project P --members-only` lists the project's members only.
- `--format json` across read commands and a unified CLI exit-status table.

### Changed
- A usage scan links a URL to its image whichever backend holds it, by any registered domain; when several domains match, the longest one wins. A project's backend now only decides where uploads go, and a project without one can be scanned. Links that stayed external before are linked by the next scan.
- A project's images are its members and the images its latest scan references. This applies to `ls --project`, the project views and the project image counts. Orphans, deletion, manifest export and statistics still go by members.
- A default port counts as no port (`:443` on `https`, `:80` on `http`) when matching, counting and rewriting links and when comparing domains. The catalog is migrated, and restoring an older backup applies the same rule.
- Protocol-relative image links (`//...`) are recognised and rewritten in scans and rewrites.
- A project without a backend is given the backend when the catalog has only one, on opening, and when a second backend is added. `doctor` lists projects without a backend when there are several.
- `project set --no-backend` is deprecated. It works as before, but with one backend the project gets that backend again the next time the catalog is opened.
- Settings › Backends: Add Old Domain is now Add Domain. An old domain's menu has Make Current, which changes the domain new links use and rewrites no file. Switch Without Rewriting… is removed; to switch to a new domain without rewriting, add it, then make it current.
- Settings › Projects: the Backend menu no longer offers Inherit / none, and the header shows the project's image count next to its references.
- Inspector: Used In comes before Projects, and its rows show the line number, then the project and path. A project that references an image without having it as a member now reads “Referenced, not a member” with its switch off. The note about live usage under Projects is removed.
- Favorites are kept out of orphans.

### Fixed
- The menu bar panel keeps a fixed height while turning between Home and Library.
- Settings: brace groups in source patterns stay whole when split, and the compression quality slider draws as one continuous track.

## 0.3.4 — 2026-11-20

### Changed
- Pinax is open source under the GLWT Public License, and releases are downloaded from this repository's Releases page.
- The app and the CLI are signed with a stable self-signed certificate, so Keychain keeps "Always Allow" for backend credentials across updates. Keychain asks once more on the first update to a signed version.

### Added
- Nightly builds of `main` as a rolling `nightly` prerelease.

## 0.3.3 — 2026-11-12

### Added
- Domain moves are now available in the app: Settings › Backends lists the current and old domains with their link counts, and offers Move to New Domain…, Move N Links to Current…, Add Old Domain, Switch Without Rewriting… and Remove for unused old domains. Checks run in the main window with progress, Continue in Background, a review sheet, Show Changes… and the shared activity panel.
- `pinax backend migrate-domain --from OLD` moves only the links on the named old domains to the current domain, without changing the prefix.
- `pinax backend old-domain ls` shows each old domain's link count, with `--format json`; `pinax backend show` reports the current domain's link count.
- Usage has a domain menu that filters Files and Images by current or old domain, with counts, an empty state and Move N Links to Current….
- The Storage sidebar groups the catalog by backend, and the Library tab has optional Projects and Time shortcut sections. Project rows open to their source folders and files, the Time tab opens the current year, and the Tags header has a `+`.
- The Table has an optional Domain column, and the Domain header sorts it.

### Changed
- Domain link counts now agree across Settings, Projects, Usage, the migration sheet and the confirmation sheet, including links to images that are not in the catalog.
- A domain belongs to one backend: registering, switching to or moving to a domain owned by another backend is refused.
- Links written with an uppercase scheme or host are now counted and rewritten; the path still matches exactly.
- Show Changes… uses a read-only text view, so large diffs appear immediately and can be selected, copied and scrolled horizontally.
- The activity log supports shift-click ranges, command-click, ⌘A and ⌘C, and run rows have Copy Log.
- After Switch Without Rewriting or Add Old Domain, Pinax scans the affected backend's projects.

### Fixed
- Grid thumbnails stay inside their cell when a late or retried image arrives, so images no longer draw over other cells and date rows.
- Sidebar section headers no longer show a system disclosure triangle on hover, and the `+` and shortcut arrows stay aligned.
- The Switch Without Rewriting sheet explains what it changes.

## 0.3.2 — 2026-10-31

**Upgrade note:** adds catalog migration `v5_run`. Back up the catalog before upgrading (Settings › Maintenance › Backup); older versions cannot restore a backup made after the upgrade.

### Added
- URL rewrite engine: `pinax rewrite` previews exact or prefix rules in a project's source files, checks the new URLs, shows a diff and records the run. `pinax rewrite --apply --from-run` writes only an unchanged preview.
- Rewrite and migration logs: `pinax runs` lists runs, and `pinax runs show` prints their events, changed files and raw JSONL log.
- `pinax backend migrate-domain` moves a backend to a new URL prefix across projects, keeps the old domains, and refuses unsafe or stale rewrites.
- Externals › Other Domains: bulk preview loading, multi-select previews, and Migrate to Bucket… with a confirmation sheet, progress and per-image results. Migrated images keep their source URL and are labelled Migrated.
- CLI: `pinax externals migrate` prepares an Other Domains migration, and `--apply --from-run` uploads and rewrites it.
- Activity slot in the status bar and the View › Show Activity Panel panel (⇧⌘Y), covering uploads, downloads, deletes, scans, imports, previews, rewrites and migrations, with events, raw logs, filters, changed files and Copy Log.
- Source filters now include all five sources, including Migrated and Other Imports, in both the find strip and the sort menu.

### Changed
- Other Domains previews load on demand or in bulk, with host totals, image bytes, pixel dimensions and type in the inspector, table and grid. The Group pop-up switches between domain and file grouping.
- The status bar now shows one activity slot with `+N` for concurrent work, instead of one status per operation.
- The activity panel remembers its height and run-list width per window, and its log rows support selection and copying.

### Fixed
- The centre column stays inside the window at its minimum width; the Externals scope bar and activity panel adapt, and Used In drops before Size.
- The migration sheet aligns its summary, host and image rows, old cached previews gain their size, and image-strip tiles stay square.
- The activity panel, activity slot and migration sheet use the project's teal instead of the system blue.
- The app loads `http://` preview images.

## 0.3.1 — 2026-10-29

**Upgrade note:** adds catalog migration `v4_project_key_template`. Back up the catalog before upgrading (Settings › Maintenance › Backup); older versions cannot restore a backup made after the upgrade.

### Added
- Per-project object key templates: parse, check, warn and store a template for each project. A new object key never overwrites an existing object, including one still pending deletion.
- CLI: `pinax project add/set --key-template`, `--reset-key-template`, and a key-template column in `pinax project ls`.
- Settings › Projects › Storage: key template editor with an Insert `{}` popover and a live example key.

### Changed
- Settings redesigned (GUI7): a sidebar window whose icons and selection match the main window; General, Gallery, Appearance, Drop Zone, Maintenance, Projects and Backends rebuilt on one set of grouped-form parts. The window's height and the sidebar's and list column's widths are draggable and remembered.

## 0.3.0 — 2026-10-26

### Changed
- New look (GUI6) in a gruvbox palette across the sidebar, grid, jump bar, month headers, inspector, Overview, Externals and Usage.
- Sidebar Catalog rows drawn as a tree with arc lines; chevrons removed.
- Overview: hero band, heat map, Uploads chart and grouped lists. An empty period's chart starts from 0 and draws no average line.
- Inspector: header with stat pills and bands, link icon buttons, a page-specific empty state.
- Externals and Usage: new row, scope bar and inspector layouts; Usage lists Files first, with a sortable folder list.

### Added
- Menu bar Library page: the storage bar splits by file type, project or backend.
- Menu bar panel: ⌘D opens the gallery, ⌘, opens Settings.

### Fixed
- A grid click lands on the cell under the pointer; a wide thumbnail no longer takes the next cell's clicks.
- The menu bar panel's first open no longer plays the card animation.

## 0.2.3 — 2026-10-22

### Added
- Menu bar panel home page: clipboard card, the eight most recent uploads, and a first-run view.
- Menu bar icon states: upload progress ring, a dot for an unseen failure, a ✓ after a copy.
- Menu bar statistics card that unrolls into a Library page, like a Control Center module.

### Fixed
- A batch in which every upload failed no longer copies old URLs again.
- Every upload failure shows the menu bar dot.

## 0.2.2 — 2026-10-21

**Upgrade note:** adds catalog migration `v3_pending_deletion`. Back up the catalog before upgrading (Settings › Catalog › Back Up); older versions cannot restore backups made by 0.2.2.

### Added
- Archived › Delete Permanently…: removes the asset and its bucket object. Deletion is staged; an unfinished deletion shows a banner and a ⚠ badge and can be resumed.
- Externals › Your Domains: Import into Catalog and Import All…; Settings › Backends › Unreferenced Objects imports bucket objects the catalog does not know. CLI: `pinax externals import`, `pinax import bucket`.
- Source tags: shown in the grid caption, a Table column, the Inspector and the ⌘F filter, and printed by `pinax show`. View › Show Source Tags toggles them.
- Externals: info button, first-visit card, sort, Group by File.
- Settings › Appearance › Menu Bar Icon: seven icons.

### Changed
- App Icon list trimmed to seven; Ivory Glyph is the default everywhere.
- Archiving or putting back hands the selection to the next image without a jump; Edit and View menu items enable and disable as the selection changes.

### Fixed
- Resizing the window or opening and closing the sidebar and inspector keeps the top row in place.
- The usage scanner reads a `<…>` URL up to its closing bracket, spaces included.

## 0.2.1 — 2026-10-10

### Fixed
- Changing the grid's column count below the top keeps the anchored image in place and moves the scroller one way, instead of jumping away and back during the fade. Scrolling during the change ends it at once; a click before the new grid shows does nothing.

## 0.2.0 — 2026-10-09

### Added
- Projects: one current project (Project menu, title-area picker, Choose Project… ⌃0); project sources and Scan Now. CLI: `pinax project source ls|add|rm`, `pinax usage scan`.
- Reports › Overview, the default report: heat map, Uploads chart, metric cards, tags, By Kind / By Backend, Usage by Project.
- Usage per current project, with Images, Files, Open File, Reveal, Copy New URL and Show in Library.
- Externals split into Your Domains and Other Domains, grouped by domain in Grid and List views. Old domains can be registered (`pinax backend old-domain`, Settings › Backends › Old Domains).
- Orphans: an untracked set and a "Not yet scanned" group.
- Catalog backup and restore: Settings › Maintenance › Backup, File › Import / Export Catalog Backup…, `pinax restore FILE`. Restoring into a non-empty catalog asks twice and offers to save the current catalog first.
- Drag images out of the grid and table as text in the default copy format.
- Double-click opens Quick Look; Add Tag… and Edit Note… open popovers; table rows have the grid's context menu.
- Drop zone: translucent glass, Shelf grid layout, Look settings, an upload ring on each thumbnail, a resizable panel that remembers its size, Settings › Drop Zone › Upload into and Size.
- Settings › Appearance › App Icon: selectable Dock icons that can follow the system appearance.

### Changed
- Inspector redesigned as one flat column of sections, always docked, on sidebar material.
- Settings pages rebuilt as grouped forms.
- Every empty state uses the system's standard empty-state view.
- Grid cells are square in both modes; the original-aspect mode crops like Photos.

### Fixed
- An untouched Edit Note draft is no longer saved over a mixed selection's notes; Esc that closes the popover does not save.
- Usage and Externals no longer show the library's selection.

## 0.1.0 — 2026-09-27

First public release.

### Added
- Command-line catalog `pinax`: backends and projects, signed S3 upload with deduplication, list / url / show, notes, usage scans, backend domain migration, PicGo gallery import, doctor and recovery.
- macOS app:
  - gallery with Time, Collections, Catalog (key-prefix tree) and Reports navigators;
  - grid and table views with month groups, a jump bar and an in-content find strip;
  - continuous zoom, sorting and selection;
  - tags, notes, project membership, Favorites, color labels and Archive;
  - Copy As and custom copy formats, Download Original;
  - Quick Look with paging.
- Drop zone panel: stays after a drop, pin and ×, Auto Hide durations, icon buttons, hover preview, upload progress in the status bar. Show Drop Zone in the menu bar.
- Settings: General, Drop Zone, Projects, Backends.
- Homebrew distribution: `brew install --cask gitkeniwo/pinax/pinax` and `brew install gitkeniwo/pinax/pinax`.
