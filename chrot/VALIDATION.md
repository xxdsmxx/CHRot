# CHRot Lite — Validation record

Version 2.0-beta

This document records completed validation of CHRot Lite. It summarizes in-game observations, automated test results and the tested build. For testing instructions, see [TESTING.md](TESTING.md).

## Development history

CHRot Lite began with a working Complete Heal rotation macro that I originally built myself for my own EverQuest setup. As my healing needs grew, so did the tool. Getting from that macro to the first Lite build involved several stages of development and in-game testing:

- Porting the original casting behavior, manually configured cast spacing and DanNet handoffs to Lua.
- Building the management interface, cleric discovery, remote loading and unloading, and coordination across computers.
- Adding live roster changes, mana trends, target changes and final-second HP interruption.
- Refining reliability and performance through hands-on testing, including raid encounters, and improving the readability and organization of the code.

By the first Lite alpha, much of the underlying functionality had already been developed and exercised in-game. The Lite version numbers reflect subsequent work on the standalone, single-rotation application, its packaging and its own testing. Earlier in-game experience informed the design, but the validation results below are specific to the Lite releases identified.

## Validation summary

| Area | Status |
| --- | --- |
| Lua syntax checks | Passed |
| Offline regression suite | 36/36 scenarios passed in each of six routing configurations (216/216 total executions) |
| Creator's in-game use of v1.1.6-beta | Reported working well; X shutdown confirmed |

CHRot Lite is a beta. Results apply to the version and test environment identified below; they are not a certification of compliance or approval.

## 1. In-game observations

The following are the creator's in-game observations during interactive testing of the listed versions.

| Release / testing period | Reported observations |
| --- | --- |
| v1.1.1–v1.1.2 | Manager startup and cleric discovery; single-rotation behavior; live target changes, hot-swapping, range skips, final-second HP cancellation and mana analytics. Intermittent first-start failures were observed. |
| v1.1.2-alpha | With seven workers reporting ready, the configuration acknowledgement timed out and Stop was confirmed. The stage at which startup failed was visible, but the cause of the missed acknowledgement was not established. |
| v1.1.3-beta | First-click startup reported improved; screenshot showed seven clerics running. Current/Next highlights received positive feedback. |
| v1.1.4–v1.1.5-beta | A suspected gap at the end of the rotation was explained by clerics casting on another screen. No timing-engine change was needed. The creator reported the beta working well. |
| v1.1.6-beta | Creator reported that the application worked great and X exit was perfect. |

## 2. Automated regression testing

The included tests/mock_mq.lua exercises the actual init.lua using simulated game clients, MQ APIs, DanNet message queues, cast timers, configuration files and UI controls. This makes it possible to test message loss, duplicates, zoning and other failures in a controlled environment without running an EverQuest client.

Both Lua files passed LuaTeX syntax checks. The test suite was run again on v1.1.6-beta during review packaging and on the renamed v2.0-beta release, with the following results:

| DanNet routing configuration | Result |
| --- | ---: |
| Qualified local identity and qualified peers | 36/36 |
| NULL node name with qualified peers | 36/36 |
| NULL node name with bare peers | 36/36 |
| Nil node name with bare peers | 36/36 |
| Mixed qualified and fallback routing | 36/36 |
| Unavailable EverQuest server identity with MacroQuest server fallback | 36/36 |
| **Total** | **216/216** |

These are 36 distinct scenarios exercised in six routing configurations. They run on LuaTeX's Lua runtime with simulated APIs, rather than actual EverQuest clients. Each run ended with ALL OFFLINE SMOKE TESTS PASSED.

### Scenario coverage

The regression suite covers:

- Startup and manual discovery, cleric-only validation, no automatic load or casting, and initial UI sizing.
- Manual casting order and spacing, single-cleric behavior, seven-cleric wraparound, and Current/Next labels.
- Live target and spacing changes, hot-swapping, range skipping, fallback selection, mana trends and final-second HP checks, including cancellation disabled.
- Bounded and throttled cast retries; no interruption of unrelated manual spells in the simulated scenarios.
- Missing or duplicate startup messages, readiness-only startup, failure timeout, stale token protection, wrong-manager message rejection, lost handoff and confirmed stop.
- Worker lease expiry, zone changes and no automatic restart; supervised-use duration beyond the former countdown with simulated adequate mana recovery.
- Saved settings, legacy cleric-pool cleanup, malformed configuration and stopped-state restart.
- X/Exit shutdown, assigned and unassigned worker unloading, reconnect-and-retry after unconfirmed shutdown, and closing immediately after Load All.

The tests also assert that mocked MQ calls do not occur inside ImGui rendering and check balanced row-ID scopes.

### Shutdown checks added or updated in v1.1.6-beta

The latest suite verifies that X and Exit stop new casts, allow existing casts to finish, unload reporting workers and allow the application to be relaunched normally. Known unassigned workers are included. If a stop or worker exit cannot be confirmed, the manager remains open instead of claiming a clean shutdown. Pending worker loads are included in shutdown handling.

All of these shutdown checks passed in simulation across the six routing configurations. The creator separately confirmed successful X exit in-game.

### Earlier offline regression results

| Release | Scenarios per routing configuration | Passed executions across all six |
| --- | ---: | ---: |
| v1.1.1-alpha | 19 | 114/114 |
| v1.1.2-alpha | 26 | 156/156 |
| v1.1.3-beta | 30 | 180/180 |
| v1.1.4-beta | 31 | 186/186 |
| v1.1.5-beta | 33 | 198/198 |
| v1.1.6-beta | 36 | 216/216 |
| v2.0-beta | 36 | 216/216 |

The suite grew as behavior changed and regressions were identified. Earlier version runs are historical evidence; the current suite is the relevant baseline for v2.0-beta, which changes only the version label.

## 3. Source and package identification

The release was built from the verified, supplied development baseline. Its exact source provenance, original filename and intermediate release checksums remain in the archived development validation record; they have not been discarded. The baseline itself is not included in the release package.

| Item | SHA-256 |
| --- | --- |
| Archived development baseline (67,273 bytes) | f530e14d01018ca370732b2a33fdf06261fcfde40730b30eb05f169f864cab0d |
| Original v1.1.6-beta ZIP (before final documentation review) | c0ef751d8004356acbf465a99136831d32de042c4bc483e052aaafea60c8b77e |
| Original v1.1.6-beta init.lua | f4010f67883704519b65a6b54f8530a2cef7064c8b21cd49dd556132669ccdc0 |
| v1.1.6-beta review-package init.lua | 33346d2a2a9152e258aa21b379eb897d61f5206e132bd792350bc442fc6e1788 |
| chrot/init.lua (v2.0-beta) | ddc151b92a626193afac2d86deae317c48b03c6c492822bb764f51f7e11a6d47 |
| chrot/tests/mock_mq.lua | 503436696ccce4fff171791d959bb6f17c90d7d0cee38f34e712dd088986ea56 |
| Supplied REDGUIDES.md | 907b67173a7e304839f16b8bb396f96e8f4220c2e27150659b19d7fc0554489f |

The original ZIP passed archive integrity checking and has the standard chrot/init.lua entry point. The review package contains the approved documentation and eight updated source-comment lines; all executable source lines are unchanged. The original and v1.1.6-beta review-package init.lua files compiled to byte-for-byte identical stripped LuaTeX bytecode. For v2.0-beta, the only further source changes are the version header comment and the VERSION display constant. The regression suite passed again on the renamed packaged source. REDGUIDES.md is preserved unchanged.

Source inspection found no hardcoded character roster, no automatic plugin/worker loading or startup casting, no second rotation creation path, no external web service API and a single command binding per role. These observations are not a comprehensive security audit.

## 4. Running the offline tests

From the chrot folder on a development machine with LuaTeX installed, run texlua tests/mock_mq.lua init.lua qualified. Repeat with these routing modes: null-name, null-short-peers, nil-short-peers, mixed and macroquest-fallback.

Syntax-only checks use luatex --luaconly -p init.lua and luatex --luaconly -p tests/mock_mq.lua. The tests are development tools; ordinary users do not need LuaTeX to run CHRot in MacroQuest.

The test outputs and development history remain archived. This record reflects the completed validation of v2.0-beta and the earlier in-game testing of v1.1.6-beta.
