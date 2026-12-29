# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Added Ruby 4.1 support to the source gem. Precompiled gems still cover
  Ruby 3.3, 3.4, and 4.0.

### Changed

- Upgraded the `maxminddb` crate from 0.34.1 to 0.35.0 and `magnus` from
  0.9.4 to 0.9.5. The `magnus` update fixes a build error on Ruby 4.1 on Windows.

### Fixed

- `Reader#each` and Enumerable methods such as `first` now let other Ruby
  threads run during a long search for the next network. `Timeout` and Ctrl-C
  can interrupt the search.

## [0.9.0] - 2026-12-23

### Changed

- Upgraded the `maxminddb` crate from 0.33.0 to 0.34.1. This changes how the
  reader handles some unusual or corrupt databases:
  - `Reader.new` raises `InvalidDatabaseError` for a database whose metadata
    `description` map repeats a language key. Previously it kept the last
    description, as the official gem does.
  - A database without the optional `languages` metadata key now opens, and
    `metadata.languages` returns `[]`. Previously `Reader.new` raised
    `InvalidDatabaseError`. The official gem returns `nil`.
  - A lookup that uses every address bit without reaching a record, as in a
    search tree with a cycle, raises `InvalidDatabaseError`, as the official
    gem does. Previously it returned `nil`.
  - Lookups and `Reader#verify` raise `InvalidDatabaseError` for a record with
    a map key that is not a string. Previously a byte-string key was returned
    as a String.
  - Lookups and `Reader#verify` raise `InvalidDatabaseError` for a record with
    an extended type byte of zero. Previously it was read as a map.
  - `Reader#verify` also rejects a pointer to another pointer, and counts the
    full nesting depth each time it reaches a shared value.

### Fixed

- `Reader#each`, the Enumerable methods and `Reader#verify` now raise
  `InvalidDatabaseError` for a database whose search tree has too many paths.
  Previously, a corrupt database of less than 1 KB could keep them running
  without end. The limit is 128 node visits for each node in the tree, or
  1,048,576 visits if that is larger. A valid database in which very many
  branches share nodes can also reach it. `Timeout` and Ctrl-C still cannot
  interrupt `verify` or a single step of `each`, which can take many seconds on
  a large crafted file.
- `Reader#each` now names the limit in the error message if a database exceeds
  one. Previously, the message said that the data section contains bad data.
- `Reader#verify` no longer rejects valid databases that store identical search
  subtrees once. It now rejects a database whose search tree is too deep below
  an IPv4 alias.
- On Windows, `Reader.new` now opens a path that is tagged as binary
  (`ASCII-8BIT`) and holds UTF-8 bytes, such as `"café.mmdb".b`, as `File.open`
  does. Previously it raised `EncodingError` if the path was not ASCII. A
  binary path that is not valid UTF-8 still raises `EncodingError`.

## [0.8.0] - 2026-11-25

### Changed

- **Breaking:** Ruby 3.3 or later is now required. Ruby 3.2 is end of life,
  and `magnus` 0.9 no longer builds against it.
- **Breaking:** Building from source now requires Rust 1.85 or later, because
  `magnus` 0.9 does.
- **Breaking:** Lookups no longer call `to_s` on an argument that is neither a
  String nor an `IPAddr`, such as a Symbol. They pass it to `IPAddr.new`, as the
  `maxmind-db` gem does, which raises `IPAddr::AddressFamilyError`.
- **Breaking:** `get_many` and `get_many_path` now raise the closed-reader
  `RuntimeError` if the reader is closed before the last lookup, as `get` does.
  Previously they finished with the database that was open at the start.
- **Breaking:** `Reader.new` now converts the path as `File.open` does. A UTF-16
  path raises `Encoding::CompatibilityError`, unless Ruby converts it because
  `Encoding.default_internal` is set. On Linux, any other path that is not in
  UTF-8 is converted to UTF-8 only if `Encoding.default_internal` is set.
- Upgraded the `maxminddb` crate from 0.32.0 to 0.33.0, which fixes network
  iteration omitting some IPv6 networks and decoding of some four-byte data
  pointers.
- Opening a reader now builds a prefix index, which makes lookups that find no
  record about 25% faster. Opening in a memory-mapped mode takes longer. With a
  111 MB GeoIP2 City database, it went from about 7 to 150 microseconds. Reuse
  readers rather than opening one for each request.
- Upgraded `magnus` from 0.8 to 0.9 and updated other Rust dependencies.
- The source gem now includes `Cargo.lock` and the release build profile, so
  installing from source builds the tested dependency versions with the same
  optimizations as the native gems.
- `Reader#verify` and opening a database in `MODE_MEMORY` now release Ruby's
  global VM lock while they work, so other Ruby threads are no longer stalled.
  Verification still cannot be interrupted part way through.

### Fixed

- Fixed a possible crash or memory corruption when GC compaction moved the
  internal string cache. The cache is now pinned so compaction cannot move it.
- `Reader#get_path` and `Reader#get_many_path` no longer deadlock when a path
  element defines `to_str` or `to_int` and that method calls back into the
  reader or releases the GVL.
  Ruby conversion methods no longer run while the path cache lock is held.
- Anything an argument's `to_str`, `to_ary` or `to_int` raises or throws now
  reaches the caller. Previously it was replaced with an `ArgumentError`, or
  ignored when another conversion succeeded. Only these are still treated as an
  argument of the wrong type: a `TypeError`, a number such as `Float::INFINITY`
  that has no Integer value, and a `Numeric` without `to_i`.
- `Reader` now matches the `maxmind-db` gem in several more calls:
  - `Reader.new` accepts a `Pathname` or any object with `to_path`, and its
    options as a positional Hash as well as keywords.
  - `Reader` can be subclassed. `new` returns an instance of the subclass and
    calls its `initialize`.
  - Errors opening or memory-mapping the database file raise the matching
    `Errno` exception, such as `Errno::EACCES` or `Errno::EISDIR`, instead of
    `IOError`. Their messages keep the encoding of the path.
  - Invalid IP addresses raise `IPAddr::InvalidAddressError`, a subclass of
    `ArgumentError`. Lookups accept CIDR strings such as `"1.2.3.4/32"` and
    scoped IPv6 addresses such as `"fe80::1%eth0"`, as `IPAddr.new` does.
  - `metadata` works after `close`.
- `Reader#each(nil)` now iterates over the whole database, as documented,
  instead of raising `ArgumentError`. `each` now raises `ArgumentError` for
  extra arguments, and checks the network when called without a block rather
  than when the returned enumerator is first used.
- `get_many` and `get_many_path` now raise a `StopIteration` that a non-Array
  input raises from its `each`. Previously they treated it as the end of the
  input and returned a short result. A lookup error, such as an invalid IP,
  now stops a non-Array input's `each` and is raised even if that `each`
  rescues it. If a lookup never finishes, such as because `each` catches a
  `throw` from it, they raise `RuntimeError` instead of returning a short
  result.
- `Metadata#search_tree_size` no longer wraps to a wrong value, such as 0,
  for databases whose search tree is 4 GiB or larger. It is now computed in
  64 bits.
- Fixed a memory leak where an external enumerator from `Reader#each` that
  was not run to the end kept the database mapped or in memory after `close`
  and garbage collection.
- `require 'maxmind/db/rust'` no longer raises `LoadError` with the precompiled
  gems. The gem now loads the extension from the Ruby version directory that
  those gems use.
- `require 'maxmind/db/rust'` no longer fails if the application defines a
  top-level `DB`, such as Sequel's usual `DB` constant. It also no longer skips
  defining its own classes if there is a top-level `Reader`.
- The error raised for an IPv6 address in an IPv4-only database, and for an
  `IPAddr` that claims to be IPv4 but holds a larger address, now builds its
  message the way the `maxmind-db` gem does. An exception or `throw` from the
  argument's `to_s` reaches the caller, and the message keeps the text's
  encoding. Previously such an exception was ignored and the message showed
  `#<IPAddr:0x...>` instead of the address.

## [0.7.0] - 2026-09-12

### Changed

- Upgraded the `maxminddb` crate from 0.30.0 to 0.32.0, adding resource
  limits for decoding and verification of malformed databases, fixing
  overflowing extended data types, and improving record decoding, search-tree
  lookups, and selective path lookups.
- Databases that exceed the new decoding or verification limits now raise
  `InvalidDatabaseError`, including databases that previously decoded successfully.
- Updated Rust and Ruby dependencies.
- Updated the MaxMind-DB test submodule and added coverage for the new resource
  limits and expanded malformed database corpus.

## [0.6.0] - 2026-07-19

### Added

- Added `Reader#verify` for opt-in comprehensive database integrity checks
  using the verifier introduced by `maxminddb` 0.30.0.
- Added iteration and shared-reader thread-scaling benchmarks, including a
  cache-root retention check across thread churn.

### Performance

- Batched Ruby array and hash insertion while decoding MMDB records to reduce
  protected Ruby C API calls during full-record lookups.
- Replaced per-thread string caches with one fixed-size process cache that uses
  its Ruby root array directly, improving reuse while bounding retained memory.
- Batched `get_many` and `get_many_path` result construction to reduce Ruby
  array insertion overhead for large input collections.
- Improved `IPAddr` lookup performance by converting its public integer
  representation directly instead of allocating packed address strings.
- Avoided allocating a temporary candidate vector on parsed-path cache hits.

### Changed

- Upgraded the `maxminddb` crate to 0.30.0, improving selective path decoding
  and hardening iteration and verification of corrupt databases.
- Documented selective lookup and input-type performance guidance, and
  clarified that thread-safe lookups remain serialized by MRI's global VM lock.
- Documented the file-lifecycle safety contract for memory-mapped readers and
  the requirement to atomically replace database paths during updates.
- Simplified reader ownership by removing redundant outer `Arc` wrappers and a
  duplicate closed flag while preserving atomic close semantics.
- Removed the redundant extension-level Cargo lockfile; workspace builds use
  the root lockfile as the single dependency lock.
- Moved MMDB-to-Ruby decoding and string-cache logic into a focused Rust module.
- Moved metadata storage and Ruby method registration into a focused Rust
  module.
- Moved parsed-path ownership, hashing, matching, and conversion into a focused
  Rust module.
- Moved reader behavior and Ruby method registration into a focused Rust module,
  leaving the crate root responsible only for extension initialization.
- Moved extension namespace and cache-root setup into a focused initialization
  module.
- Alternated baseline and candidate subprocesses between benchmark samples to
  reduce order and thermal bias in git-ref comparisons.
- Added fixed-record and prebuilt-`IPAddr` benchmark cases for cache-hot and
  input-conversion performance comparisons.
- Extended allocation benchmarking to cover selective batch lookups.

### Fixed

- Made decoded MMDB strings consistently frozen regardless of whether their
  length qualifies for the bounded string cache.
- Decoded MMDB UTF-8 strings and map keys directly into Ruby strings from raw
  bytes, avoiding unchecked Rust strings while preserving Ruby's behavior for
  invalid UTF-8 in corrupt databases.
- Propagated Ruby hash insertion errors from `Metadata#description` instead of
  silently returning a partial description.

## [0.5.0] - 2026-06-14

### Added

- Added `MODE_FILE` as an official-gem compatibility alias for path-backed
  memory-mapped readers.
- Added `MODE_PARAM_IS_BUFFER` for constructing readers from Ruby strings
  containing database bytes.
- Added `Reader#get_path` and `Reader#get_many_path` for selective path lookups.
- Added `Reader#get_many` for batch lookups over arrays and enumerables.
- Added Enumerator return support for `Reader#each` when called without a block.
- Added `Reader#inspect` with closed state and database IP version.
- Added benchmark tooling for comparing git refs and measuring Ruby object
  allocations.
- Added official gem parity tests, compatibility audit tests, bad data corpus
  tests, and reader concurrency stress tests.

### Changed

- Upgraded the `maxminddb` crate to 0.28.1.
- Improved IPv4 string lookup performance with a strict fast-path parser.
- Streamed non-array `get_many` and `get_many_path` inputs instead of
  materializing enumerables.
- Cached parsed lookup paths per reader to reduce repeated path parsing.
- Simplified reader open mode parsing and centralized lookup error handling.
- Documented Rust extension safety invariants and `Send` requirements.

### Fixed

- Fixed source gem native extension installation so `require "maxmind/db/rust"`
  works after installing the source gem.
- Removed an unsafe reader iterator transmute.
- Improved invalid database error construction consistency across reader open
  and iteration paths.
- Fixed dead test assertions and made adapted MaxMind tests independent of the
  current working directory.

### Security

- Pinned GitHub Actions to commit SHAs.
- Restricted workflow permissions and disabled persisted checkout credentials.
- Added a zizmor workflow and source-gem install smoke test to release checks.

## [0.4.0] - 2026-04-25

### Performance

- Restored lookup performance with a generic bounded cache of frozen Ruby strings reused across decoded keys and scalar values.
- Removed hardcoded interned string tables in favor of the generic string cache.
- Simplified decoding so lookups and iteration use the same `maxminddb` decode path again.
- Reduced repeated cache-root lookup overhead with a thread-local `OnceCell` for the Ruby-owned string cache roots.
- Borrowed decoded map keys directly during deserialization to avoid `Cow` overhead in the hot decode path.
- Upgraded `maxminddb` crate to 0.28.0, which includes several performance
  improvements.

## [0.3.0] - 2026-02-22

### Changed

- Improved lookup performance by using a generic bounded key cache for decoded map keys.
- Improved `IPAddr` lookup performance by decoding packed bytes from `IPAddr#hton` directly.
- Switched map-key cache hashing to `FxHashMap` for faster key-cache access.
- Switched map-key cache roots to a Ruby-owned cache array with Rust key-to-index lookups.
- Refactored duplicated prefix and `within` decode paths in the Rust reader for simpler maintenance.
- Refactored duplicate database file-open error handling shared by MMAP and MEMORY modes.
- Updated Rust and Ruby dependencies.
- Added Ruby 4.0 coverage to CI workflows.

### Fixed

- Made extension initialization idempotent across `MaxMind::DB` class/module loading modes to avoid typed-data incompatibility when the extension is loaded more than once.
- When loaded with the official `MaxMind::DB` class, `MaxMind::DB::Rust` now uses anonymous module creation to preserve canonical module naming.
- Scoped Rust dependency cache per Ruby version in CI tests and stopped caching `target/` in the test workflow to avoid cross-version artifact contamination.

## [0.2.1] - 2025-12-18

### Changed

- Upgraded to the `0.27.1` release of the `maxminddb` crate.

## [0.2.0] - 2025-11-28

### Changed

- Upgraded to the `0.27.0` release of the `maxminddb` crate.
- Expanded String interning.

## [0.1.4] - 2025-11-16

### Fixed

- Release workflow for publishing multiple platform-specific gems

## [0.1.3] - 2025-11-16

### Added

- Pre-compiled native gems for multiple platforms, eliminating the need to compile Rust during installation:
  - `x86_64-linux` (Linux x86_64)
  - `aarch64-linux` (Linux ARM64)
  - `x86_64-darwin` (macOS Intel)
  - `arm64-darwin` (macOS Apple Silicon)
  - `x64-mingw-ucrt` (Windows)
  - `x86_64-linux-musl` (Alpine Linux)
- Source gem as fallback for platforms without pre-compiled binaries

## [0.1.2] - 2025-11-15

### Added

- Automated release script (`dev-bin/release.sh`) that validates changelog dates, updates gemspec version, runs tests, and creates GitHub releases

### Changed

- Updated actions/checkout from v4 to v5 in GitHub workflows

### Fixed

- Release workflow no longer runs twice (removed redundant triggers)

### Removed

- Unused test/maxmind-db-reader-ruby git submodule (documentation now references upstream repository by URL)

## [0.1.1] - 2025-11-15

### Fixed

- Release workflow now has environment set.

## [0.1.0] - 2025-11-15

### Added

- Initial release
- Reader class with `get()`, `get_with_prefix_length()`, `metadata()`, `close()`, and `closed()` methods
- Metadata class with all standard MaxMind DB metadata attributes
- Support for MODE_AUTO, MODE_MEMORY, and MODE_MMAP modes
- Iterator support via `each` method (Enumerable interface)
  - Iterate over all networks in database
  - Network-scoped iteration with optional CIDR parameter (String or IPAddr)
- InvalidDatabaseError exception for corrupt databases
- Thread-safe implementation using Rust Arc and RwLock
- Support for both String and IPAddr IP address inputs
- High-performance Rust implementation using maxminddb crate
- Comprehensive API documentation

### Not Implemented

- MODE_FILE support (use MODE_MMAP instead)
- File descriptor support in constructor

[0.9.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.8.0...v0.9.0
[0.8.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.2.1...v0.3.0
[0.2.1]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.2.0...v0.2.1
[0.2.0]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.1.4...v0.2.0
[0.1.4]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/oschwald/maxmind-db-rust-ruby/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/oschwald/maxmind-db-rust-ruby/releases/tag/v0.1.0
