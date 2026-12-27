# Contributing to Inky

For a bug, include the build number, iOS version, provider, approval mode and a short reproduction using harmless content. For a feature, explain the task someone should be able to complete and how to tell it worked.

**Found a security issue?** Follow the [private reporting guidance](docs/SECURITY.md#report-a-vulnerability). Keep credentials and personal data out of issues, patches and screenshots.

## Develop and test

Follow the [build guide](docs/BUILD.md) for the signed iPhone app. Run the Swift package tests from the repository root.

```sh
swift test --jobs 2 --no-parallel
git diff --check
```

On macOS, choose the additional checks closest to the change.

| Area | Checks |
| --- | --- |
| Screen capture and recovery | `bash Scripts/test-live-png.sh`, `bash Scripts/test-renderer.sh`, `bash Scripts/test-sharing-attempt.sh` |
| Input and feedback | `bash Scripts/test-live.sh`, `bash Scripts/test-diagnostics.sh` |
| Pairing and connectivity | `bash Scripts/test-local-pairing.sh`, `bash Scripts/test-vpn-continuity.sh` |

For native patches, verify the affected dependency pins in `dependencies.json`. Preserve the separation between model decisions and input delivery. Bind actions to a fresh screen, respect cancellation and never replay a gesture when its delivery is uncertain.

## Before opening a pull request

- Include the reason for the change, the commands you ran and any remaining gaps.
- For phone control, start with a read-only task on a safe screen. Try a second request after a minute of idle time. Verify that Stop ends the session.
- Distinguish a simulated test, a transport acknowledgment and a result verified on the device. A successful tap does not establish that the requested task finished.
- For permission changes, switch providers and reopen Inky. Check that each provider retains only its own grant.

Original contributions are licensed under [Apache 2.0](LICENSE). Preserve [upstream attribution](SOURCES.md), [NOTICE](NOTICE) and [third-party notices](THIRD_PARTY_NOTICES.md).
