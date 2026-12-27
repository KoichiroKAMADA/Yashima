# Changelog

All notable changes to Yashima are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and Yashima uses semantic Git tags for releases.

## [Unreleased]

## [1.0.1] - 2026-12-27

### Added

- English and Japanese announcement kits with launch gates, pitch copy, claim
  boundaries, quantitative-summary templates, and comment-reply seeds.
- English and Japanese adoption-measurement guides for app-side before/after
  counters, cache-source reporting, and future package-performance review
  questions.

### Changed

- Benchmark harness now prints reproducibility environment details and frames
  measurements around repeated local generation avoided by Yashima.
- Bug report form now uses the current stable release in its version
  placeholder.
- README installation and AI-agent planning examples now point at `1.0.1`.

### Fixed

- `value`, `refresh`, and optional generation no longer fail with
  `YCache.Error.cacheMiss`, or return an existing value without regenerating it,
  when they overlap a `valueIfCached` or `.cacheOnly` lookup for the same entry.
- `valueIfCached` and `.cacheOnly` lookups no longer wait for a generation that is
  already running; they return the currently cached value or a miss.
- A storage read that overlaps a newer write no longer replaces the newer value
  in memory.
- A lookup that fails to decode a stored entry no longer removes a newer entry
  stored in the meantime.
- A memory lookup that overlaps a write no longer reports a false
  `YCache.Error.valueTypeMismatch`.

## [1.0.0] - 2026-07-07

### Added

- DocC documentation catalog for Swift Package Index hosted documentation.
- Swift Package Index manifest.
- Comparison guide, benchmark harness, and `llms.txt` discovery index.
- README badges and explicit "When Not to Use Yashima" guidance.
- Public-import documentation example tests that keep README-style workflows
  compiling against the shipped API.
- Public API inventory notes for direct `ImageCodec` usage, including
  `ImageCodec.Value` and JPEG quality normalization.
- English and Japanese FAQ pages for adoption and support questions.
- English and Japanese practical recipe pages for thumbnails, metadata,
  rendered documents, search artifacts, and variant previews.
- GitHub issue forms that route reproducible bugs and documentation corrections
  toward public-safe reports.

### Changed

- README installation and AI-agent planning examples now point at the stable
  `1.0.0` release line.
- Production-use copy now marks the Mugen Clock download count as
  maintainer-reported rather than independently verified.
- README and `llms.txt` now link to Swift Package Index, FAQ, and GitHub
  Discussions.
- Public API documentation now records the 1.0 API stability review and adds DocC
  comments across the current public symbol surface.

## [0.5.0] - 2026-06-29

### Added

- `CacheKey.stableIdentifier`, a key-only stable opaque string for external
  labels, auxiliary file names, and deduplication contexts.

### Changed

- README installation and AI-agent planning examples now point at the `0.5.x`
  release line.
- Public docs clarify that `stableIdentifier` is not a storage entry identifier;
  effective cache entries still depend on both `CacheKey` and
  `CacheCodec.identifier`.

## [0.4.0] - 2026-06-23

### Added

- `CompressedDataCodec`, an explicit LZFSE-compressed `Data` codec for large
  text-like generated artifacts such as rendered HTML, JSON, manifests, and
  summaries.
- Tests for compressed-data round trips, codec identity separation, and corrupt
  compressed payload handling.

### Changed

- README installation guidance moved to the `0.4.x` release line.

## [0.3.0] - 2026-06-22

### Added

- `YCache.Options.uiLifecycle` for SwiftUI `List`, `LazyVGrid`, `.task(id:)`,
  and other caller-lifetime-bound workloads.
- Single-flight and cancellation behavior for optional generation APIs.
- Documentation for video thumbnails, PhotoKit thumbnails, SwiftUI lifecycle
  usage, and small `Codable` derived values.

### Changed

- Optional generation now shares concurrent miss work while preserving the rule
  that `nil`, `CancellationError`, and thrown failures are not stored.
- Storage metadata schema remained compatible with `0.2.x`.

## [0.2.0] - 2026-06-22

### Added

- First public-ready release of the Swift Concurrency-first local artifact
  cache.
- Async/await cache API with stable cache identity based on cache keys and codec
  identifiers.
- Memory and disk cache layers with configurable budgets and lifecycle
  operations.
- Single-flight request coalescing with cancellation-aware options for UI-bound
  workloads.
- Standard conveniences for images, `Data`, and `Codable` values built on the
  codec-based core.
- Yashima Preview Lab sample app and stress runner.
- Public documentation, security policy, contribution guide, and Swift Package
  Manager installation guidance.

## [0.1.0] - 2026-06-15

### Added

- Initial Yashima package bootstrap.
- Core cache engine, `CacheKey`, codec protocol, standard codecs, memory store,
  storage store, public `YCache` API, tests, CI, MIT license, and initial public
  documentation.

[Unreleased]: https://github.com/KoichiroKAMADA/Yashima/compare/1.0.1...HEAD
[1.0.1]: https://github.com/KoichiroKAMADA/Yashima/compare/1.0.0...1.0.1
[1.0.0]: https://github.com/KoichiroKAMADA/Yashima/compare/0.5.0...1.0.0
[0.5.0]: https://github.com/KoichiroKAMADA/Yashima/releases/tag/0.5.0
[0.4.0]: https://github.com/KoichiroKAMADA/Yashima/releases/tag/0.4.0
[0.3.0]: https://github.com/KoichiroKAMADA/Yashima/releases/tag/0.3.0
[0.2.0]: https://github.com/KoichiroKAMADA/Yashima/releases/tag/0.2.0
[0.1.0]: https://github.com/KoichiroKAMADA/Yashima/tree/0.1.0
