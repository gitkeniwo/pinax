# Releasing Pinax

Releases and nightly builds are built and published by GitHub Actions in this repository.

## Where things live

| What | Where |
|---|---|
| Source, CI, release assets | `gitkeniwo/pinax` |
| Cask and formulas | `Casks/pinax.rb`, `Formula/pinax.rb` and `Formula/pinax-sync.rb` in `gitkeniwo/homebrew-pinax` |
| Templates for the cask, formulas and tap README | `Packaging/homebrew-pinax/` |
| Workflows | `.github/workflows/ci.yml` (tests, lint, app build), `.github/workflows/nightly.yml` (daily), `.github/workflows/release.yml` (run by hand) |
| Build scripts | `Scripts/build-dist.sh`, `Scripts/build-helpers.sh` (the bundled encoders), `Scripts/ci-build-sync.sh` (`pinax-sync`), `Scripts/render-tap.sh`, `Scripts/check-release.sh`, `Scripts/release-notes.sh` |

Users install the app with `brew install --cask gitkeniwo/pinax/pinax` and the CLI with `brew install gitkeniwo/pinax/pinax`. The app downloads `pinax-sync` when asked to; `brew install gitkeniwo/pinax/pinax-sync` installs it without the app.

## Bundled encoders

The app (`Contents/Helpers/`) and the CLI zip (`libexec/pinax/`) carry `cjpeg` (mozjpeg), `jpegoptim` (linked with mozjpeg), `oxipng`, `pngquant`, and `cwebp` (libwebp), so users need no Homebrew packages. `Scripts/build-helpers.sh` builds all five as universal binaries from source archives pinned by version and SHA-256; change those lines to update. Building them needs cmake, nasm, cargo and rustup. Their licenses ship with them.

## pinax-sync

The sync tool is a release asset of its own, `pinax-sync-<version>.zip`, built for arm64 and x86_64. The release job fetches its sources with a deploy key and says only which step failed; build the same commit locally to see why. The build writes the tool's build number, download address, checksum, size and minimum macOS into the app's Info.plist (`PinaxSyncTool…`) before signing. `Scripts/check-release.sh` checks the finished files, and a release that fails it is not published. Nightly builds have no tool and say so in Settings › Devices.

## Workflows

- **CI** runs the source lint on Linux, and the core and CLI tests on macOS 26. Every push to `main` runs everything; a pull request skips the macOS jobs its changed files do not need (see the `changes` job). The UI tests run serially in a separate `ui-tests` job on macOS 15, because they assert layout as macOS 15 draws it; layout on macOS 26 is not covered. The app is also built unsigned for arm64, on every push to `main` and on pull requests that change the app project, the package manifest or lockfile, or the helper build. The FocusSerial tests need a focused window, so CI skips them and releases do not wait for them.
- **Nightly** runs once a day, or by hand. It takes the newest commit on `main` whose CI `test` and `lint` jobs passed and, unless the `nightly` tag is already there, builds the app and CLI, moves the `nightly` tag to that commit, and replaces the assets of the `nightly` prerelease (`Pinax-nightly.zip`, `pinax-cli-nightly.zip`, `SHA256SUMS`).
- **Release** is started by hand with a version. It checks the version and changelog, requires that CI's `test` and `lint` jobs succeeded on the same commit (waiting for them if they are still running); the `ui-tests` job does not block a release, and a result other than success shows only as a warning, builds and signs `pinax-sync`, the app and the CLI, checks the files, creates the GitHub release and its `vX.Y.Z` tag with the changelog section as notes, then pushes the rendered cask and formulas to the tap. `-f sync_ref=<ref>` builds another branch, tag or commit of `pinax-sync` than `main`. It runs no tests of its own, and nothing is tagged or published unless every step before succeeds.

All builds are universal (arm64 and x86_64) and use the dependency versions in `Package.resolved`.

## Secrets

Set in `gitkeniwo/pinax` › Settings › Secrets and variables › Actions:

| Secret | Used by | Contents |
|---|---|---|
| `SIGNING_CERT_P12` | nightly, release | base64 of the `.p12` made by `Scripts/make-signing-cert.sh` |
| `SIGNING_CERT_PASSWORD` | nightly, release | its password |
| `TAP_DEPLOY_KEY` | release | private half of an SSH deploy key with write access to `gitkeniwo/homebrew-pinax` |
| `PINAX_SYNC_REPO` | release | `owner/name` of the repository with the sources of `pinax-sync` |
| `PINAX_SYNC_DEPLOY_KEY` | release | private half of a read-only SSH deploy key for that repository |

A release needs all of them and fails at once without. A nightly without the signing secrets is ad-hoc signed. Every such build then has a new signature and Keychain asks again for backend credentials after each update. Keep a copy of the `.p12` and its password somewhere safe: a new certificate also makes Keychain ask again.

The release job runs in the `release` environment, so a required reviewer can be added there to approve each release.

## Procedure

All tests run in CI; nothing needs to be run locally.

1. **Bump the version** in one commit on `main`:
   - set `PinaxVersion.current` in `Sources/CatalogCore/CatalogCore.swift`, which is what `pinax --version` prints;
   - in `CHANGELOG.md`, turn the Unreleased entries into a `## <version> — <YYYY-MM-DD>` section (see "Changelog" below).
2. **Wait for CI to pass on that commit.** If it fails, fix the problem in a new commit and wait again; nothing needs undoing, since no tag exists yet. A failure that is not caused by the code (a runner outage, a timeout) can be re-run without a new commit:

   ```bash
   gh run rerun <run-id> --failed
   ```

3. **Start the release** from `main`:

   ```bash
   gh workflow run release.yml -f version=<version>
   ```

   If it fails, fix the cause and start it again. No tag, release or tap commit exists until the step that publishes them.
4. **Verify:** the release has the three zips and `SHA256SUMS`; the tap's `Casks/pinax.rb` names the new version; the app is signed by "Pinax Release Signing" (`codesign -dv Pinax.app`). On a real machine:

   ```bash
   brew upgrade --cask gitkeniwo/pinax/pinax && brew upgrade gitkeniwo/pinax/pinax
   ```

   The app is not notarized, so the first launch of each new version is blocked; open it with "Open Anyway" in System Settings › Privacy & Security. `pinax --version` prints the new version.

To ship a subset of `main`, create a `release/<version>` branch, cherry-pick onto it, bump there, and push it. CI does not run on that branch by itself, so start it, then start the release from the branch:

```bash
gh workflow run ci.yml --ref release/<version>
```
```bash
gh workflow run release.yml --ref release/<version> -f version=<version>
```

Afterwards bring the version bump and changelog section back to `main`.

### Prompt for an agent

```text
Release Pinax <version> following docs/RELEASING.md: bump the version and
CHANGELOG on main, push, and watch CI. Once the `test` and `lint` jobs are green, run the Release
workflow with version=<version> and watch it until the release and the
Homebrew tap are published. If CI fails, fix it and retry; a failure not
caused by the code may be re-run once.
```

## Local dry run

```bash
Scripts/release-notes.sh <version>
Scripts/build-dist.sh <version> <version> .build/dist
Scripts/render-tap.sh <version> .build/dist
```

For debugging the build or signing: this builds, ad-hoc signs, zips and renders the tap without publishing anything. It is not part of a release. Set `PINAX_SIGN_IDENTITY` to sign with a certificate from your keychain, and `PINAX_SYNC_TOOL` to a built `pinax-sync` to include it; `Scripts/check-release.sh --allow-adhoc <version> .build/dist` then checks the result.

## Changelog

`CHANGELOG.md` lists the changes users can notice, newest version first.

- **Format.** The top section is `## Unreleased`. Each release is a `## <version> — <YYYY-MM-DD>` section with `### Added`, `### Changed`, `### Fixed` and `### Removed` subsections, using only the ones that have entries.
- **Completeness.** Always review the full commit range since the previous release tag (`git log v<previous>..HEAD --oneline`) before finalizing a release section so every merged PR and user-visible change is included, not only the latest PR.
- **Content.** Entries describe what a user sees or does, in plain words, without commit hashes. Test-only, docs-only and refactor-only changes get no entry.
- **Upgrade notes.** A release that adds a catalog migration starts its section with an **Upgrade note** that names the migration, asks for a backup first, and says that older versions cannot restore backups made after the upgrade. Find the migrations with `git grep registerMigration`.

## Rules

- Never edit a committed migration, the bundle id, or signing settings as part of a release.
- The release never removes quarantine; the cask caveats explain how to open the app.
