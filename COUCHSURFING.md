# Couchsurfing fork of Shorebird

This fork exists to carry a small number of build-performance and workflow
changes ahead of upstream. It is deliberately kept thin so we can keep pulling
from `shorebirdtech/shorebird` and push individual changes back.

Upstream is MIT / Apache-2.0 dual licensed, so both directions are fine.

## Branch layout

| Branch | Purpose |
| --- | --- |
| `main` | Untouched mirror of upstream `main`. Never commit here. |
| `couchsurfing/v<version>` | Integration branch: upstream's release tag plus our commits. This is what CI installs. |

Each of our changes is a single self-contained commit so it can be cherry-picked
onto upstream `main` and opened as a PR without dragging the others along.

## Our changes

| Commit | Upstream issue | Summary |
| --- | --- | --- |
| `feat(patch): support --target-platform for Android patches` | — | `release` accepts `--target-platform`, `patch` did not, so patches always built every ABI. |
| `perf(patch): cache downloaded release artifacts between runs` | [#3874](https://github.com/shorebirdtech/shorebird/issues/3874) | Release artifacts are immutable and often >100MB but were re-downloaded on every patch. |
| `perf(build): stop deleting all of .dart_tool on Apple builds` | — | Every Apple release and patch deleted `.dart_tool` wholesale to guarantee a fresh `app.dill`. Deleting just the kernel achieves the same thing. |
| `feat(release): add --from-artifact to release a pre-built artifact` | [#2630](https://github.com/shorebirdtech/shorebird/issues/2630) | Lets a release be created from an already-built `.xcarchive` / `.aab` instead of rebuilding. |
| `perf(ci): skip bundled Flutter artifact download when Dart is on PATH` | — | Bootstrap no longer runs `flutter --version` (engine + Dart SDK) for the bundled/latest pin in CI. Builds that pass `--flutter-version` only download that pin. |

Local and non-CI behavior is unchanged: the bundled Flutter pin is still
downloaded on first run. In CI, artifacts for that pin are skipped when Dart
is already on PATH; `--flutter-version` still downloads the pin the build
uses. The `.dart_tool` change keeps the existing freshness guarantee by
narrower means.

## Syncing from upstream

```bash
git fetch upstream --tags

# Start an integration branch for the new version.
git checkout -b couchsurfing/v<new-version> v<new-version>

# Replay our commits onto it.
git cherry-pick <first>..<last>   # or: git rebase --onto v<new-version> v<old-version> couchsurfing/v<old-version>

cd packages/shorebird_cli && dart pub get && dart test
```

Then tag it and point CI at the new tag (see below). Keep the old integration
branch around until the new one has shipped.

## Contributing a change back

```bash
git checkout -b <topic> upstream/main
git cherry-pick <our-commit>
cd packages && very_good test -r
gh pr create --repo shorebirdtech/shorebird --base main
```

Upstream requires semantic commit format in PR titles, which our commit
subjects already follow. If a change lands upstream, drop it from the
integration branch on the next sync rather than carrying it twice.

## How CI installs this fork

`.github/actions/setup-shorebird` in the `cushions` repo installs upstream
Shorebird, then repoints the install directory at this fork and checks out the
pinned tag. The install directory is a plain git clone, so this works without
any changes to the upstream installer.

To ship a new build of the fork:

```bash
git tag v<version>-cs.<n>
git push origin couchsurfing/v<version> --tags
```

Then bump `shorebird-version` in `.github/actions/setup-shorebird/action.yml`.

## Running the tests

```bash
cd packages/shorebird_cli
dart pub get
dart test -r failures-only -j 8
```

Baseline at the time of forking was 2063 passing, 1 skipped; our changes add
19 tests.
