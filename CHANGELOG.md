# Changelog

All notable changes to this project are documented in this file.

## [0.6.1](https://github.com/supabase-community/realtime-ex/compare/v0.6.0...v0.6.1) (2026-12-26)


### Bug Fixes

* harden realtime channel lifecycle ([e8926fa](https://github.com/supabase-community/realtime-ex/commit/e8926fa5945a742fcbba68439b6bd4e171173790))
* **realtime:** correct channel removal and token refresh ([#49](https://github.com/supabase-community/realtime-ex/issues/49)) ([8ac71d0](https://github.com/supabase-community/realtime-ex/commit/8ac71d0b03b6f7134820949647ee135eaffbab50))


### Miscellaneous Chores

* **nix:** migrate dev shell to beam-overlay ([973f089](https://github.com/supabase-community/realtime-ex/commit/973f089c39493e9b487f1826c0d60123df0d860b))
* update contact email ([cf0903a](https://github.com/supabase-community/realtime-ex/commit/cf0903a6b7725d33fda5dac6573e3ab3a1f8482a))
* update realtime dependencies ([f3fdbb6](https://github.com/supabase-community/realtime-ex/commit/f3fdbb65359ab5153e2cf3fed3faee22614823e4))

## [0.6.0](https://github.com/supabase-community/realtime-ex/compare/v0.5.0...v0.6.0) (2026-10-16)


### Features

* filter builder, select, heartbeat telemetry and presence fixes ([#44](https://github.com/supabase-community/realtime-ex/issues/44)) ([6fa0dae](https://github.com/supabase-community/realtime-ex/commit/6fa0dae897097e1b5ef324568eff17c2df652aed))
* rejoin backoff, duplicate binding dedup and aligned binding ids ([#46](https://github.com/supabase-community/realtime-ex/issues/46)) ([ce458d9](https://github.com/supabase-community/realtime-ex/commit/ce458d9884868bad815216ae82499810e8bf5648))
* serializer behaviour and vsn 2.0.0 binary framing ([#43](https://github.com/supabase-community/realtime-ex/issues/43)) ([3aec1d6](https://github.com/supabase-community/realtime-ex/commit/3aec1d636658322e7c02cd81a4c2dae942a7cfb7))


### Bug Fixes

* realtime protocol correctness (join, ack, heartbeat, tls) ([#42](https://github.com/supabase-community/realtime-ex/issues/42)) ([73548ac](https://github.com/supabase-community/realtime-ex/commit/73548ac3a4a1a536c4b33cb22202462d2a678b4f))

## [0.5.0](https://github.com/supabase-community/realtime-ex/compare/v0.4.0...v0.5.0) (2026-04-07)


### Features

* add list channels helper ([#40](https://github.com/supabase-community/realtime-ex/issues/40)) ([dcbc13d](https://github.com/supabase-community/realtime-ex/commit/dcbc13dc651aed33b72dd763292688bc31eb78c2))
* broadcast message replay ([#39](https://github.com/supabase-community/realtime-ex/issues/39)) ([d204472](https://github.com/supabase-community/realtime-ex/commit/d20447258a6251784161281663f77fbcb409dcdf))


### Miscellaneous Chores

* remove readme warning ([d0ccebd](https://github.com/supabase-community/realtime-ex/commit/d0ccebdf823a69a2fe57f6c8d783385da3305f9a))

## [0.4.0](https://github.com/supabase-community/realtime-ex/compare/v0.3.0...v0.4.0) (2026-03-09)


### Features

* developer experience and observability ([#33](https://github.com/supabase-community/realtime-ex/issues/33)) ([373e26a](https://github.com/supabase-community/realtime-ex/commit/373e26af778d12e746fc48db4aa6721d85c673c2))
* **phase-2:** http fallback, token refresh, broadcast.self and wildcard events ([#32](https://github.com/supabase-community/realtime-ex/issues/32)) ([ffd2f5f](https://github.com/supabase-community/realtime-ex/commit/ffd2f5f43a0b2a87b5587ae4a8258dcbf2a73984))
* supabase-ex integration and documentation ([#35](https://github.com/supabase-community/realtime-ex/issues/35)) ([14c200b](https://github.com/supabase-community/realtime-ex/commit/14c200b2f4a7fb63437a714cc4fa42012d0cbb46))


### Continuous Integration

* add automatic hex publish ([ee1e522](https://github.com/supabase-community/realtime-ex/commit/ee1e522141faff5b27919a233294a53430ae9d93))

## [0.3.0](https://github.com/supabase-community/realtime-ex/compare/v0.2.0...v0.3.0) (2026-03-09)

### Features

- Message buffering and server binding validation ([#30](https://github.com/supabase-community/realtime-ex/issues/30)) ([5549e08](https://github.com/supabase-community/realtime-ex/commit/5549e0842efb7b788839deef4cb29d78acb3334c))

## [0.2.0](https://github.com/supabase-community/realtime-ex/compare/v0.1.0...v0.2.0) (2025-11-10)

### Features

- Add broadcast acknowledgment ([#18](https://github.com/supabase-community/realtime-ex/issues/18)) ([7960d2b](https://github.com/supabase-community/realtime-ex/commit/7960d2b7415e9e01d84ef279ae0f84dc236c2891))
- channel and channel registry management ([#12](https://github.com/supabase-community/realtime-ex/issues/12)) ([fe066c9](https://github.com/supabase-community/realtime-ex/commit/fe066c925ac0c6c60325730c23b7259099a617c5))
- improved api based on realtime-js ([#14](https://github.com/supabase-community/realtime-ex/issues/14)) ([3eee6ac](https://github.com/supabase-community/realtime-ex/commit/3eee6acfe8cbf3640d272c48f0dd0cc72d0d5b32))
- websocket connection ([#13](https://github.com/supabase-community/realtime-ex/issues/13)) ([ead723e](https://github.com/supabase-community/realtime-ex/commit/ead723e36db85185a2c9e1805f652666244aed74))

## [0.1.0] - ...

### Added

- Initial release with core features
