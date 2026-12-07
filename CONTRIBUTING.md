# Contributing to Pinax

## Build from source

Build the command-line tool:

```sh
swift build -c release --product pinax
cp .build/release/pinax /usr/local/bin/
```

Build the app with Xcode, or from the command line:

```sh
xcodebuild -project PinaxApp/PinaxApp.xcodeproj -scheme PinaxApp -configuration Release \
  -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build
codesign --force --deep --sign - .build/xcode/Build/Products/Release/PinaxApp.app
```

To build and run from Xcode with automatic signing, put your team in `PinaxApp/Local.xcconfig` (gitignored): `DEVELOPMENT_TEAM = <your team ID>`.

The package resolves its dependencies (GRDB and Swift Argument Parser) from `Package.resolved`.

## Tests

```sh
swift test --skip FocusSerial
```

The `FocusSerial` tests need a focused window. Run them on their own:

```sh
swift test --no-parallel --filter FocusSerial
```

### S3 integration test

The default suite uses local HTTP mocks. To also run the real-bucket test, set:

```sh
PINAX_INTEGRATION=1
PINAX_S3_ENDPOINT=https://ACCOUNT.r2.cloudflarestorage.com
PINAX_S3_BUCKET=images
PINAX_S3_URL_PREFIX=https://img.example.com
PINAX_S3_REGION=auto
PINAX_ACCESS_KEY_ID=...
PINAX_SECRET_ACCESS_KEY=...
```

Then run `swift test`. The live test uploads one permanent 1×1 PNG under `pinax-test/` and never deletes it.

## Releases

Releases are built and published by CI; see [docs/RELEASING.md](docs/RELEASING.md).

## Safety rules

Changes to Pinax must keep these rules:

1. Pinax deletes an object from the object store only in `CatalogDeletion`, and only when every one of these holds: the user confirmed this deletion of these named assets (the GUI dialog, or `pinax delete --confirm`); each asset is archived; the key is exactly one catalog row's key — never empty, a prefix, a pattern or a bucket — and no other backend names the same bucket and key; a HEAD just before shows `x-amz-meta-sha256` equal to the row's sha256. One object per request, at most 100 per confirmation. Never use DeleteObjects, DeleteBucket, list-driven deletion or lifecycle rules, and never delete on a timer or without a confirmed request.
2. Pinax overwrites an existing object only in `CatalogOptimize`, only for a confirmed run of named assets (the GUI sheet, or `pinax optimize --apply --confirm`), one object per request, at most 100 per confirmation, and only when all of these hold: the bytes were read with a signed GET and hash to the row's sha256; the re-encoded bytes are smaller by the threshold and keep the same format and Content-Type; no other asset on the backend has the new hash; the original was written to a folder the user chose and read back; the PUT carries `If-Match` with that GET's ETag, the same Content-Type and the object's existing Cache-Control. A 412 is skipped and reported. Never overwrite on a timer, from a listing alone, or without a confirmed run.
3. Never store thumbnails or image bytes in SQLite.
4. Never edit a committed migration; add a new migration instead.
5. Never place the database on iCloud Drive, Dropbox, or another network filesystem. `pinax doctor` must detect these locations and refuse to run.
6. `CatalogCore` must not import `ArgumentParser`.
7. Credentials are stored in Keychain, or, only after the user switches it on, in `credentials.json` (mode `0600`) in Pinax's Application Support folder. They must never be stored in the database or any other file.

## Commits

Commit messages and pull request titles follow [Conventional Commits](https://www.conventionalcommits.org/): `feat(scope): …`, `fix: …`, `docs: …`, `refactor: …`, `test: …`, `ci: …`, `chore: …`.
