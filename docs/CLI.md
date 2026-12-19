# `pinax` CLI reference

Checked against `pinax --help` of the current `main`. Every command takes `-h, --help` and `--library PATH`; `pinax --version` prints the version (only the root help lists it).

- **ID**: an exact object key, or a SHA-256 prefix of at least 6 characters. `ID...` takes several; nothing is written unless all resolve.
- **Library**: a folder with a `catalog.sqlite` (the catalog). A command uses the one `--library PATH` names, else `PINAX_DB`, else `~/Library/Application Support/tech.gitkeniwo.pinax/catalog.sqlite`. It does not follow the app's current library. Quit Pinax before you move a library's folder.
  - `--library` goes before or after the command (`--library=PATH` too) and takes a folder or a database file. A path that does not exist yet is a file if it ends in `.sqlite`, else a folder. `~` and relative paths are expanded; an empty path exits 64. `PINAX_DB` is always the database file.
  - Only `init` and `restore` create a library: `init --library FOLDER` creates `FOLDER/catalog.sqlite`. Every other command exits 66 when it is missing or empty.
  - Refused (77) and left unchanged: a database of another program, a file that is not SQLite, a library made by a newer Pinax, and one whose file or folder is read-only. A library made by an older Pinax is upgraded; older versions cannot open it afterwards.
  - In iCloud Drive (Documents and Desktop too, when macOS reports them as synced), `~/Library/CloudStorage`, `~/Dropbox` or on a network drive, creating one is refused (77). An existing one opens with a warning on stderr; `doctor` refuses it.
- **Credentials**: kept in Keychain, or in `~/Library/Application Support/tech.gitkeniwo.pinax/credentials.json` (mode `0600`) when that file exists. The app's switch in Settings › Backends moves them; the CLI follows with no option of its own, and both must be new enough to know the file. "Keychain" below means whichever is in use. Keychain item `backend.<slug>.<random>`, one for each backend of each library. Backends saved by older versions use `backend.<slug>`, which every library with that slug shares; it keeps working. `import bucket`, `optimize`, `reindex`, `object` and `backend check` fall back to `PINAX_ACCESS_KEY_ID` and `PINAX_SECRET_ACCESS_KEY`; `upload`, `delete --confirm`/`--resume`, `externals migrate --apply` and `import picgo-gallery --backfill-object-metadata` need Keychain. `backend add` and `set-credentials` store the env vars, or prompt on a TTY (exit 78 otherwise). Never arguments. `set-credentials` replaces a backend's own item; for one with an old-format name it writes a new item, keeps the old one for other libraries and says so on stderr. A failed command leaves Keychain as it was. `--replace-credentials` is still accepted and changes nothing. A copied or restored library uses the same items as the original until you change its credentials: the CLI cannot see that, so pass `--keep-credentials` to `backend rm` there, and note that `set-credentials` there changes the new-format item for both.

## Output

`--format table` is the default. `--format json` prints one document on stdout; notes and warnings go to stderr. `reindex`, `backup`, `export` and `rewrite-map` have no `--format` (passing it exits 64): they always print JSON. `usage scan --dry-run` always prints JSON (passing `--format table` exits 64).

| `schema` | Command |
|---|---|
| `pinax.asset.v1` | `show` |
| `pinax.urls.v1` | `url` |
| `pinax.get.v1` | `get` |
| `pinax.curation.v1` | `archive`, `unarchive`, `favorite add\|rm`, `label add\|rm`, `project link\|unlink\|move` |
| `pinax.delete.v1` | `delete` |
| `pinax.pending-deletions.v1` | `delete --pending` |
| `pinax.usage.scan.v1` | `usage scan` |
| `pinax.usage.sync.v1` | `usage sync` |
| `pinax.used-in.v1` | `used-in` |
| `pinax.orphans.v1` | `orphans` |
| `pinax.externals.v1` | `externals list` |
| `pinax.stats.v1` | `stats` |
| `pinax.tag.v1` | `tag add\|rm` |
| `pinax.tags.v1` | `tag ls` |
| `pinax.tag-rename.v1` | `tag rename` |
| `pinax.tag-delete.v1` | `tag delete` |
| `pinax.labels.v1` | `label ls` |
| `pinax.project.v1` | `project add\|show\|set` |
| `pinax.projects.v1` | `project ls` |
| `pinax.project.source.v1` | `project source add\|set\|rm` |
| `pinax.project-delete.v1` | `project rm` |
| `pinax.backend.v1` | `backend add\|show\|set-prefix\|import-picgo` |
| `pinax.backends.v1` | `backend ls` |
| `pinax.backend-set.v1` | `backend set` |
| `pinax.backend-delete.v1` | `backend rm` |
| `pinax.backend.credentials.v1` | `backend set-credentials` |
| `pinax.backend.check.v1` | `backend check` |
| `pinax.old-domain.v1` | `backend old-domain add\|rm` |
| `pinax.old-domains.v1` | `backend old-domain ls` |
| `pinax.note.v1` | `note set\|show\|clear` |
| `pinax.object.v1` | `object head` |
| `pinax.object.get.v1` | `object get` |
| `pinax.optimize.v1` | `optimize` |
| `pinax.compress.v1` | `compress`, `compress redo` (`--format json`) |
| `pinax.compress.file.v1`, `pinax.compress.summary.v1` | `compress`, `compress redo` (`--format jsonl`: one JSON object per line — a file each, then the summary) |
| `pinax.compress.restore.v1` | `compress restore` |
| `pinax.compress.history.v1` | `compress history ls`, `compress backups ls` |
| `pinax.compress.history-show.v1` | `compress history show` |
| `pinax.compress.history-rm.v1` | `compress history rm`, `compress backups rm` |
| `pinax.compress.history-prune.v1` | `compress history prune` |
| `pinax.missing.v1` | `missing` |
| `pinax.database.v1` | `init`, `migrate` |
| `pinax.restore.v1` | `restore` |
| `pinax.rewrite.v1` | `rewrite`, `backend migrate-domain` |
| `pinax.externals.migrate.v1` | `externals migrate` |
| `pinax.runs.v1` | `runs ls` |
| `pinax.runs.show.v1` | `runs show` |
| `pinax.doctor.v1` | `doctor` |
| `1` | `ls`, `upload`, `usage report`, `usage scan --dry-run`, `export`, `backup`, `rewrite-map`, `reindex`, `import bucket`, `import picgo-gallery`, `externals import` |

### `schema` styles

- A document with an integer `"schema": 1` keeps it: these are file formats that scripts and other commands read back (see [FORMATS.md](FORMATS.md)). It never gains a second, string `schema`.
- Every other document is named `pinax.<name>.v1`, and so is any new one.
- `project source ls --format json` prints a bare array of sources, with no `schema`. For the same sources inside a document with one, read `sources` of `project show --format json`.

Keys are snake_case. A missing value is usually `null`, but some documents and the run log entries leave its key out (`runs ls`, `rewrite` and `externals migrate` among them), so read an absent key as `null`.

`runs show --format json` is `{"schema", "run", "entries"}`: `run` has the keys of a `runs ls` item, and `entries` are the objects `--format jsonl` prints one to a line.

## Exit status

| Code | Meaning |
|---|---|
| 0 | Success |
| 1 | Other failure |
| 64 | Bad argument: a bad command line (usage of that command is printed), a malformed or ambiguous asset identifier, or an invalid tag |
| 66 | Not found: catalog, asset, backend, project, source, file or run; also a batch of identifiers with any bad one |
| 69 | Object store or public URL failed |
| 77 | Refused by a safeguard |
| 78 | Credentials missing |

A command naming one asset exits 64 for a malformed or ambiguous identifier (66 if it matches nothing). A batch command (`archive`, `unarchive`, `favorite`, `label`, `project link|unlink|move`, `delete`, and `url` or `get` with several identifiers) exits 66 for the whole batch and names every bad identifier.

## Assets

| Command | Does | Flags |
|---|---|---|
| `upload [FILE...]` | Upload and catalog images | `--project` `--backend` `--format url\|markdown\|html\|json` `--template` `--copy` `--clipboard` `--dry-run` `--force` `--compress/--no-compress` |
| `ls` | List assets | see below |
| `show ID` | Full record, tags, per-project live usage | `--format` |
| `url ID...` | One link per asset | `--format url\|markdown\|html\|json` `--template` |
| `get ID... -o DIR` | Download originals, SHA-256 checked; never overwrites | `--format` |
| `note set ID TEXT` · `note show ID` · `note clear ID` | Asset note | `--format` |
| `tag add ID TAG` · `tag rm ID TAG` · `tag ls` · `tag rename OLD NEW` · `tag delete TAG` | Tags; `ls` counts active assets; `rename` and `delete` apply across the catalog | `--format`; `rename --merge --dry-run`; `delete --confirm --dry-run` |
| `label add COLOR ID...` · `label rm COLOR ID...` · `label ls` | Color labels: `red orange yellow green blue purple gray` | `--dry-run` `--format` |
| `favorite add ID...` · `favorite rm ID...` | Favorites | `--dry-run` `--format` |
| `archive ID...` · `unarchive ID...` | Catalog state only; objects stay | `--dry-run` `--format` |
| `delete ID...` | Delete archived assets for good | see [Delete](#delete) |
| `export --project P` | Project manifest ([schema](../Schemas/pinax-manifest-v1.schema.json)) | `-o FILE` |

`--template` placeholders: `{url} {filename} {name} {width} {height} {key} {project}`. Values are substituted verbatim without escaping (use `--format markdown|html` for escaped output). It cannot be combined with `--format`.

`upload` processes at most four files at once and prints results in argument order. It dedupes by content: a file already in the catalog keeps the object key of its first upload, even from another project, so a project's key prefix picks where a new upload goes, not which assets the project owns. `--force` uploads it again under that key. `--dry-run` makes no network or database writes; without `--format` it prints the planned key and dedupe status. `--clipboard` without paths reads PNG, TIFF or image file URLs from the pasteboard.

### `ls`

| Flag | Values |
|---|---|
| `--project` `--tag` `--backend` | slug / tag; a project's images are its members and what its latest scan references |
| `--members-only` | with `--project`, members only |
| `--state` | `active` (default), `archived`, `all` |
| `--since` `--until` | `YYYY-MM`, `YYYY-MM-DD`, ISO-8601 |
| `--search TEXT` | with `--search-field any\|filename\|key\|note`, `--match contains\|begins\|ends\|matches`, `--case-sensitive` |
| `--key-prefix` | e.g. `blog/2026` |
| `--favorites` | |
| `--label` | a color |
| `--source` | `pinax`, `picgo`, `bucket`, `other-import` (also accepted: `other_import`), `migrated`; repeatable |
| `--sort` | `uploaded` (default), `name`, `size`, `kind`; `--asc` / `--desc` (default) |
| `--limit` | default 50 |
| `--after CURSOR` | next page |
| `--format` | `table`, `json`, `url` |

Paging: JSON is `{"schema": 1, "assets": [...], "next": CURSOR}`. Pass `next` to `--after` with the same sort until `next` is `null`. A cursor from another sort exits 64.

```sh
pinax ls --project blog --label red --sort size --format json
pinax ls --search hero --match begins --search-field filename --format url
```

### Delete

| Form | Effect | Exit |
|---|---|---|
| `delete ID...` | Print the plan only | 77 |
| `delete ID... --dry-run` | Print the plan only | 0 |
| `delete ID... --confirm` | Delete catalog rows and objects | 0 |
| `delete ID... --confirm --include-used` | Also assets that scanned sources reference | 0 |
| `delete --pending` | List unfinished deletes | 0 |
| `delete --resume [--backend B]` | Retry them | 0 |

Refused (77) unless every asset is archived, at most 100 per call, and unused (or `--include-used`). Each object is deleted only if its `x-amz-meta-sha256` matches the catalog. An imported asset's object stays (`deletes_remote: false`); only its row goes.

`pinax.delete.v1`: `plan[]` (`sha256 key backend bytes deletes_remote live_usage`), `results[]` (`key outcome error`). `outcome`: `deleted`, `already_gone`, `superseded`, `refused_mismatch`, `failed`, `removed_from_catalog`.

## Projects and backends

| Command | Does | Flags |
|---|---|---|
| `project add` | New project | `--slug` `--name` `--key-prefix` `--backend` (not needed with only one) `--key-template` `--format` |
| `project ls` · `project show SLUG` | Read | `--format` |
| `project set --slug S` | Change settings | `--name` `--key-prefix` `--backend` `--no-backend` (deprecated) `--usage-tracking tracked\|not-tracked` `--key-template` `--reset-key-template` `--compress/--no-compress` `--longest-edge` `--compression 5..100\|normal\|aggressive` `--output-format automatic\|webp` `--remove-metadata/--keep-metadata` `--convert-to-jpeg heic,webp,avif,jxl,bmp,tiff,png\|none\|default` `--watch on\|off` `--schedule off\|hourly\|daily` `--format` |
| `project rm SLUG` | Remove project; assets and remote objects stay | `--confirm` (else 77) `--dry-run` `--format` |
| `project source ls SLUG` | Usage-scan sources | `--format` |
| `project source add SLUG [PATH]` | Folder or command source. A command gets `PINAX_PROJECT`, `PINAX_SOURCE`, `PINAX_URL_PREFIXES` and `PINAX_DB` (the open catalog) | `--command` `--in` `--label` `--include` `--exclude` `--format` |
| `project source set SLUG LABEL` | Change one source | `--path` `--include` `--exclude` `--clear-include` `--clear-exclude` `--command` `--in` `--format` |
| `project source rm SLUG LABEL` | Remove a source | `--format` |
| `project link P ID...` | Add assets to a project | `--dry-run` `--format` |
| `project unlink P ID...` | Remove assets from a project | `--confirm` (needed if still referenced, else 77) `--dry-run` `--format` |
| `project move ID... --from P --to Q` | Move between projects | `--confirm` `--dry-run` `--format` |
| `backend add` | New backend | `--slug` `--endpoint` `--bucket` `--url-prefix` `--region` (default `auto`) `--no-credentials` `--replace-credentials` `--format` |
| `backend ls` · `backend show SLUG` | Read; credentials redacted | `--format` |
| `backend set SLUG` | Update endpoint, bucket, or region; public URLs and objects stay | `--endpoint` `--bucket` `--region` `--confirm` (needed for bucket change if assets or pending deletions exist, else 77) `--dry-run` `--format` |
| `backend rm SLUG` | Remove an unused backend and its Keychain item; an old-format item is kept, with a note on stderr | `--confirm` (else 77) `--keep-credentials` `--dry-run` `--format` |
| `backend set-credentials --slug S` | Store credentials (prompted) | `--replace-credentials` `--format` |
| `backend check --slug S` | Check endpoint, access key, bucket and public URL; only reads; any failure exits 69 | `--format` |
| `backend set-prefix SLUG URL` | Change the URL prefix; old one is kept | `--format` |
| `backend old-domain ls\|add\|rm B [PREFIX]` | Old URL prefixes | `--format` |
| `backend migrate-domain` | Preview, then `--apply --from-run ID` | `--backend` `--to` `--from` `--project` `--keep-old-domains` `--diff` `--allow-source` `--format` |
| `backend import-picgo` | Import PicGo's S3 settings | `--path` `--no-credentials` `--replace-credentials` `--format` |

`pinax.backend.check.v1`: `backend`, `ok`, `checks[]` (`name status detail fix`) and `bucket_has_images` (`null` if the list did not tell). `name`: `endpoint`, `credentials`, `bucket`, `public-url`. `status`: `pass`, `fail`, `not_checked` (an earlier check failed, or the bucket has no object to open). The table prints `PASS`, `FAIL` or `SKIP`. At most one page of the bucket is listed and nothing is written to it.

An R2 address pasted with its bucket (`https://ACCOUNT.r2.cloudflarestorage.com/BUCKET`) is accepted as `--endpoint`; the bucket is taken off and must match `--bucket`.

### `init` on a terminal

`init` asks questions only when stdin and stderr are both terminals, the format is `table`, and `--no-input` is absent. Anything else only creates the catalog: stdout and the exit status are the same as always, and nothing waits for input. The catalog's path stays alone on stdout; questions and messages go to stderr.

The questions, each with its default in brackets (Enter takes it; a wrong answer re-asks that question with the reason): connect a bucket now (default no) → use PicGo's settings, if `~/.picgo/config.json` has an S3 block → Cloudflare R2 or other S3 → endpoint → bucket (taken from a pasted R2 address) → public URL → region (other S3 only; R2 uses `auto`) → access key ID → secret (not shown) → a name for the backend. Then it runs `backend check` and shows each line. Nothing is saved until the check ran and you choose `save`; after a failed check `save anyway`, `edit answers` and `cancel` are offered. Last, it offers a first project and prints an upload command.

On a catalog that already exists, `init` prints its path, counts backends and projects, and names what is missing with the command for it; it changes nothing. With no backend it asks the questions above. With `PINAX_S3_ENDPOINT` set it does not ask. Ctrl-D ends the questions: nothing half-added is saved, the terminal's echo is restored, exit 130.

## Usage scans and reports

| Command | Does | Flags |
|---|---|---|
| `usage scan --project P` | Scan sources and ingest | `--dry-run` `--run-commands` `--allow-empty` `--format` |
| `usage sync --project P` | Ingest a usage document ([format](FORMATS.md#usage-scan)) | `-f FILE` `--allow-empty` `--format` |
| `usage report --project P` | Live references | `--old-domains` `--source REF` `--format` |
| `used-in ID` | References to one asset | `--project` `--format` |
| `orphans` | Active, unpinned, unused, non-favorite assets | `--project` `--min-scans` (default 2) `--format` |
| `externals list` | URLs that match no asset | `--project` `--domain yours\|other` `--format` |
| `externals import [URL...]` | Claim your-domain URLs into the catalog | `--project` `--all` `--dry-run` `--format` |
| `externals migrate` | Copy other-domain images to your bucket; preview, then `--apply --from-run ID` | `--project` `--host` `--url` `--backend` `--allow-source` `--compress/--no-compress` `--format` |
| `stats` | Totals and uploads by day (local time; `TZ`) | `--project` `--format` |

`orphans` is the app's Unused Images. It always prints a lower-bound warning first, and lists the projects that have fewer than `--min-scans` completed scans: with `--project`, usage from other projects is ignored. A scan import is one transaction, so a failed import leaves the current scan as it was; an empty scan after a nonempty one is refused unless `--allow-empty`.

## Rewrites

| Command | Does | Flags |
|---|---|---|
| `rewrite --project P` | Preview URL rewrites in sources; `--apply --from-run ID` writes it | `--map FILE` `--from-prefix` `--to-prefix` `--verify` `--diff` `--allow-source` `--run-commands` `--format` |
| `rewrite-map --backend B` | Current and retired prefixes as JSON | |
| `runs ls` · `runs show ID` | Run history and logs | `ls --category migrations\|maintenance\|library` `--kind` (repeatable) `--state running\|finished\|failed\|interrupted\|cancelled` `--warnings-only` `--no-previews` `--limit` (default 20) `--format`; `show --warnings-only` `--format table\|json\|jsonl` |

## Objects and maintenance

| Command | Does | Flags |
|---|---|---|
| `object head --backend B KEY` | Object headers | `--format` |
| `object get --backend B KEY -o FILE` | Save object bytes; never overwrites | `--format` |
| `optimize` | Measure (`--dry-run`) or apply (`--apply`) in-place JPEG and PNG recompression; a PNG stays a PNG | dry-run: `--backend B` `--only jpeg\|png` `--prefix` `--name` `--match GLOB` `--asset ID` `--sample` `--longest-edge` `--compression` `--keep-metadata` `--seed` `--format`; apply: `--from-run ID` `--originals-dir DIR` `--limit` `--confirm` (else 77) `--format` |
| `compress [files] PATH…` | Compress image files, and the images in folders, on disk. Follows Settings ▸ Compress by default; pass `--builtin-defaults` to ignore saved settings (requires a placement flag unless `--dry-run`; an unspecified side of `--same-format`/`--new-format` defaults to `beside`). Originals that are overwritten or removed are cloned to `~/Library/Application Support/tech.gitkeniwo.pinax/Originals/<run>/` (`PINAX_ORIGINALS_DIR` overrides) and read back first. Files compressed before are skipped. Records a `local_compress` run when there is a library | placement: one of `--in-place` (`--replace-converted`), `--beside`, `--out DIR`, or `--same-format`/`--new-format replace\|beside\|DIR`; settings: `--compression 5..100\|normal\|aggressive` `--convert`/`--output keep\|jpeg\|png\|webp\|auto` `--adaptive/--no-adaptive` `--longest-edge PX\|none` `--scale 75%\|0.75\|none` `--strip-metadata/--keep-metadata` `--keep-larger/--no-keep-larger` `--builtin-defaults`; `--dry-run` `--format table\|json\|jsonl`; 1 if any file failed |
| `compress restore RUN` | Put a run's originals back (copies beside or in another format go to Trash); a file changed since is left alone (77); imported runs, and images the app added to Photos, cannot be restored (77) | `--index N` (repeatable) `--format` |
| `compress redo RUN` | Restore a run's files and compress them again; preserves existing placement unless overridden; imported runs cannot be redone (77) | `--index N` (repeatable), placement and settings flags of `compress`, `--format table\|json\|jsonl` |
| `compress history ls \| show RUN` | List compress runs newest first; inspect every image in one run (`backups ls` aliases `history ls`). An image the app added to Photos has no output file and nothing to restore (`added_to_photos`) | `--format` |
| `compress history rm` | Delete compress history records, backed-up originals, or both (`backups rm` aliases `history rm`) | `RUN…` or `--all` or `--older-than 7d\|12h\|30m`; `--index N` (repeatable, single run); `--record-only\|--trash\|--keep-record`; `--confirm` (else 77) `--dry-run` `--format` |
| `compress history prune` | Prune expired backups and history records per Settings or overrides | `--older-than 7d\|12h\|30m` `--keep-history with-originals\|7d\|90d\|365d\|forever` `--dry-run` `--format` |
| `missing` | Check catalog records against the bucket (the app's Bucket › Missing Objects); `--apply` removes confirmed-missing unused records | `--backend` `--apply` `--format` |
| `init` | Create the database, print its path; on a terminal, offer to connect a bucket (see below) | `--format` `--no-input` |
| `migrate` | Migrate the database | `--format` |
| `doctor` | Integrity, location, and external encoder (`cjpeg`, `oxipng`; missing tools warn and fall back to ImageIO) checks; without a catalog, one failed `catalog` check (exit 1) | `--format` |
| `backup` | Whole database as JSON; includes local compress history records (never image files) by default | `-o FILE` `--include-compress-history/--no-compress-history` |
| `restore FILE` | Into an empty catalog, created if missing; imports compress history without overwriting local runs (imported runs cannot be restored or redone) | `--format` |
| `reindex --backend B` | Rebuild asset rows from object metadata. A missing backend is rebuilt from `PINAX_S3_*` with a new Keychain item that has no credentials yet; while it has no assets, credentials come from the env vars, else from an old-format item. Afterwards run `backend set-credentials` | `--dry-run` |
| `import picgo-gallery --backend B` | Import PicGo's gallery | `--path` `--dry-run` `--backfill-object-metadata` `--yes` `--allow-acl-reset` |
| `import bucket --backend B` | Claim unknown, unused bucket objects (the app's Bucket › Not in Library) | `--dry-run` `--format` |
