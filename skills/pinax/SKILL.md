---
name: pinax
description: Drive the `pinax` CLI to manage an S3-compatible image catalog (macOS) and compress local image files. Use to set up or restore a library, import/reindex a bucket, compress/shrink/resize local images, measure or apply JPEG/PNG bucket recompression (`optimize`), upload files or get URLs/Markdown links, list/search/tag/archive images, track usage or orphans, migrate domains, rewrite Markdown links, or clean up unused objects.
---

# pinax

Manages a local SQLite catalog of objects in the user's S3-compatible bucket **and** compresses local image files on disk (which needs no catalog). Flags: `pinax <cmd> --help`; full reference: `docs/CLI.md` in the pinax repo. ID = exact key or SHA-256 prefix (≥6 chars; prefer full `sha256`; batch commands exit 66 if any ID fails).

## Which command

| Task | Command |
|---|---|
| Set up / import a bucket | Recipe below |
| Find assets | `ls` (below) |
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
| Export manifest | `export --project P [-o FILE]` |
| Scans | `usage scan\|sync\|report --project P` · `externals list\|import\|migrate` |
| Backends · domains | `backend add\|ls\|show\|set\|rm\|check` · `backend set-prefix SLUG URL` · `backend old-domain ls\|add\|rm B [PREFIX]` · `backend migrate-domain` |
| Rewrite links in sources | `rewrite --project P` · `rewrite-map --backend B` |
| Run history | `runs ls` · `runs show ID --format table\|json\|jsonl` |
| Raw object | `object head --backend B KEY` · `object get --backend B KEY -o FILE` |
| PicGo | `backend import-picgo` · `import picgo-gallery --backend B --dry-run` |
| Optimize bucket JPEGs/PNGs | `optimize` (below) |
| Compress local files | `compress` (below) |
| Bucket vs catalog | `import bucket --backend B [--dry-run]` · `missing [--backend B] [--apply]` |
| Maintenance | `doctor` · `backup [-o FILE] [--no-compress-history]` · `restore FILE` (empty catalog only) · `migrate` · `reindex --backend B` |
| Delete for good | `delete` (below) |

Colors: `red orange yellow green blue purple gray`.
App names: `Unused Images` = `orphans`; `Bucket › Not in Library` = `import bucket`; `Bucket › Missing Objects` = `missing`; `Reports › Optimize` = `optimize`; `Compress Images` / `Compress Zone` = `compress`; `Compress History` = `compress history` (`Settings › Compress` sets `compress` defaults).

## Library & Credentials

- **Library**: `--library PATH` (folder or `.sqlite`; wins over `PINAX_DB`), else `PINAX_DB`, else `~/Library/Application Support/tech.gitkeniwo.pinax/catalog.sqlite` (**does not follow whichever library the app currently has open**). Only `init` and `restore` create one; pass `init --no-input` so it never waits on a TTY. Other commands exit 66 when missing/empty (`doctor` exits 1).
- **Credentials**: never pass secrets as arguments. Stored in Keychain (`backend.<slug>.<random>`, or legacy shared `backend.<slug>`) or `~/Library/Application Support/tech.gitkeniwo.pinax/credentials.json` when switched in the app (never read or edit it).
- `import bucket`, `optimize`, `reindex`, `missing`, `object`, and `backend check` fall back to `PINAX_ACCESS_KEY_ID` + `PINAX_SECRET_ACCESS_KEY`; `upload`, `delete --confirm|--resume`, `externals migrate --apply`, and `import picgo-gallery --backfill-object-metadata` require Keychain. `backend add` / `set-credentials` store env vars or prompt on a TTY (else exit 78).
- Copied/restored libraries share Keychain items with the original: pass `--keep-credentials` to `backend rm --confirm`, and only run `set-credentials` if you want both changed (`--replace-credentials` is a no-op).

## Rules & Safeguards

1. **JSON / stderr**: add `--format json` where supported (see JSON schemas for exceptions). `stdout` = data; progress, `WARN`, and errors go to `stderr`.
2. **Preview before write**: run `--dry-run` (or preview run) and show the user first. Preview→apply commands (`rewrite`, `backend migrate-domain`, `externals migrate`, `optimize`) print a run ID; apply with `--apply --from-run ID`.
3. **Command sources**: ask before `--run-commands` (runs shell with `PINAX_DB` set to the open library; omitted → exit 77).
4. **Decide on exit code**, not message text.

| Command | Preview | Confirm / Override | Risk / Notes |
|---|---|---|---|
| `delete ID...` | `delete ID... --dry-run` | `--confirm` (`--include-used` if used) | Irreversible; archived only, ≤100, user must name assets |
| `optimize --apply` | `optimize --backend B --dry-run` | `--apply --from-run ID --originals-dir DIR --confirm` | Overwrites remote objects in place (≤100); purge CDN cache |
| `compress history rm` | `... --dry-run` | `--confirm` | Irreversible, especially deleting originals or `--all` |
| `missing --apply` | `missing [--backend B]` | `--apply` (no `--confirm`) | Removes confirmed-missing unused catalog rows |
| `project rm` / `backend rm` / `tag delete` | `... --dry-run` | `--confirm` | Refuses 77 without `--confirm` |
| `project unlink` / `project move` | `... --dry-run` | `--confirm` | Refuses 77 if assets are still referenced |
| `backend set --bucket` | `... --dry-run` | `--confirm` | Refuses 77 if assets or pending deletions exist |

## `ls`

Filters: `--project P` (members + latest-scan refs; `--members-only`) `--tag` `--backend` `--state active|archived|all` `--since`/`--until` (`YYYY-MM`, `YYYY-MM-DD`, ISO-8601) `--search TEXT` `--search-field any|filename|key|note` `--match contains|begins|ends|matches` `--case-sensitive` `--key-prefix` `--favorites` `--label COLOR` `--source pinax|picgo|bucket|other-import|migrated` (repeatable) `--sort uploaded|name|size|kind` `--asc|--desc` `--limit` (50). Output: `--format table|json|url` or `--template` (verbatim, no escaping).
Paging: JSON `{"schema":1,"assets":[...],"next":CURSOR|null}`. Rerun with `--after CURSOR`, same sort, until `next` is null (other sort → 64). Keys: `sha256 key url width height bytes mime filename uploaded_at`; `ls` adds `backend state favorite labels tags source note`.

## `upload`

`upload FILE... [--project P] [--backend B] [--dry-run] [--format url|markdown|html|json | --template T] [--copy] [--clipboard] [--force] [--compress|--no-compress] [--compression 5..100|normal|aggressive] [--output-format automatic|webp]`. Dedupes by content unless `--force`; JSON adds `deduplicated dry_run`. `--clipboard` reads pasteboard; `--copy` writes output to it; local files are never modified.
Project upload compression: `project set --slug P --compress/--no-compress --compression 5..100|normal|aggressive --output-format automatic|webp --longest-edge PX|none --convert-to-jpeg FORMATS|none|default --remove-metadata/--keep-metadata` (legacy `--quality 40..100|high|medium|small` still accepted).

## `optimize`

Recompresses active catalog JPEGs/PNGs already in the bucket in place (PNG stays PNG at same key; import first, else 66). Defaults (`--longest-edge 2048 --compression 30`, strips metadata) ignore project settings.
`optimize --backend B --dry-run --format json [--only jpeg|png] [--prefix P] [--name N]... [--match GLOB]... [--asset N]... [--sample N|all] [--compression 5..100|normal|aggressive] [--longest-edge PX|none] [--keep-metadata] [--seed N]` (`--asset` = numeric `asset.id` from `show`, not SHA-256/key). Apply saves originals to `--originals-dir` first, uses conditional `If-Match`, largest first (≤100/call).

## Local compression (`compress`)

Compresses local image files/folders on disk (needs no catalog; backs up overwritten/removed originals to `Originals/` or `PINAX_ORIGINALS_DIR`).
- `compress [files] PATH...`: follows Settings ▸ Compress; pass `--builtin-defaults` for reproducible scripts (requires placement flag unless `--dry-run`; unspecified `--same-format`/`--new-format` side defaults to `beside`).
- Placement: `--in-place` (`--replace-converted` removes converted originals), `--beside`, `--out DIR`, or `--same-format`/`--new-format replace|beside|DIR`. Collision-safe: `--beside`/`--out` append `" 2"`, `" 3"` instead of overwriting.
- Settings & output: `--compression 5..100|normal|aggressive` (default `30`; legacy `--quality` still accepted), `--convert`/`--output keep|jpeg|png|webp|auto`, `--adaptive/--no-adaptive`, `--scale 75%|0.75|none`, `--longest-edge PX|none`, `--strip-metadata/--keep-metadata` (strips EXIF by default, keeping ICC/orientation), `--keep-larger/--no-keep-larger`, `--dry-run`, `--format table|json|jsonl` (exit 1 if any file failed). `--format json` = single `pinax.compress.v1` doc; `--format jsonl` = streaming `pinax.compress.file.v1` lines + `pinax.compress.summary.v1`.
- Idempotency & history: files already compressed by Pinax are skipped automatically; use `compress redo RUN [--index N...]` to recompress with new settings. `compress restore RUN [--index N...]` puts originals back (copies go to Trash; refuses 77 if modified or imported). `compress history ls|show RUN|rm (RUN...|--all|--older-than 7d|12h|30m) [--index N...] [--record-only|--trash|--keep-record]` · `compress history prune [--older-than AGE] [--keep-history with-originals|7d|90d|365d|forever]` (`backups` aliases `history ls|rm`).

## `delete`

Removes catalog row and remote object (archived only, ≤100/call, unreferenced unless `--include-used`, else 77). Object deleted only if `x-amz-meta-sha256` matches (`refused_mismatch`); imported assets (`deletes_remote: false`) lose only the row. `outcome`: `deleted already_gone superseded refused_mismatch failed removed_from_catalog`.
Forms: `delete ID...` (plan only, exit 77) · `delete ID... --dry-run` (plan, exit 0) · `delete ID... --confirm` (`plan` + `results`) · `delete --pending` / `delete --resume [--backend B]`.

## Recipe: empty library → imported bucket

1. `pinax init --no-input` (pass `--library` or `PINAX_DB` on every command if not using the default library).
2. `pinax backend add --slug NEW --endpoint URL --bucket NAME --url-prefix URL [--region auto]` (or `--no-credentials`, then `backend set-credentials --slug NEW`) → `backend check --slug NEW --format json` (69 = check failed; read `checks[].fix`).
3. For each site: `project add --slug P --name N --key-prefix K --backend NEW` → `project source add P /abs/folder` → `usage scan --project P --dry-run` → `usage scan --project P`.
4. `externals import --all --dry-run --format json` → show user → `externals import --all`.
5. If Pinax uploaded objects before: `reindex --backend NEW --dry-run` → `reindex --backend NEW`.
6. `import bucket --backend NEW --format json` (claims non-images too; joins no project so never archive/delete orphans until all sites have ≥2 scans; `--dry-run` also GETs every object).
7. `optimize --backend NEW --dry-run --format json` → show `run_id`, `estimate`, `skipped`, `hash_mismatch`, `read_failures` → apply only after explicit user confirmation.
8. `doctor --format json` (checks `cjpeg`/`oxipng`; falls back to ImageIO if missing); `backup -o FILE` (imported rows can't be rebuilt by `reindex`; includes compress history unless `--no-compress-history`).

## JSON schemas

- **No `--format` flag** (always print JSON; passing `--format` exits 64): `reindex`, `backup`, `export`, `rewrite-map`, `usage scan --dry-run` (`--format table` exits 64).
- **Integer `"schema": 1`**: `ls`, `upload`, `usage report`, `usage scan --dry-run`, `export`, `backup`, `rewrite-map`, `reindex`, `import bucket`, `import picgo-gallery`, `externals import`.
- **Bare array** (no `schema`): `project source ls`. Everything else uses `pinax.<name>.v1`. Keys are `snake_case`; absent keys = `null`.

## Exit codes

| Code | Meaning | Do |
|---|---|---|
| 1 | Other failure; `import bucket` with failed GET or CDN-altered bytes (JSON still printed); `compress` with any failed file; `doctor` without catalog | Read stderr / JSON |
| 64 | Bad argument, ambiguous/malformed ID, wrong `--format`, or cursor/sort mismatch | Fix command; use full `sha256` |
| 66 | Not found (catalog, asset, backend, project, source, file, run); any bad ID in batch; `optimize` with no JPEGs/PNGs | Check names; `init` or import first |
| 69 | Store or public URL failed; `import bucket` list 401/403 = no list permission | Check endpoint/permissions, retry |
| 77 | Safeguard refused | Read stderr; ask user before overriding |
| 78 | Credentials missing | User runs `[PINAX_DB=...] pinax backend set-credentials --slug B` in terminal |

## Examples

```sh
pinax ls --tag hero --since 2026-11 --template '![{name}]({url})'
pinax upload shot.png --project blog --format json | jq -r '.assets[0].url'
pinax compress photos/ --builtin-defaults --beside --dry-run --format json
pinax delete SHA1 SHA2 --dry-run --format json   # show plan; --confirm only after the user's yes
```
