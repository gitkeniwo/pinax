# Back up and recover a catalog

## Check the catalog

```sh
pinax doctor
```

Doctor runs SQLite `integrity_check`, reports the WAL mode, and lists unscanned projects and missing Keychain items. Doctor refuses to run on a database in a synced folder (iCloud Drive, Dropbox) or on a network filesystem. Other commands will not create a catalog there, and open an existing one only with a warning.

## Back up

Export every database table as schema-versioned JSON:

```sh
pinax backup -o dump.json
```

Without `-o`, the JSON goes to stdout.

The backup is a complete database snapshot, so it contains database IDs and Keychain references. It never contains access keys or secret keys. `pinax restore dump.json` loads it into an empty catalog, for example on another Mac.

## Rebuild from the bucket

When there is no backup, rebuild asset rows from `ListObjectsV2` and each object's `HEAD` metadata:

```sh
pinax reindex --backend r2 --dry-run
pinax reindex --backend r2
```

Reindex never downloads object bodies. It reports objects that lack Pinax's `sha256`, `orig-filename`, `width` or `height` metadata.

Reindex restores image asset rows only. It cannot restore projects, tags, project membership or usage history; only `pinax backup` keeps those. Doctor warns when the database has assets but no projects.

## Lost database file

The credentials stay in Keychain (or the credentials file) when the SQLite file is lost. To get the backend back, either add it again, or set `PINAX_S3_ENDPOINT`, `PINAX_S3_BUCKET` and `PINAX_S3_URL_PREFIX` (`PINAX_S3_REGION` is optional) and run:

```sh
pinax init --no-input && pinax reindex --backend r2
```

Pinax recreates the backend and every recoverable asset row. `PINAX_ACCESS_KEY_ID` and `PINAX_SECRET_ACCESS_KEY` can supply credentials for this run; Pinax never writes them to the database. Without them, reindex can read the Keychain item an older version made (`backend.r2`). The recreated backend has no credentials of its own, so store them afterwards:

```sh
pinax backend set-credentials --slug r2
```

## Change a backend's domain

```sh
pinax backend set-prefix r2 https://new-images.example.com
pinax rewrite-map --backend r2
```

`set-prefix` keeps the previous prefix, and usage scans match both the current and every retired prefix. `rewrite-map` prints versioned JSON for tools that replace stale URLs; `pinax rewrite --project P` previews and applies the replacement in a project's own sources.
