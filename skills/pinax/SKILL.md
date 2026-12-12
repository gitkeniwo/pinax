---
name: pinax
description: Drive the `pinax` CLI for a Pinax image catalog (macOS, S3-compatible bucket) and local image compression. Use to set up a library, import an existing bucket, compress local images, measure or apply JPEG/PNG recompression, list/search images, get URLs or Markdown links, upload, tag/label/archive, check where an image is used, or clean up unused images.
---

# pinax

Local SQLite catalog of objects in the user's own bucket. Flags: `pinax <cmd> --help`; full reference: `docs/CLI.md` in the pinax repo. ID = exact key or SHA-256 prefix (≥6 chars); prefer the full `sha256`.

## Which command

| Task | Command |
|---|---|
| Set up / import a bucket | Recipe below |
| Find assets | `ls` (filters below) |
| One asset, live usage | `show ID --format json` |
| Links | `url ID...` · `--format markdown\|html` · `--template '![{name}]({url})'` |
| Upload | `upload FILE...` (below) |
| Download originals | `get ID... -o DIR` |
| Where used / unused | `used-in ID` · `orphans --project P [--min-scans 2]` |
| Totals | `stats` |
| Tags · labels · favorites | `tag add\|rm ID TAG`, `tag ls`, `tag rename OLD NEW [--merge]`, `tag delete TAG` · `label add\|rm COLOR ID...`, `label ls` · `favorite add\|rm ID...` |
| Note | `note set ID TEXT` · `note show ID` · `note clear ID` |
| Archive | `archive ID...` · `unarchive ID...` (catalog only; object stays) |
| Projects | `project add\|ls\|show\|set\|rm\|link\|unlink\|move` · `project source ls\|add\|set\|rm` |
| Scans | `usage scan\|sync\|report --project P` · `externals list\|import\|migrate` |
| Backends · domains | `backend add\|ls\|show\|set\|rm\|check` · `backend set-prefix SLUG URL` · `backend old-domain ls\|add\|rm B [PREFIX]` · `backend migrate-domain` |
| Rewrite links in sources | `rewrite --project P` · `rewrite-map --backend B` |
| Run history | `runs ls` · `runs show ID --format table\|json\|jsonl` |
| Raw object | `object head --backend B KEY` · `object get --backend B KEY -o FILE` |
| PicGo | `backend import-picgo` · `import picgo-gallery --backend B --dry-run` |
| Optimize JPEGs and PNGs | `optimize --backend B --dry-run` · `--apply --from-run ID --originals-dir DIR` (preview, 77) → add `--confirm` |
| Compress local files | `compress [files] PATH...` · `compress restore\|redo RUN` · `compress history ls\|show\|rm\|prune` (below) |
| Bucket vs catalog | `import bucket --backend B --dry-run` (objects not in the catalog) · `missing [--backend B]` (records whose object is gone; `--apply` removes the unused ones) |
| Maintenance | `doctor` · `backup [-o FILE] [--no-compress-history]` · `restore FILE` (empty catalog only) · `migrate` · `reindex --backend B` |
| Delete for good | `delete` (below) |

Colors: `red orange yellow green blue purple gray`.

App names: Unused Images = `orphans`; Bucket › Not in Library = `import bucket`; Bucket › Missing Objects = `missing`; Reports › Optimize = `optimize`.

## Recipe: empty library → imported, measured bucket

1. Test library: `export PINAX_DB=/tmp/x/catalog.sqlite`, then `pinax init`. Or pass `--library PATH` (a folder or a `.sqlite` file) to every command; it wins over `PINAX_DB`. Without either, a command uses the user's default library, whichever one the app has open. Only `init` and `restore` create one. `init` asks questions only on a TTY: always pass `--no-input` (or run without a TTY) so it never waits, then use the commands below; 66 "no Pinax catalog" means a wrong `--library` or `PINAX_DB`, or no `init` yet; keep the same `--library` when following a hint such as "Run: pinax init".
2. `pinax backend add --slug NEW --endpoint URL --bucket NAME --url-prefix URL [--region auto]`. Slug must be unused in this library. Secrets: the user runs it in their own terminal (prompts), or exports both `PINAX_ACCESS_KEY_ID` and `PINAX_SECRET_ACCESS_KEY` first; else exit 78. Read-only: `--no-credentials`, later `[PINAX_DB=...] pinax backend set-credentials --slug NEW` (test libraries must also pass `PINAX_DB=...`, or another terminal targets the real library's DB). Then `backend check --slug NEW --format json` (only reads; 69 = a check failed, read `checks[].fix`).
3. If sites use the bucket, for each: `project add --slug P --name N --key-prefix K --backend NEW` (`--backend` optional with only one) → `project source add P /abs/folder` → `usage scan --project P --dry-run` → `usage scan --project P`.
4. `externals import --all --dry-run --format json` → show user → `externals import --all` (attaches assets to projects).
5. If Pinax uploaded these objects before: `reindex --backend NEW --dry-run` → `reindex --backend NEW`.
6. `import bucket --backend NEW --dry-run --format json` → show `claimed_count`, `skipped_counts`, `referenced`, `cdn_check` → `import bucket --backend NEW --format json`.
7. `optimize --backend NEW --dry-run --format json [--only jpeg|png] [--prefix P] [--name N]... [--match GLOB]... [--asset N]... [--sample N|all] [--quality 40..100|high|medium|small] [--longest-edge PX|none] [--keep-metadata] [--seed N]`. Read `run_id`, `selection`, `sample.saved_ratio`, `estimate`, `by_name`, `formats.jpeg`/`formats.png`, `skipped.not_smaller`, `skipped.too_many_colors`, `hash_mismatch`, `read_failures`. `--asset` takes the numeric catalog ID (`asset.id` from `show ID --format json`), not a SHA-256 or key. Apply only after explicit user confirmation: `optimize --apply --from-run ID --originals-dir DIR [--limit N] --confirm`.
8. `doctor --format json` (also checks `cjpeg`/`oxipng`; missing tools warn and fall back to ImageIO); `backup -o FILE` (imported rows can't be rebuilt by `reindex`; includes local compress history records by default unless `--no-compress-history`, never image files; `restore` imports them without overwriting local runs).

## Rules

1. JSON: add `--format json`, except `reindex`, `backup`, `export`, `rewrite-map`, `usage scan --dry-run`: these print JSON with no flag, and `--format` exits 64. stdout = the document; progress, `WARN` and errors go to stderr.
2. Preview with `--dry-run` (or the preview run) and show the user before any write. Preview→apply commands: `rewrite`, `backend migrate-domain`, `externals migrate`, `optimize` (apply also needs `--originals-dir DIR` and `--confirm`) print a run ID; apply with `--apply --from-run ID`.
3. Never pass secrets as arguments. Credentials come from Keychain (`backend.<slug>.<random>`; older backends `backend.<slug>`), or from `~/Library/Application Support/tech.gitkeniwo.pinax/credentials.json` when the user switched to it in the app; never read or edit that file. `import bucket`, `optimize`, `reindex`, `missing`, `object`, `backend check` fall back to the two env vars; `upload`, `delete --confirm|--resume`, `externals migrate --apply`, `import picgo-gallery --backfill-object-metadata` need Keychain.
4. Ask before `--run-commands` (command sources run shell, with `PINAX_DB` set to the open library). Without it, a scan with command sources exits 77.
5. Never `delete --confirm` unless the user named those assets and said to delete them for good, in this conversation. Never `optimize --apply --confirm` without previewing `--dry-run` and getting explicit user confirmation in this conversation (it overwrites remote bucket objects in place). `missing --apply` has no `--confirm`: run `missing` first, show the records, and add `--apply` only after the user says yes.
6. Decide on exit code, not message text.

## Safety

- Keychain is shared by all libraries, but a new backend gets its own item, so the same slug in another library is safe. Old-format items (`backend.<slug>`) may be shared: `set-credentials` writes a new item and keeps the old one, `backend rm --confirm` keeps it; both say so on stderr. A copied or restored library shares new-format items with the original: there, always pass `--keep-credentials` to `backend rm --confirm`, and don't run `set-credentials` unless the user wants both changed. `--replace-credentials` does nothing now.
- `project rm`, `backend rm`, and `tag delete` refuse (77) unless `--confirm` is passed (`--dry-run` previews with exit 0). `backend set` with `--bucket` on a non-empty backend also requires `--confirm` (77).
- `import bucket` joins no project, so right after it everything is an orphan. Orphan ≠ unused until every site is a project with ≥2 scans. Never archive or delete on that basis.
- `import bucket --dry-run` still GETs every candidate, so running `--dry-run` followed by `import bucket` GETs every object twice (bandwidth, time). It claims non-images too. No prefix or limit flag.
- `optimize` reads active JPEGs and PNGs already in the catalog (a PNG stays a PNG at the same key) (import first, else 66); defaults (`--longest-edge 2048 --quality 85`, strips metadata) ignore project settings. `--dry-run` only measures. `--apply --from-run ID --originals-dir DIR [--limit 1..100]` previews the batch and exits 77; adding `--confirm` overwrites remote bucket objects in place (saves originals to `--originals-dir` first, conditional `If-Match`, ≤100 per call, largest first; CDN/Cloudflare cache still needs purging). Never pass `--confirm` without explicit user approval.

## `ls`

Filters: `--project P` (members + latest-scan refs; `--members-only` for members) `--tag` `--backend` `--state active|archived|all` `--since`/`--until` (`YYYY-MM`, `YYYY-MM-DD`, ISO-8601) `--search TEXT` `--search-field any|filename|key|note` `--match contains|begins|ends|matches` `--case-sensitive` `--key-prefix` `--favorites` `--label COLOR` `--source pinax|picgo|bucket|other-import|migrated` (repeatable) `--sort uploaded|name|size|kind` `--asc|--desc` `--limit` (50). Output: `--format table|json|url` or `--template` (verbatim substitution, no escaping).

Paging: JSON `{"schema":1,"assets":[...],"next":CURSOR|null}`. Rerun with `--after CURSOR`, same sort, until `next` is null (other sort → 64).

Asset keys: `sha256 key url width height bytes mime filename uploaded_at`; `ls` adds `backend state favorite labels tags source note`.

## `upload`

`upload FILE... [--project P] [--backend B] [--dry-run] [--format url|markdown|html|json | --template T] [--copy] [--clipboard] [--force] [--compress|--no-compress]`. Dedupes by content unless `--force`; JSON adds `deduplicated dry_run`. `--clipboard` reads the pasteboard; `--copy` writes the output to it.

## Local compression (`compress`)

Do not confuse the three compression features:
1. **Local compression (`pinax compress`)**: compresses local image files/folders on disk (no catalog required; backs up overwritten/removed originals to `Originals/` or `PINAX_ORIGINALS_DIR`).
2. **Upload compression (`pinax upload --compress|--no-compress`, configured via `pinax project set`)**: compresses only the uploaded copy; local files on disk are never modified.
3. **Remote recompression (`pinax optimize`)**: recompresses JPEGs/PNGs already in the S3 bucket in place (`--dry-run`, then `--apply --from-run ID --originals-dir DIR --confirm`).

- `compress [files] PATH...`: defaults follow Settings ▸ Compress. Pass `--builtin-defaults` for reproducible scripts (requires an explicit placement flag unless `--dry-run`; an unspecified side of `--same-format`/`--new-format` defaults to `beside`).
- Placement: `--in-place` (`--replace-converted` also removes converted originals), `--beside`, `--out DIR`, or `--same-format` / `--new-format` (`replace|beside|DIR`).
- Settings: `--quality 40..100|high|medium|small`, `--convert keep|jpeg|png|auto`, `--adaptive/--no-adaptive`, `--scale 75%|0.75|none`, `--longest-edge PX|none`, `--strip-metadata/--keep-metadata`, `--keep-larger/--no-keep-larger`, `--dry-run`, `--format table|json|jsonl` (exit 1 if any file failed).
- `compress restore RUN [--index N...] [--format table|json]`: puts originals back (copies beside/converted go to Trash; refuses 77 if changed/missing or run was imported from another Mac).
- `compress redo RUN [--index N...]`: restores and recompresses with placement/settings flags.
- `compress history ls|show|rm|prune` (`backups` aliases `history ls|rm`):
  - `ls` · `show RUN`: inspect runs (`--format table|json`).
  - `rm (RUN... | --all | --older-than 7d|12h|30m) [--index N...] [--record-only|--trash|--keep-record] [--dry-run] [--confirm]`: prints plan and exits 77 without `--confirm` (`--dry-run` exits 0).
  - `prune [--older-than AGE] [--keep-history with-originals|7d|90d|365d|forever] [--dry-run] [--format table|json]`.

## Delete

Removes catalog row and object. Every asset must be archived, ≤100 per call, unreferenced (else `--include-used`, after asking); otherwise 77 for the whole batch.

| Form | Effect | Exit |
|---|---|---|
| `delete ID...` / `--dry-run` | Plan only | 77 / 0 |
| `delete ID... --confirm` | Deletes; `plan` + `results` | 0 or failure |
| `delete --pending` · `delete --resume [--backend B]` | List / retry unfinished | 0 or failure |

Object deleted only if `x-amz-meta-sha256` matches (`refused_mismatch`). Imported assets (`deletes_remote: false`) lose only the row. `outcome`: `deleted already_gone superseded refused_mismatch failed removed_from_catalog`. `project unlink|move` refuse (77) still-referenced assets unless `--confirm`.

## JSON schemas

Named `pinax.<name>.v1` (e.g. `asset`, `curation`, `delete`, `optimize`, `doctor`, `compress`, `compress.file`, `compress.summary`, `compress.restore`, `compress.history`, `compress.history-show`, `compress.history-rm`, `compress.history-prune`); `ls`, `upload`, `usage report`, `usage scan --dry-run`, `export`, `backup`, `rewrite-map`, `reindex`, `import bucket`, `import picgo-gallery`, `externals import` use `"schema": 1`. `project source ls` is a bare array. Keys snake_case; absent = null.

## Exit codes

| Code | Meaning | Do |
|---|---|---|
| 1 | Other failure; also `import bucket` with any failed GET or CDN-altered bytes (JSON still printed) | Read stderr / JSON |
| 64 | Bad argument, ambiguous or malformed ID | Fix command; use full `sha256` |
| 66 | Not found (catalog, asset, backend, project, source, file, run); any bad ID in a batch; `optimize` with no JPEGs or PNGs | Check names; import first |
| 69 | Store or public URL failed; `import bucket` list 401/403 = no list permission | Check endpoint/permissions, then retry |
| 77 | Safeguard refused | Read stderr; ask user before overriding |
| 78 | Credentials missing | User runs `[PINAX_DB=...] pinax backend set-credentials --slug B` in their terminal |

## Examples

```sh
pinax ls --tag hero --since 2026-11 --template '![{name}]({url})'
pinax upload shot.png --project blog --format json | jq -r '.assets[0].url'
pinax delete SHA1 SHA2 --dry-run --format json   # show plan; --confirm only after the user's yes
```
