# Endpoint Security developer lab

`LightningExecLab` is an experimental, foreground-only macOS 14+ host. The desktop app, menu bar helper, CLI, release packages and benchmarks exclude it. No installer, daemon, signed host or block list ships with McClean. **Live authorization and its performance remain untested.**

## Build and test without privileges

From the repository root on a Mac with Xcode command line tools, run

```sh
make -C endpoint check
```

This builds `build/endpoint/LightningExecLab.app`, validates its property list and runs [synthetic tests](../endpoint/test_policy.c) against the [policy engine](../endpoint/policy.c). The test binary links only to libSystem. It checks arguments, rule validation, precise identity matching, platform and Endpoint Security exclusions, observation mode and deadline handling. The command never launches the host, subscribes to events or changes permissions. Use `make -C endpoint host` for a build alone. Neither target provisions the host or requests privileges.

## Modes and privacy

| Invocation in an approved lab | Subscription | Effect |
| --- | --- | --- |
| No arguments or `--observe` | `NOTIFY_EXEC` | Count execution notifications and reviewed matches. No authorization requests. |
| `--enforce` | `AUTH_EXEC` | Require at least one reviewed block entry. Attempt to deny only exact matches with sufficient time remaining. |
| Any other arguments | None | Exit with an error. |

The [host](../endpoint/host.c) requires a foreground terminal, real and effective root IDs and a valid Apple-anchored code signature with [Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime), the Endpoint Security entitlement and debugging disabled. Apple separately enforces provisioning and user consent. A startup error exits without retrying or installing anything.

Control-T prints aggregate event, allow-match, block-match, successful deny-response and response-error counts to standard error. Control-C stops the client and prints a final report. A hangup, termination request or Control-Z also stops the host. There is no event log, networking, polling or capture of paths, process names, arguments, users or file contents. Counts represent messages delivered to this client. A successful response does not prove what ultimately ran.

## Reviewed policy

The [reviewed rule table](../endpoint/reviewed.h) starts empty. In a private build, add one row per independently verified executable identity below the sentinel. Use `{ MC_ALLOW, "<40 hex digits>" },` for an explicit allow and `{ MC_BLOCK, "<40 hex digits>" },` for a reviewed block. Replace placeholders with exact [code directory hashes](https://developer.apple.com/documentation/endpointsecurity/es_process_t/cdhash). Make each decision specific to a reviewed version and architecture. Keep the provenance and reviewer’s decision outside the public repo. Never promote a scanner warning to a rule automatically.

The policy is compiled into the signed executable. There is no runtime policy file, feed, environment override or IPC. Any change requires a rebuild, tests and a new signature. The maximum is 64 rules combined. Invalid actions, wildcard or malformed identities, all-zero identities, duplicates and conflicting rules reject the whole policy before subscription. The default table permits observation only.

The [client](../endpoint/client.c) checks the [target executable](https://developer.apple.com/documentation/endpointsecurity/es_event_exec_t/target). Apple platform binaries, Endpoint Security clients, unavailable identities, explicit allows and unmatched identities receive an allow response. An explicit allow only affects this client. Other macOS protections remain in force. When five milliseconds or less remain before the [event deadline](https://developer.apple.com/documentation/endpointsecurity/es_message_t/deadline), the client attempts an immediate allow. Missed deadlines and response errors remain possible. The callback performs a bounded in-memory lookup with no file access, network work, logging or dynamic allocation. [Responses are uncached](https://developer.apple.com/documentation/endpointsecurity/es_respond_auth_result%28_%3A_%3A_%3A_%3A%29).

This policy cannot detect new threats, inspect interpreted script contents or monitor malicious documents. Different builds and architecture slices can have different identities. Stopping the host ends its coverage.

## Signing and verification for an authorized lab

1. Request [Endpoint Security approval](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.endpoint-security.client) from Apple for the intended team and signing method. Register a dedicated macOS App ID. After approval, enable the [managed capability](https://developer.apple.com/help/account/reference/provisioning-with-managed-capabilities/) for that ID. Generate a matching provisioning profile and check its allowed entitlements, certificate, team and expiry.
2. Build and test the exact reviewed policy. In a private copy of the built bundle, replace the placeholder `CFBundleIdentifier` in `Contents/Info.plist` with the approved ID. Embed the matching profile at `Contents/embedded.provisionprofile`. Apple documents this [app bundle layout for restricted entitlements](https://developer.apple.com/documentation/xcode/signing-a-daemon-with-a-restricted-entitlement).
3. Follow Apple’s [macOS signing procedure](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac) with the approved certificate and release entitlements. Include the profile-authorized application and team identifiers and `com.apple.developer.endpoint-security.client` set to true. Require Hardened Runtime, omit debugging and runtime exceptions, and keep signing material outside the repository. Never sign with an unrelated profile.
4. Set `LAB_APP` to the private signed bundle’s absolute path. Verify its signature, identity, runtime flags, entitlements and embedded profile locally before considering a live trial.

```sh
codesign --verify --strict --verbose=2 "$LAB_APP"
codesign --display --verbose=4 "$LAB_APP"
codesign --display --entitlements - "$LAB_APP"
security cms -D -i "$LAB_APP/Contents/embedded.provisionprofile" | plutil -p -
```

Compare the displayed identifiers and authorizations against the approved profile. Keep this output private. A valid signature alone cannot confirm Endpoint Security access.

5. A live trial requires separate user approval for [Full Disk Access](https://developer.apple.com/documentation/endpointsecurity/es_new_client%28_%3A_%3A%29) and an authorized [privileged host](https://developer.apple.com/documentation/endpointsecurity/es_new_client_result_err_not_privileged). On a dedicated lab Mac, an authorized operator would launch the verified bundle’s `Contents/MacOS/LightningExecLab` in a foreground terminal, starting with observation. Use only harmless fixtures and retain an independent way to stop the host. Review counters, deadline behavior, stop and recovery before any enforcement trial. No part of the normal app enables this host.
