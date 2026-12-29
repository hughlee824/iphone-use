# Testing and acceptance

Build and test the exact source you intend to distribute. Device-free checks, installation checks and physical-device acceptance establish different facts; report each separately. Raw screenshots, AX trees, device identifiers, signing information and investigation logs belong under ignored `.local/`, not in public documentation.

## Real-app benchmark

See [iphone-use-benchmark](https://github.com/hughlee824/iphone-use-benchmark) for the task list, offline prompt preview, device permissions and review criteria. Run [internal device regressions](device-regressions.md) separately. Shared checks never run either suite on a phone.

## Shared engineering checks

On a Mac with full Xcode selected, Python 3.9+ and Node.js 22+, install the pinned SwiftLint and run:

```sh
python3 -m venv .build/test-venv
. .build/test-venv/bin/activate
python3 -m pip install -r scripts/tests/requirements.txt
python3 scripts/tools/install-swiftlint.py
python3 scripts/tools/install-actionlint.py
python3 scripts/check.py
```

The isolated test environment installs the pinned dependencies in [scripts/tests/requirements.txt](../scripts/tests/requirements.txt). PyYAML parses workflow structures for regression checks; it is not a CLI or plugin runtime dependency. Use this environment for direct Python test commands too.

This is also the entry point for CI and release checks. It checks documentation links, runs strict SwiftLint, builds the CLI, runs the shared-package and Core Swift suites, Objective-C runtime doubles, Python integration tests and Node template tests, builds the unsigned iOS Runner, and checks/packages the plugin. `--jobs 2` is the default build concurrency. Missing tools or the required CLI fail the check. Root `swift test` alone does not run the dependency package's tests.

CI always runs `quick` on Linux. Pull requests and pushes to `main` share [one path selector](../scripts/checks/ci-scope.py). It counts both sides of renames and combines the checks for all changed files.

- For PRs, CI verifies the merge commit and both parents, then compares the merge tree with the base parent.
- For pushes to `main`, `quick` verifies the checked-out tip and compares its tree with the nearest ancestor whose latest `main` push run of this repository’s `ci.yml` succeeded. This includes changes still present from earlier failed, cancelled or unfinished pushes. For example, if a Swift change fails CI and the next push edits only the README, the next run still checks `native`.
- Only `quick` fetches full history. New branches, forced pushes, unavailable run history and missing or untrusted baselines trigger all groups.
- A newer PR run supersedes the previous one. Each push and manual run has its own concurrency group so a docs change cannot cancel an earlier native check.

The required `test` gate runs even after upstream failures. It requires a successful `quick` job and success for each selected job. Only explicitly excluded groups can report `skipped` on PRs and `main` pushes.

| Changed paths | Additional PR and main jobs |
| --- | --- |
| Root READMEs and Markdown under `docs/` except the packaged `docs/install.md` | None |
| Plugin and skill trees, marketplace manifests, portable installer, root npm manifest, plugin tools and their Python integration tests | `plugin` |
| Swift and Runner trees, tests under `Tests/`, RunnerSupport and device tools | `native` |
| Brand tools and dependencies | `brand` |
| Runner icon and asset catalogs | `native`, `brand` |
| Shared brand assets including plugin artwork and the native preview favicon | `brand`, `plugin`, `native` |
| CI, shared checks, release tooling, installation guide, unknown paths or an empty diff | All groups including `artifact-transfer` |

Changes to the selector itself force all groups without running the modified selector for routing. A checkout mismatch or diff error fails `quick`. Manual CI always runs all groups. Locally, `--suite plugin` runs the Python plugin, skill, adapter and distribution tests with synthetic CLI responses. Full Python discovery in `native` also runs these tests. See [contribution rules](../CONTRIBUTING.md#development-and-validation).

When selected, the artifact transfer check uploads deterministic, non-installable release-shaped fixtures from a hidden `.build/releases` directory and downloads them in a separate job using the same pinned artifact actions as the draft-release workflow. The download must preserve the exact five-file inventory, directory layout and SHA-256 values; GitHub artifact digest mismatches also fail. The verifier regenerates its expectations independently, outside the downloaded tree. The required `test` gate includes this `artifact-transfer` job. Local quick checks cover missing, extra, renamed, nested, corrupted and symlinked files, but only the cloud job exercises GitHub's upload/download service. This check never creates a tag, Release, npm publication or installable CLI package, and does not replace release-package or physical-device acceptance.

For documentation-only changes:

```sh
python3 scripts/checks/check-docs.py
python3 -m unittest discover -s scripts/tests -p test_docs.py -v
```

The link checker checks local Markdown destinations, heading anchors and HTML resource links in non-ignored repository Markdown. It cannot verify remote URLs, client behavior or the accuracy of prose. Keep English and Chinese entry points aligned. See [architecture](architecture.md#engineering-checks) for module and fixture conventions.

The quick suite runs checksum-pinned Actionlint on the main and Homebrew template workflows. Embedded shell/Python lint integrations are disabled explicitly; this is workflow syntax and expression validation. The native suite also builds NativeTextProbe without signing and compiles ContactFaultHost against the current debug Core/RunnerSupport/bridge objects, then runs its fake-transport `--self-test`. None of these checks connects to a device.

The macOS `brand` job installs the pinned [brand dependencies](../scripts/brand/README.md) and runs `.build/brand-venv/bin/python scripts/brand/check.py`. It copies only source inputs into a temporary directory and regenerates all outputs without seeding existing assets. Manifest outputs must be Git-tracked; missing or undeclared tracked/generated files fail. Rebuilt assets and the Runner icon must match their separate baselines byte for byte. Brand-tool, artwork and dependency changes should run this separate command locally too; `scripts/check.py` covers the checker’s regression tests but does not install or require Sharp/Pillow. Automated reports never establish manual visual acceptance.

### CI before publication

For the CLI release and both npm packages, the [publication check](../scripts/release/require-ci.py) requires the latest `main` push run of `ci.yml` for the exact release SHA to pass. All six jobs must be present in the same attempt. The `quick` and `test` jobs must succeed. The gate accepts a skipped group only when `test` confirms that path selection excluded it.

Use **CI → Run workflow** for an optional full check. A successful manual run cannot replace a failed push run. If GitHub returns an incomplete job list, use **Re-run all jobs** on the affected push run.

Draft releases still run `python3 scripts/check.py` before packaging. Each release workflow keeps its own package checks. The npm `verify_only` option still requires a successful push and skips publication.

## Prepare a physical test

Use a disposable field or unsaved draft. Record the source commit, CLI version/build, Mac/Xcode/iOS versions, device model and selected mode. Build a fresh CLI and follow [source Runner setup](onboarding.md#源码开发入口) to build, **explicitly install**, and connect the newly signed Runner. Supplying a new `.xctestrun` to `connect` does not install its app. Confirm the running app belongs to the installation being tested; a compatible handshake alone does not prove its binary is fresh.

Use the selected CLI consistently. Preserve each command's exit status and complete receipt, then inspect its actual PNG and relevant AX value. Copy necessary evidence before the observation cache evicts it. Do not automatically retry an input after a timeout, lost reply or `unknown`; observe and determine what happened first. Handle actual device authentication on the phone.

### Ordinary text fixture

The [NativeTextProbe project](../scripts/device/text-probe/NativeTextProbe.xcodeproj) builds a normal app from [native-text-probe.swift](../scripts/device/text-probe/native-text-probe.swift). It provides disposable controls and exact UTF-8 comparison. It has no XCTest target or text-injection endpoint and is not required to use iPhone-use.

With your own provisionable identifiers and signing configured:

```sh
xcodebuild -project scripts/device/text-probe/NativeTextProbe.xcodeproj -target NativeTextProbe \
  -configuration Debug -sdk iphoneos DEVELOPMENT_TEAM="$TEAM_ID" \
  PRODUCT_BUNDLE_IDENTIFIER="$PROBE_BUNDLE_ID" \
  SYMROOT="$PWD/.local/native-text-probe/products" \
  OBJROOT="$PWD/.local/native-text-probe/intermediates" build
xcrun devicectl device install app --device "$DEVICE_ID" \
  .local/native-text-probe/products/Debug-iphoneos/NativeTextProbe.app
```

Choose a sample using a current screenshot-bound action; the sample button clears/focuses the disposable field without inserting the expected text. Send its corresponding literal sample without an extra newline. Verify complete text, byte/scalar counts and `EXACT UTF-8 MATCH`, rather than only a prefix or a visually similar string. An unsaved Contacts draft can additionally exercise several adjacent ordinary fields; discard it afterwards.

## Text and target matrix

| Scenario | Required observations |
| --- | --- |
| Settings search | Insert, append and clear; check the complete final value and `inputAction` facts after search layout changes. |
| Adjacent ordinary fields | Enter distinct values in the first and second fields; replace the first. Check both fields and an untouched neighbor, including explicit focus and Tab/Return transitions. |
| Custom search field, such as Xiaohongshu | Chinese input, append one distinct suffix, clear. Check the exact value and keyboard state; custom `TextView` exposure must use the same generic path/identity logic. |
| Stale reference | Follow [REG-REF-01](device-regressions.md#reg-ref-01--旧元素引用在输入前拒绝): submit a valid insert request with the old element reference after a new observation. Require `stale_reference`, pre-input rejection and an unchanged field; unrelated validation errors do not pass. |
| Missing AX value | Before clear, nil/unreadable value must reject with `clear_value_unavailable` and no event. An explicit empty string may be a verified no-op. A previously readable field may expose nil after one Delete; verify its actual contents. |
| Explicit primitive completion | Inspect `inputAction.eventAttempted`, `eventAcknowledged` and `verification` separately from `execution` and observation. Focus/clear read failure must retain event acknowledgement; never repeat an event to repair verification. |
| Focus-changing keys | Tab/Shift-Tab move to another field; Return may remove the old field or navigate. Keep the key acknowledgement without querying or refocusing the departed target. Reject subsequent type into an unfocused old target. |
| Text fidelity | Exercise Unicode, combining sequences and supported multiline input. Runner LF requires a text view; ordinary XCTest typing rejects CR/CRLF. |
| Clipboard methods | Check the complete field value and any permission UI. Default keyboard paste needs no `text-finish`. Confirm the staged value remains after disconnect. End touch-paste with `text-finish`. For opt-in preservation, check restoration of owned contents and no restore over a newer copy. |

Use fresh observations between actions. The full AX capture must remain separate from compact presentation: verify a page with more than 200 exposed nodes and inspect a target beyond the initial display budget. Neither hidden nodes nor identical labels establish that a target is actionable. Automated multi-level identity tests cover sibling reordering, replaced/duplicate ancestors, reparenting and second-snapshot changes. The device-free input runtime harness compiles `Runner/LiveSessionTests+Input.swift` directly against test-only platform objects to exercise focus changes, removed elements, nil values and failed events. CLI fault tests check lost replies and separate observation failures. These tests do not certify Apple API behavior; device tests complement them.

There must be no host/Runner replay of an uncertain command. A single XCTest call can still perform internal work or retries controlled by Apple; input-event counters do not prove a universal exactly-once delivery guarantee. Full-path and AX-identity validation also cannot eliminate the final check-to-input race or platform identity reuse. See [AX design](architecture.md#runner-路径定位与完整-ax-采集) and [action outcomes](actions.md#执行结果).

### Historical refactor acceptance (before action protocol 13)

This record describes the previous transactional text implementation, not acceptance of the current explicit-action contract. Use the matrix above for current releases.

Source `931b4b726d47605148f5c5481ba07b11bd5ff0e9` was checked using a rebuilt CLI and newly built, explicitly installed Runner on **iPhone 12 Pro / iOS 27.0.1**. This is a bounded source-build result, not a release-package or all-device certification.

| Check | Recorded result |
| --- | --- |
| Settings: insert, append, clear | All three completed; geometry converged through read-only checks, with no input replay. |
| Contacts unsaved draft: first field, second field, first-field replacement | All three completed; neighboring field content remained correct. |
| Xiaohongshu search: Chinese insert, append, clear | All three completed; suffix appeared once. |
| Reuse of an old reference | Rejected before dispatch; cleared field stayed empty. |
| AX collection | Settings exposed 371 nodes and Contacts 272, beyond the former 200-node limit. |
| Cleanup | Test text cleared, draft discarded and session disconnected. |

These nine transactions showed no wrong-field input or duplicate insertion. Fresh-snapshot and identity behavior also have automated regression coverage; the physical run alone cannot prove absence of every possible stale-cache condition. It did not revalidate native HID, every gesture, all clipboard races, sustained media performance, fresh-Mac signing or other device/OS combinations.

## Media, gestures and failures

For changes to those paths, add an affected-scope matrix rather than treating the text results as sufficient:

- Test screenshot-derived coordinates in portrait and both landscape directions, gestures on disposable controls, and fresh observations after rotation.
- Exercise dynamic content with default guards and explicitly chosen exclusions/overlay targets. A pre-dispatch rejection must preserve input facts; do not weaken guards to make acceptance pass.
- Check preview alone, recording alone and coexistence, then stop each consumer and disconnect. Decode the actual MP4 and inspect frames, orientation, timestamp continuity and cleanup. Rotation may end a segment; a playable file or target frame rate does not prove sustained fresh frames.
- Use [verify-apple-native.swift](../scripts/device/verify-apple-native.swift) for bounded media/lifecycle checks without UI input; run its `--help` for current options. Use a new private output directory. It does not establish text or gesture success.
- [native-contact-fault-host.swift](../scripts/device/native-contact-fault-host.swift) is an explicit developer fault harness. Its self-test is separate from hardware fault injection. Review its mode/help before using it on controlled UI; it is not the production client or an automatic recovery route.

The obsolete XCTest attachment recording experiment is not a supported test path. Its design limitation is retained in [recording](runner-recording.md#为什么不使用-xctest-附件录屏).

## Publish results, keep raw evidence local

A public acceptance summary should identify the exact revision/package, environment, scenarios, outcomes and remaining limitations. Do not paste a chronological terminal diary. Convert reusable cases into sanitized fixtures and regression tests. Store build receipts, screenshots, complete AX trees and session logs in `.local/`; report selected facts without personal content, device IDs, signing data or machine paths. Release-specific evidence belongs with the corresponding release or pull request.


## Native viewer acceptance

Use a disposable screen on a connected iPhone. Check that new interactive Standard and Runner sessions each show one window without activating the viewer, and that reuse keeps its identity. Fully cover it during an action and verify continued frame delivery, fresh screenshot and AX, then uncover it and check the latest picture. Close it manually, reuse the session and confirm it stays closed. Exercise `viewer show` and `viewer hide`, then verify disconnect releases the owned window and warm stream. Check window opt-out separately from prewarm opt-out. Confirm that borrowing an independently started preview leaves it running without opening another viewer.

Also test the opposite order. Promote a warm stream to an independent preview on the same port, verify the old window exits without a stream restart, and confirm the independent page still works after disconnect. Cover the viewer during revocation and verify that revealing it cannot redisplay a retired frame. Cancel during startup and confirm no window appears. With a deliberately suspended test viewer, check that hide reports pending cleanup, show cannot duplicate the child, and disconnect reports the uncertainty while releasing the warm stream. Resume only the test child and confirm exit.

In Runner mode, verify authorization progress still reaches the user with the native window shown, hidden and disabled. On an explicitly authorized setup, confirm verification closes its own window and stream while preserving borrowed media. Test startup cancellation and optional media failure without retrying Runner launch. Confirm a separate explicit `connect --progress --preview` remains independent after disconnect and stop only the test-owned preview.

## Stable preview reconnect acceptance

Device-free regression tests cover persisted device capabilities, lease ownership/expiry, daemon restart without source restoration, HTTP read-only/Host/Origin boundaries, explicit service stop, CLI revocation, delayed responses after replacement/revocation, and actual generation-header parsing. Browser tests suspend image decoding across generation changes, verify old candidates are discarded, clear pixels on disconnect/revocation, and reset frame/gesture cursors. These tests do not establish physical-device performance.

On 2026-10-24 the development CLI with the generation-header fix was validated on a USB-connected iPhone 12 Pro (iOS 27.0.1) in Runner mode using the existing signed Runner; Runner source/protocol was unchanged. The original browser tab was migrated once from a legacy URL to a stable device URL. Without further navigation or reload, it displayed live video, cleared its image on disconnect, and resumed live video after a new device session. Tab identity and URL remained identical; session and source generation changed. The decoded browser image was checked visually and via its DOM dimensions. Owned device sessions were disconnected with acknowledged Runner/media/tunnel cleanup. This is reconnect acceptance, not a new sustained-fps or recording acceptance claim. Private receipts and binary hashes remain under `.local/`.

## Standard AX automation ownership

Default native checks include a multi-process fixture linked against the current Core objects. It uses real device-control locks and the production helper-spawn path, but writes only a temporary fake preference. It kills the owner before helper validation, during a pending write and after the fake write but before its reply; both standard and Runner admission must remain blocked until the helper exits. It also kills both host and helper while a related notification subprocess is pending; that subprocess must retain ownership. Other cases check timeout, missing/closed inherited descriptors, lost replies and ordered pending-state recovery. These tests never launch Runner or contact a phone, and do not establish device-side behavior after a host power loss or an interrupted remote request.
