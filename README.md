<img src="Apple%20Intelligence%20Removal%20Icon.png" alt="Apple Intelligence Removal" width="128">

# Jamf Apple Intelligence Asset Removal
![platform][platform-jamf-shield] ![language][language-zshell-shield] ![language][language-objc-shield] ![api][api-uaf-shield]

macOS script run via Jamf to report on, remove, and block re-download of the on-device **Apple Intelligence** model sets, using Apple's own asset service so **SIP stays on** and no files under `/System` are touched directly.

The repository contains the following files:

## File Comparison

| File | Purpose | Deployed by Jamf | Edited Directly |
|------|---------|------------------|-----------------|
| [Apple Intelligence Asset Removal](./Apple%20Intelligence%20Asset%20Removal.zsh) | Main script: reports size, blocks downloads, removes models | ✅ (after adding the helper) | ✅ |
| [UAFReset.m](./UAFReset.m) | Source code for the removal helper | ❌ | ✅ |
| [UAFReset.b64](./UAFReset.b64) | (Apple silicon), base64 encoded | ❌ (embedded) | ❌ |

> **Only the `.zsh` script is uploaded to Jamf.** The repo copy has a placeholder where the helper goes; paste the contents of `UAFReset.b64` in its place before uploading. `UAFReset.m` and `UAFReset.b64` are kept in the repo so the helper can be reviewed and rebuilt.

## Table of Contents

- [Common Goals](#common-goals)
- [Model Sets](#model-sets)
- [Script Overview](#script-overview)
  - [Apple Intelligence Asset Removal](#apple-intelligence-asset-removal)
  - [Jamf Parameters](#jamf-parameters)
  - [Exit Results](#exit-results)
- [Helper Overview](#helper-overview)
  - [UAFReset.m](#uafresetm)
  - [UAFReset.b64](#uafresetb64)
  - [Why a Compiled Helper](#why-a-compiled-helper)
  - [Rebuilding the Helper](#rebuilding-the-helper)
- [Dependencies](#dependencies)
- [Known Issues](#known-issues)
- [Notes for Developers](#notes-for-developers)

---

## Common Goals

- Report how much disk space the Apple Intelligence models are using
- Remove the models through Apple's asset service (supported path, SIP stays on)
- Block the models from downloading again
- Leave Siri, dictation, translation, and other non-Apple Intelligence assets alone (managed by Jamf)
- Stay a **single, self-contained script** (no packages, no Xcode Command Line Tools)

---

## Model Sets

The script only targets these five model sets. The asset service resets them by **set name**, and the script measures them by **asset type**.

| Set Name | Asset Type | Feature |
|----------|------------|---------|
| `com.apple.modelcatalog` | `com.apple.MobileAsset.UAF.FM.GenerativeModels` | Foundation models (the bulk of the size) |
| `com.apple.MobileAsset.UAF.FM.Visual` | `com.apple.MobileAsset.UAF.FM.Visual` | Image generation / Genmoji |
| `com.apple.MobileAsset.UAF.FM.CodeLM` | `com.apple.MobileAsset.UAF.FM.CodeLM` | Xcode code models |
| `com.apple.MobileAsset.UAF.Photos.MagicCleanup` | `com.apple.MobileAsset.UAF.Photos.MagicCleanup` | Photos Clean Up |
| `com.apple.MobileAsset.UAF.Photos.SpatialPhotosRelive` | `com.apple.MobileAsset.UAF.Photos.SpatialPhotosRelive` | Spatial Photos |

The list lives in the `model_sets` array in **Global Variables**. Folders live under `/System/Library/AssetsV2/` using the asset type with underscores (e.g. `com_apple_MobileAsset_UAF_FM_GenerativeModels`).

Other `UAF` assets (Siri TTS, Siri Understanding, speech recognition, linguistic data, translation, `FM.Overrides`) are **intentionally not touched**.

---

## Script Overview

### Apple Intelligence Asset Removal
Main script, run as root via a Jamf policy.

**Key Features:**
- Reads model size from Apple's asset inventory
- Report-only mode via Jamf Parameter 4
- Removal runs as the logged-in user through an embedded, compiled helper
- Verifies by measuring again and exits non-zero if anything is left
- Logs every step with `logMe` to the Jamf policy log and to `~/Library/Logs/ORG/` (or `/Library/Logs/ORG/` when no one is logged in)

**Core Functions:**
- `getModelSizeKB` - asks `UAFAssetSetManager` (via JXA) for size of present model sets in KB
- `formatSize` - converts KB to a GB string
- `blockDownloads` - writes a `DownloadServerBaseURLOverride-<assetType>` key per model pointing at a closed local port
- `purgeCache` - runs `mobileassetd purgeall` and `cache-clear` (see [Known Issues](#known-issues))
- `resetModelSet` - runs the helper as the logged-in user
- `removeAssets` - finds the logged-in user, extracts the helper, resets each set, then deletes the helper
- `restartDaemons` - restarts `mobileassetd` and `triald` so settings reload
- `extractHelper` - extracts helper to `/private/tmp/UAFReset_<pid>` and makes it executable
- `logSuccess` / `logWarn` / `logError` - log a line with a ✅ / ⚠️ / ❌ prefix
- `exitScript` - logs the closing Complete/Failed banner and exits with the given code

**Flow:**
1. Root check
2. Measure current size (fail if the inventory can't be read)
3. If report-only, stop here
4. Block downloads
5. If models are present: clear cache and remove model sets
6. Restart asset daemons
7. Measure new size and report

### Jamf Parameters

| Parameter | Variable | Value | Effect |
|-----------|----------|-------|--------|
| 4 | `report_only` | `true` | Prints current model size. No changes are made. |

Parameter 4 is case-sensitive; only lowercase `true` triggers report-only mode.

### Exit Results

Every exit (except report-only) logs a result line, then `exitScript` logs the closing banner.

| Result Line | Closing Banner | Exit Code | Meaning |
|-------------|----------------|-----------|---------|
| *(none, size only)* | *(none)* | 0 | Report-only mode |
| Apple Intelligence assets not found. | ✅ Apple Intelligence Asset Removal Complete | 0 | Nothing was present before or after |
| ✅ Apple Intelligence assets removed. | ✅ Apple Intelligence Asset Removal Complete | 0 | Models were present and are now 0 |
| ⚠️ X GB of assets still present. | ❌ Apple Intelligence Asset Removal Failed (1) | 1 | Models remain after removal |
| ❌ Could not read model size: *(error)* | ❌ Apple Intelligence Asset Removal Failed (1) | 1 | Asset inventory could not be read |
| ❌ Script must run as root. | ❌ Apple Intelligence Asset Removal Failed (1) | 1 | Not run as root |

---

## Helper Overview

### UAFReset.m
Small Objective-C command line tool that asks Apple's asset service to reset model sets.

**Usage:**
```zsh
UAFReset <asset set> [asset set ...]
```

**Behavior:**
- Loads `UnifiedAssetFramework.framework`
- Connects to the `com.apple.siri.uaf.subscription.service` XPC service
- Sends the `ResetAssetSets` operation for each set, one at a time
- Waits up to 120 seconds per set
- Prints `<set>: ok` or `<set>: <domain> <code>: <description>` per set
- Exits `0` if all succeeded, `1` if any failed, `2` on bad usage

**Must run as the logged-in user.** Runs in the user's session, so the script launches it with `launchctl asuser`. If no user is logged in, removal is skipped.

### UAFReset.b64
The compiled `UAFReset` binary (arm64, ad-hoc signed by the linker), base64 encoded. This is what replaces the `PASTE_UAFReset.b64_CONTENTS_HERE` placeholder between the `B64` heredoc markers in `extractHelper` before deploying.

Kept separate so the script in the repo stays readable.

### Why a Compiled Helper
The reset call requires an Objective-C completion block with a typed `NSError` argument:

| Approach | Result |
|----------|--------|
| `rm -rf` on `/System/Library/AssetsV2` | Blocked by SIP |
| `du` on the asset folders | `Operation not permitted` |
| `mobileassetd purgeall` / `cache-clear` | Fails on macOS 27 |
| JXA (`osascript -l JavaScript`) | Sends an untyped block; `mobileassetd` crashes and returns `NSCocoaErrorDomain 4097` |
| AppleScriptObjC | No block support |
| Python | Not available without Command Line Tools |
| Compiled helper | ✅ Works |

Compiling on target Mac computers isn't an option because it requires Xcode Command Line Tools installed. So the helper is compiled once and embedded in the script.

### Rebuilding the Helper
Only needed if `UAFReset.m` changes or Apple changes the service.

1. **Install Command Line Tools on an admin Mac computer:**
   ```zsh
   xcode-select --install
   ```
2. **Compile:**
   ```zsh
   clang -fobjc-arc -framework Foundation -arch arm64 -o UAFReset UAFReset.m
   ```
3. **Test as a normal user (no sudo) on a Mac computer with models present:**
   ```zsh
   ./UAFReset com.apple.MobileAsset.UAF.FM.Visual
   ```
   Expect `com.apple.MobileAsset.UAF.FM.Visual: ok`.
4. **Encode:**
   ```zsh
   base64 -b 76 -i UAFReset -o UAFReset.b64
   ```
5. **Update the repo:** commit the new `UAFReset.b64`, then paste it over the placeholder in a copy of the script for deployment

---

## Dependencies

- macOS 27 on **Apple silicon** (Apple Intelligence doesn't run on Intel, so the helper is arm64 only)
- Designed to run via **Jamf**
- Requires root privileges (satisfied by running via Jamf)
- A logged-in user for the removal step (size reporting and download blocking work without one)

---

## Known Issues

- **`com.apple.modelcatalog` may report `com.apple.UnifiedAssetFramework -1`** even though the models are removed and the size drops to 0. Treated as harmless as long as the final size is 0.
- **`mobileassetd purgeall` and `cache-clear` fail on macOS 27** and log two warnings each run. They're left in but don't remove anything.
- **Download block persistence is still being verified.** The overrides are written with `defaults write`, which isn't enforced like a configuration profile. We can maybe move the same `DownloadServerBaseURLOverride-<assetType>` keys into a Jamf configuration profile for `com.apple.MobileAsset`.

---

## Notes for Developers

- Built on the macOS Script Template (Global Variables, Functions, Do The Thing, Exit)
- Size is read from the asset inventory, not the file system; the inventory is the only reliable source with SIP enabled
- Model sets are only removed if their folder exists under `/System/Library/AssetsV2/`
- The helper is written to `/private/tmp/UAFReset_<pid>`, run, and deleted in the same run
- Adding or removing a model set only requires editing the `model_sets` array; size, blocking, and removal all read from it
- `UnifiedAssetFramework` and its XPC service are undocumented and can change in any macOS update. Re-test after each major or point release.

[platform-jamf-shield]: https://img.shields.io/badge/platform-Jamf-blue
[language-zshell-shield]: https://img.shields.io/badge/language-zshell-green
[language-objc-shield]: https://img.shields.io/badge/language-Objective--C-green
[api-uaf-shield]: https://img.shields.io/badge/api-UnifiedAssetFramework-purple
