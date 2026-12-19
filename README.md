<p align="center">
  <img src="Design/AppIcon/pinax.svg" width="256" alt="Pinax app icon">
</p>

# Pinax

Pinax is a native macOS app and CLI for managing a local-first image catalog. It organizes assets, tags, and live project references while uploading directly to your own S3-compatible object storage.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://github.com/user-attachments/assets/2bcc9d9f-274c-46dc-b514-b8e1d5cfae3c">
  <source media="(prefers-color-scheme: light)" srcset="https://github.com/user-attachments/assets/34b7ced4-8bb1-48d5-8d63-76553265e476">
  <img alt="Pinax macOS app screenshot" src="https://github.com/user-attachments/assets/34b7ced4-8bb1-48d5-8d63-76553265e476" />
</picture>

## Features

- **Upload and link.** Drop images on the app or run `pinax upload`, then copy a URL, Markdown, HTML or your own template.
- **Organize.** Projects, tags, color labels, favorites, notes and archive, kept in a local SQLite catalog.
- **See where images are used.** Point a project at your site's folder, and Pinax scans it for image links: each image shows where it is used, and Unused Images lists the ones nothing links to (favorites excluded; trust it once every site is a project with two or more scans).
- **Compare bucket and catalog.** The Bucket section lists objects not in the library yet and catalog records whose object is gone; you choose what to import or remove.
- **Compress images locally and on upload.** Shrink JPEGs, PNGs and WebP on disk (with verified backups and one-click restore) or on upload, convert to JPEG, PNG or WebP, and use Optimize to shrink bucket JPEGs and PNGs in place after saving originals.
- **Move domains.** Change a bucket's public URL and rewrite the links in your sources.
- **Script it.** The `pinax` CLI works on the same catalog, with JSON output and an [agent skill](skills/pinax/SKILL.md).

## Install

```sh
brew install --cask gitkeniwo/pinax/pinax   # the app
brew install gitkeniwo/pinax/pinax          # the command-line tool
```

Pinax requires macOS 14 or later.

Pinax is not notarized, because it has no Apple Developer ID. macOS blocks the first open of every new version:

1. Open Pinax once and dismiss the warning.
2. Open System Settings › Privacy & Security.
3. Click "Open Anyway" next to the Pinax message, then confirm.

Releases and nightly builds are signed with the same self-signed certificate, so after you click "Always Allow" once when Pinax first reads a backend credential, Keychain keeps that answer across updates.

If macOS still asks for your keychain password after each update, turn on Settings › Backends › All Backends › Keep all keys in a file. The keys of all backends move to `~/Library/Application Support/tech.gitkeniwo.pinax/credentials.json`, which only your account can read, but so can any app running as you. The `pinax` CLI uses the file whenever it is there. Turning the switch off moves the keys back to Keychain.

Once a day, the latest commit on `main` that passed CI becomes the [`nightly` prerelease](https://github.com/gitkeniwo/pinax/releases/tag/nightly); nightly builds are not tested beyond CI. To build from source, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Get started

**In the app**, click Connect a Bucket… in the empty main window, or + in Settings › Backends. Pinax checks the connection before saving and keeps the keys in Keychain (or in the credentials file, if you switched to it).

**From the command line**, run:

```sh
pinax init
```

On a terminal, `init` creates the catalog and then offers to connect your bucket: it asks for the endpoint, bucket, public URL and keys, checks the connection (it only reads), and saves the backend only after you agree. It can also create a first project. Press Enter to skip any step. Then upload your first image:

```sh
pinax upload shot.png --project blog
```

<details>
<summary>Set up without prompts (scripts and agents)</summary>

```sh
pinax init --no-input

export PINAX_ACCESS_KEY_ID='...'
export PINAX_SECRET_ACCESS_KEY='...'
pinax backend add --slug r2 \
  --endpoint https://ACCOUNT.r2.cloudflarestorage.com \
  --bucket images \
  --url-prefix https://img.example.com \
  --region auto

pinax project add --slug blog --name Blog --key-prefix blog --backend r2
pinax project source add blog ~/sites/blog
pinax usage scan --project blog
```

Without the environment variables, `backend add` prompts for both keys without echo. Pinax never accepts credentials as command arguments. `pinax backend import-picgo` imports the storage settings from PicGo.

</details>

## Command line

```sh
pinax upload shot.png --project blog --format markdown --copy
pinax ls --tag hero --since 2026-11 --template '![{name}]({url})'
pinax orphans --project blog            # Unused Images
pinax delete 431ced --dry-run           # print the plan; then --confirm
```

| Task | Commands |
|---|---|
| Set up | `init`, `backend`, `project`, `project source` |
| Upload and link | `upload`, `url`, `get`, `export` |
| Find | `ls`, `show`, `used-in`, `stats` |
| Curate | `tag`, `label`, `favorite`, `note`, `archive`, `unarchive`, `project link\|unlink\|move` |
| Track usage | `usage scan`, `usage sync`, `usage report`, `orphans`, `externals` |
| Bucket | `import bucket`, `missing`, `object`, `optimize` |
| Compress locally | `compress`, `compress restore`, `compress redo`, `compress history` |
| Move domains | `backend set-prefix`, `backend migrate-domain`, `rewrite`, `rewrite-map` |
| Maintain | `runs`, `doctor`, `backup`, `restore`, `reindex`, `migrate`, `import picgo-gallery` |
| Delete | `delete` (archived assets only; plan first, then `--confirm`) |

Most commands take `--format json` and exit with a fixed status code. Every command and flag: [docs/CLI.md](docs/CLI.md).

## Your bucket is safe

- Pinax deletes an object only after you confirm those named, archived assets, one object at a time, and only if its stored SHA-256 still matches. It never uses bulk-delete requests, prefixes or lifecycle rules, and never deletes on a timer.
- Optimize overwrites an object only in a run you confirmed, after saving the original to a folder you chose, and only if the object has not changed since it was read.
- Missing Objects (`missing --apply`) removes only local records; `import bucket` and `reindex` only read the bucket.
- Keys live in Keychain, or in a file only you can read if you switch to it; never in the database, a backup or a command argument.
- Pinax will not create a catalog on iCloud Drive, Dropbox or a network drive.

Backups, `reindex` and recovering a lost database: [docs/RECOVERY.md](docs/RECOVERY.md).

## License

Pinax is released under the [GLWT (Good Luck With That) Public License](LICENSE).
