# mbcc

A native macOS menu bar utility for Apple silicon MacBooks. Set the macOS charge limit, start or cancel a one-time charge to 100%, and see estimated power use.

## Download and install

1. Open the [latest GitHub release](https://github.com/Ezhkin-Kot/mbcc/releases/latest) and download **`mbcc-macos-arm64.zip`** from **Assets** (not the source code ZIP). The link becomes available once the first release is published.
2. Unzip the archive, move **mbcc.app** to **Applications**, and open it. Look for the battery icon in the menu bar; there is no Dock icon.
3. The release build is ad-hoc signed and not notarized. If macOS blocks the first launch because it cannot verify the developer, and you trust the download, follow [Apple’s Open Anyway instructions](https://support.apple.com/en-us/102445) in **System Settings → Privacy & Security**. Do not bypass a damaged-app or malware warning.

To check that your download matches the uploaded asset, download `mbcc-macos-arm64.zip.sha256` into the same folder and run `shasum -a 256 -c mbcc-macos-arm64.zip.sha256` from that folder.

**Compatibility:** The release is arm64. The bundle’s minimum is macOS 14, but only macOS 27.3 has been tested. Charge controls require macOS 27 or later and a compatible Apple silicon MacBook. If the required system interface is unavailable, use Battery Settings; mbcc can still display battery information.

## Charging and power readings

- **Charge limit:** Choose one of the limits reported by macOS, typically 80%, 85%, 90%, 95%, or 100%.
- **Top Up** requests a temporary 100% target. **Cancel** restores the configured limit. macOS manages both operations; changes to actual charging can take time. mbcc confirms the policy and temporarily shows the expected charging state while checking the hardware status.
- **Adapter input** estimates power entering the Mac, not power drawn at the wall. **Adapter rating** is the power reported for the connected adapter, not live draw.
- **System load** is an estimate. On battery power, mbcc estimates it from battery discharge. **Battery flow** is estimated from voltage and signed current. Unavailable readings appear as `—`.

Battery status uses public IOKit notifications. Live power estimates depend on undocumented I/O Registry fields. Charge controls use Apple’s private PowerUI framework and may stop working after a macOS update. mbcc does not install a privileged helper or require `sudo`.

## Build from source

Install the macOS Command Line Tools for Xcode with `xcode-select --install`. Building requires Swift 6 and a macOS 26 or newer SDK for the Liquid Glass APIs; this is separate from the deployment target. Full Xcode and third-party Swift packages are not required. Tested with Swift 6.4.4 and the macOS 27.3 SDK.

```sh
sh build-app.sh
open dist/mbcc.app
```

For a one-off JSON snapshot of battery and power readings:

```sh
dist/mbcc.app/Contents/MacOS/mbcc --snapshot
```

Run the battery and power calculation checks with `sh test.sh`. The checks use synthetic readings and do not change charging settings.

To build and verify the release ZIP and SHA-256 file on an Apple silicon Mac:

```sh
sh package-release.sh
```

The script puts both assets in `dist/`; it does not create a tag or publish a release.
