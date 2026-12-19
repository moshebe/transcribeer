# Contributing to Transcribeer

Thanks for your interest! Here's how to get set up and contribute.

## Requirements

- macOS 15 or later, Apple Silicon
- Xcode 26 or later (Swift 6.2)
- [Homebrew](https://brew.sh), for `swiftlint`
- Optional: [uv](https://github.com/astral-sh/uv), only to rebuild the e2e speech fixtures

## Dev Setup

```bash
git clone https://github.com/moshebe/transcribeer.git
cd transcribeer

cd gui && swift build && swift test    # the app and its tests
cd ../capture && swift test            # the capture library
```

## Running the App

```bash
make gui          # build the .app bundle and start it
make dev          # install it as a launch agent
```

Run `make help` for the other targets. Create the local signing certificate once
with `make setup-dev-cert`, so macOS keeps the permissions between builds.

## End-to-end checks

```bash
make e2e
```

`make e2e` needs no API key, no permission and no audio hardware. CI does not run
it by default; add the `run-e2e` label to a pull request to run it there. See
`tests/e2e/README.md`.

## Linting Swift

The macOS GUI is linted with [SwiftLint](https://github.com/realm/SwiftLint). Config lives in `.swiftlint.yml`.

```bash
brew install swiftlint   # one-time
make lint                # warn on violations, fail on errors
make lint-fix            # auto-fix correctable violations
make lint-strict         # treat warnings as errors (CI mode)
```

CI runs `swiftlint lint --strict` and the Swift tests on every PR (`.github/workflows/lint.yml`, `test.yml`).

## Pull Request Guidelines

- Use [conventional commits](https://www.conventionalcommits.org/): `feat:`, `fix:`, `docs:`, `chore:`
- One concern per PR — keep diffs focused
- Run `swift test` in `gui/` and in `capture/`, and `make lint-strict`, before opening a PR
- Run `make e2e` for a change to transcription, the pipeline or the session format

## Reporting Issues

Please include:
- macOS version (`sw_vers`)
- The app version (menu bar icon → About, or `Info.plist`)
- The command you ran and the full error output
