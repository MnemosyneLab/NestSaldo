# Contributing to NestworthUI

Read the [architecture overview](docs/architecture.md) and [local development
guide](docs/development.md) before changing Swift, C or Go code. Use the issue
forms for reproducible bugs and feature requests. Follow the [security
policy](SECURITY.md) when reporting a suspected vulnerability.
The [documentation index](docs/README.md) also links installation, native QA
and release preparation.

## Changes

- Scope each change to one outcome and use Conventional Commits.
- Document changes to the C ABI, storage formats and other public contracts.
  Keep financial calculations in Go and preserve exact decimal values.
- Add coverage for changed behavior. Use synthetic ledgers and settings for
  local development, tests and screenshots.
- Use the pull request template. Include the environment and checks for the
  submitted commit, and report native macOS checks separately from backend tests.
- Record user-visible changes under Unreleased in [CHANGELOG.md](CHANGELOG.md).
