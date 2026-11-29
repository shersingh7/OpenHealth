# Install OpenHealth on iPhone (Personal Team)

This is the supported path for a **free Apple ID / Personal Team**. It is not a permanent unsigned installation workaround. Paid Apple Developer Program membership is **not** required for HealthKit personal testing or for installing onto a device running iOS beta, but it **is** required for the app-managed iCloud container used by the full `OpenHealth` scheme.

## What you need

- A Mac with **full Xcode** (not Command Line Tools only). A device on an iOS beta may require a matching Xcode beta.
- An Apple ID signed into Xcode.
- An iPhone or iPad running iOS/iPadOS 17+ with Developer Mode enabled.
- The `OpenHealthPersonal` shared scheme in this repository.

## Apple capability evidence (free vs paid)

Cited:

- [About your developer account](https://developer.apple.com/help/account/basics/about-your-developer-account/)
- [Supported capabilities (iOS)](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

The capability table uses figure `alt=yes` (plain-text extraction drops checkmarks). Verified from that table:

| Capability | Free Personal Team | Paid Apple Developer Program |
|------------|--------------------|------------------------------|
| HealthKit | yes | yes |
| Background Modes | yes | yes |
| iCloud documents | blank (not available) | yes |
| CloudKit | blank (not available) | yes |
| iCloud key-value | blank (not available) | yes |

Do **not** remove HealthKit from the personal entitlements. HealthKit is allowed on a free team; iCloud containers are not.

## Steps

1. Install a compatible full Xcode (match device OS: beta OS → beta Xcode).
2. Sign into Xcode with your Apple ID (**Xcode → Settings → Accounts**).
3. Open `OpenHealth.xcodeproj`.
4. Select the **OpenHealthPersonal** shared scheme.
5. Under Signing & Capabilities, choose your **Personal Team**.
6. If Xcode reports a bundle-ID collision on this team, change `PRODUCT_BUNDLE_IDENTIFIER` **locally** (do not commit a personal unique ID). Full and personal variants share `com.shersingh7.openhealth` in the shared project unless a signing requirement forces a user-local unique identifier.
7. Enable **Developer Mode** on the device (Settings → Privacy & Security).
8. Connect the device, trust the computer, and Run.
9. On first launch, tap the in-app control to request selected Health permissions. Apple never tells the app whether **read** access was granted.
10. Export a **short** interval (for example Last 24 Hours) as JSON or CSV. Use **Share → Save to Files**. Save to Files can target iCloud Drive **manually**; that is not the app-managed iCloud container.

REST uploads are optional and should only target a deliberate test endpoint you control, using synthetic data.

## Seven-day expiry and the three-app limit

Personal Team provisioning profiles expire **approximately seven days after issuance**. Re-run from Xcode to renew. The app does not show a fabricated countdown.

Free teams are limited to **three installed apps per device**. Prefer renewing by running again from Xcode. **Avoid deleting the app as a routine renewal step** — deletion can destroy local automations, history, and export files.

## What the Personal Team build can and cannot do

- **Can:** HealthKit reads the user allows, Local Files, REST, Share → Save to Files (including choosing iCloud Drive in the Files UI), best-effort background refresh.
- **Cannot:** automatic app-managed iCloud Drive via `iCloud.com.shersingh7.openhealth`. Existing iCloud destinations are left intact and are **not** silently converted to Local Files; executing them reports a capability error and does not fetch or upload for that destination alone.

The full `OpenHealth` scheme (Debug/Release) keeps the iCloud container entitlements for paid-team installs.
