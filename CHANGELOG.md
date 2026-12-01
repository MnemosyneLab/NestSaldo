# Changelog

## Unreleased

### Added

- Repository layout for the native macOS app, C bridge and Go backend.
- Independent Go backend snapshot with backend tests and synthetic fixtures.

### Changed

- Start the native lineage at v2.0.0-dev.1 with isolated application storage
  and a baseline SQLite schema.
- Keep local backups and market-price retrieval for configured instruments.

### Removed

- Built-in assistant, mobile interface, automatic cloud replication, and
  provider discovery of instrument candidates.
- Historical database upgrades and imported process documentation.
