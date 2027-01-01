[中文](README.md) | **English**

“Configuration and Updates…” offers optional system iCloud sync and export/import for the message-tip variant and automatic repatch preference. WeChat paths, this Mac's patch history, login items and permissions stay local; restoring settings does not authorize patching WeChat on a new Mac. “Check for Updates…” checks this edition's release channel on demand.

<p align="center"><img src="icon/AppIcon.png" width="128" height="128" alt="WeChatUnrevoke icon"></p>
<h1 align="center">WeChatUnrevoke</h1>
<p align="center"><strong>Keep the message. Even after recall.</strong><br>A native SwiftUI app to check, apply and restore WeChat anti-recall patches on Mac.</p>
<p align="center"><a href="https://unrevoke.tianli.cyou/">Product website · Direct download</a> · <a href="#get-started">Get started</a> · <a href="https://github.com/zengtianli/WeChatUnrevoke/issues">Report an issue</a> · <a href="README.md">中文</a></p>
<p align="center">macOS 13+ · Apple Silicon + Intel · Free and open source · AGPL-3.0</p>
<p align="center"><img src="docs/media/demo-en.gif" width="800" alt="WeChatUnrevoke demo: check the installed WeChat build, enable anti-recall, protection active"></p>

<p align="center"><img src="docs/screenshots/main-en.png" width="620" alt="Actual WeChatUnrevoke interface"></p>
<p align="center"><sub>Actual app screenshot using a WeChat build 269627 test copy, with anti-recall and update blocking active. Compatibility with other builds varies.</sub></p>

## Leave the commands to the engine

For feedback and patch release notes, include WeChat's full version, build and installation channel; identify original installers by SHA256. See [WeChat versions and installer checksums](docs/wechat-versions.md#english) for the fields and read-only helper.

**[Visit the product website](https://unrevoke.tianli.cyou/)** for direct downloads, illustrated installation instructions and playable tutorials. No GitHub account is needed to download or use the app. The website and video captions are in Chinese; English instructions follow below.

Real recordings: [Enable anti-recall](https://unrevoke.tianli.cyou/media/enable.mp4) · [Check and restore](https://unrevoke.tianli.cyou/media/restore.mp4) · [Complete tutorial](https://unrevoke.tianli.cyou/media/tutorial.mp4). Recorded with v1.0.4 and a WeChat build 269627 test copy. Independent scenes and shortened waits are labeled. See [recording notes](docs/demo/README.md).

The repository guide uses the main window from a local v1.0.20 build. Three simulated states show how to recognize an unprotected installation, full protection and anti-recall alone. The website labels the version of its deployed guide. [Repository video](docs/demo/current-guide.mp4) · [Website video](https://unrevoke.tianli.cyou/media/current-guide.mp4)

WeChatUnrevoke reads your WeChat build and lets you manage patches through a native interface. The embedded [WeChatTweak engine](https://github.com/zengtianli/WeChatTweak) performs the work and determines protection status.

| What you need | What the app provides |
|---|---|
| Preserve recalled messages | Keep notice mode retains messages and notices in private chats. Group chats preserve messages without notices. Silent mode suppresses notices. |
| Understand protection | Separate anti-recall, update-blocking and entitlement details. |
| Recover after updates | Enable automatic reapplication and keep WeChatUnrevoke around: with its main window open, or, from 1.0.20, in the menu bar (Settings) with the window closed. It requires a prior successful patch, WeChat to be quit, and no password. When shown in the Dock only, checks and reminders stop when the window closes. |
| Builds whose updater cannot be blocked | Anti-recall and the update block run independently: anti-recall is still applied, and the reason the update block is missing is shown. |
| Sign in to a second account | From v1.0.17: Second WeChat makes a copy (`~/Applications/WeChat2.app`) with its own login and chat history and no extra disk use; after a WeChat update, click Update the copy. |
| Restore or troubleshoot | Restore patch bytes or copy diagnostics with retained engine output and write errors. |

**No activation codes, no need to disable SIP, no kernel extension or persistent root helper.** Native SwiftUI with an embedded Swift CLI; no Python runtime. Patch configuration can update online; engine and interface changes still require app updates.

Historical measurements: the figures below describe v1.0.19 (233), not the current public v1.0.20; its memory, CPU, launch speed and installed footprint are not yet measured. They use an LSUIElement copy of this Mac's installed GUI with read-only WeChat checks and offscreen rendering, and describe that installed GUI only; the table's download size comes separately from the official v1.0.19 Release ZIP, and their installed sizes must not be conflated. The version, device and date appear under the table, with original measurements in `perf/lightweight.json`. The download page also reads unpacked file sizes from the SHA256-verified current release ZIP.

<!-- lightweight:start -->
## Resource use

| Download | Idle memory | Idle CPU | Speed |
|---|---|---|---|
| **4.5 MB** (installed 6.6 MB) | **32.5 MB** | **0%** | **392 ms** |

Native SwiftUI with no Python runtime. Reading and patching WeChat is handed to the bundled Swift command-line engine. While the window is open (from 1.0.20, also while the menu bar icon is there), it compares a file fingerprint of 5 paths in the WeChat bundle once a minute (under a millisecond) and starts the engine only when WeChat was updated, patched or restored, plus a full check every 30 minutes as a backstop; in the Dock-only mode, checks stop when the window closes. No resident background service. Release builds are stripped of debug symbols.

<sub>v1.0.19 (233) · Mac18,5 / Apple M6 / macOS 27.4 · An LSUIElement copy of the current installed GUI; read-only WeChat checks and offscreen rendering, with no network, patching or preference writes. · measured 2026-12-29. Measured on the listed version and device; the current version and measurement scope are described on this page. Memory uses phys_footprint; CPU is CPU time ÷ wall time over a 60-second sampling window; sizes in decimal MB. Raw data: [perf/lightweight.json](perf/lightweight.json).</sub>
<!-- lightweight:end -->

## Get started

1. Download `WeChatUnrevoke-<version>.zip` from the **[latest release](https://github.com/zengtianli/WeChatUnrevoke/releases/latest)** and move **WeChatUnrevoke.app** into Applications. Quit the old version first. When upgrading from Unrevoke, move the old app to Trash to avoid duplicate launchers. Preferences and bundle ID remain unchanged.
2. Quit WeChat, open WeChatUnrevoke, select **Keep notice**, then enable anti-recall. Enter your administrator password if macOS requests it and wait for signing to finish. Press `⌘R` to refresh.
3. Expand **Details** and check that anti-recall is active and entitlements are intact. Open WeChat and verify with a real recalled message. Check again after WeChat updates.

Or use Homebrew:

```bash
brew install --cask zengtianli/tap/wechat-unrevoke
# Upgrade: brew update && brew upgrade --cask zengtianli/tap/wechat-unrevoke
```

Releases are ad-hoc signed, **without Apple Developer ID signing or notarization**. After confirming the download comes from this repository, remove its quarantine attribute if macOS blocks it:

```bash
xattr -dr com.apple.quarantine /Applications/WeChatUnrevoke.app
```

Anti-recall and the update block are independent: if one cannot be applied, the other still is. The App Store updates its edition directly, and some other builds use updaters the app cannot block yet. The status reads **Anti-recall is on** and shows the reason below it. For the App Store edition, you can turn off automatic updates in the App Store settings. After WeChat updates, open WeChatUnrevoke to check the patch, or keep its main window open (from 1.0.20, or its menu bar icon) with automatic reapplication and notifications enabled so the app can remind you.

If you see **`You don’t have permission to save ... wechat.dylib`**, `Permission denied`, or `Operation not permitted`, the file write was denied, even if the log already says `Matched config: build 269631`. In **System Settings → Privacy & Security → App Management**, allow **WeChatUnrevoke** to modify other apps. Use `+` to add the `WeChatUnrevoke.app` you are running if it is missing. Quit and reopen WeChatUnrevoke, then retry. **Grant it again after every WeChatUnrevoke update**: the app is ad-hoc signed, so macOS ties this permission to the exact version that was granted. After an update the switch may still look enabled while writes are refused; select WeChatUnrevoke, remove it with `−`, then add the current copy with `+`. CLI users should authorize the terminal application that launches the command.

**Still refused with the App Store edition of WeChat** ([#16](https://github.com/zengtianli/WeChatUnrevoke/issues/16)): its files belong to the system administrator, and up to 1.0.19 they could only be changed with administrator rights, which macOS usually blocks. From 1.0.20 the app prepares a patched copy of WeChat and swaps it in, without an administrator password; the original is kept beside it and Restore WeChat puts it back. Allow App Management if macOS asks. So far this has been tested only on copies set up like the App Store edition. If it is still refused after updating, use the [website edition](https://mac.weixin.qq.com/) instead: back up important chats, quit WeChat, move WeChat from Applications to the Trash, install the website edition, then enable anti-recall.

An administrator password does not replace App Management permission; [Apple describes this setting](https://support.apple.com/guide/mac-help/change-privacy-security-settings-on-mac-mchl211c911f/mac) as allowing changes to other apps. The same error can also result from file ownership, ACLs, or locked files. If authorization does not resolve it, include the full diagnostic report for further investigation. From v1.0.5, the app shows these steps, preserves the original log, and pauses background write retries for the current run after a permission denial until you retry manually or restart the app. Every failed write still ends with a check of the actual patch state.

For problems, copy diagnostics into an [issue](https://github.com/zengtianli/WeChatUnrevoke/issues), including app version, last engine log and last write error. Remove personal paths you do not want to publish.

## Requirements and limits

- **macOS 13+, Apple Silicon or Intel.** From v1.0.12 the minimum system is macOS 13 (v1.0.11 and earlier required macOS 15). Deployment and link checks for both architectures are not physical macOS 13 or native Intel validation; behaviour on those machines rests on user reports. Patch coverage depends on the WeChat build and architecture. A universal app does not imply every WeChat build has patches for both architectures.
- Compatibility work targets the latest stable release from WeChat's official website. Supported builds come from the [patch configuration](https://github.com/zengtianli/WeChatTweak/blob/master/config.json). If an older build is missing, update to the official stable build listed in the [support table](https://github.com/zengtianli/WeChatTweak#支持的版本); the App Store may distribute a different build. Reapply the patch after updating WeChat. Quit and reopen WeChatUnrevoke while online to refresh its patch configuration. Unsupported builds are reported explicitly.
- Group chats preserve messages without recall notices. Private-chat notices may not appear immediately next to the original message.
- Anti-recall-only mode leaves automatic updates enabled. Updates can remove patches.
- The second WeChat is a copy without the App Sandbox. A copy only lasts when its built-in updater can be blocked, so a direct-download WeChat has to be a supported version. The copy asks once for Screen Recording, Microphone and Camera on first use. Removing it moves only the app to the Trash; chat history stays in `~/Library/Containers/com.tencent.xinWeChat2`. Verified side by side with the first WeChat on 4.1.15.22 (direct download, Apple Silicon, SIP disabled); SIP-enabled Macs still need feedback. Whether signing in to several accounts is acceptable under WeChat's rules is your call.
- This is an unofficial tool, unaffiliated with Tencent. It modifies your local WeChat client; understand and accept the associated risks. It does not read or upload chat content. Configuration updates connect to GitHub; help links open the project website.

## Open source, feedback and sharing

Maintained by [zengtianli](https://github.com/zengtianli). If the app helps you, **star this repository** or share the [download page](https://github.com/zengtianli/WeChatUnrevoke/releases/latest). Reproducible reports, compatibility fixes and documentation contributions are welcome.

Use the [press kit](docs/press-kit.md) for the canonical name, icon, bilingual descriptions, real screenshots and download link. Screenshots demonstrate the interface, not compatibility with every WeChat build.

## Build from source

```bash
git clone https://github.com/zengtianli/WeChatTweak
git clone https://github.com/zengtianli/WeChatUnrevoke
cd WeChatUnrevoke
ENGINE_REPO=../WeChatTweak ./build.sh
```

An appropriate Xcode toolchain and `python3` (for the included build check) are required. Select Xcode with `xcode-select` or `DEVELOPER_DIR`; no maintainer-only tools are needed. The build embeds the universal engine and configuration, signs ad-hoc and installs the app. Use `INSTALL_APP=0 ENGINE_REPO=../WeChatTweak ./build.sh` to build without installing, and `bash tests/run.sh` for regression checks. `release.sh` packages both architectures straight from the build product; it does not install or replace the app on the build machine. The stable bundle ID is `io.github.zengtianli.unrevoke`; the display name and archive use WeChatUnrevoke.

Maintainers: validate GUI writes on a WeChat copy, update the version and release notes, commit, then run:

```bash
python3 scripts/publish.py docs/releases/1.0.5.md
```

This runs regression tests, builds, pushes, uploads a draft, verifies the downloaded archive, publishes, updates Homebrew and deploys the product site from the latest public release. The product site goes online through Lintel (rebuild, check, review, deploy and public read-back) and carries only the current release archive; earlier versions stay on GitHub Releases. If the site does not go live, the published GitHub release is not undone: the entry point exits with code 3 and prints the resume command. After fixing the cause, run only that command (`~/Dev/.venv/bin/python ~/Apps/lintel/engine/lintel.py site ship --site unrevoke --work ~/Library/Caches/unrevoke-site-ship --json`); do not run the publish entry point again, and do not run `scripts/deploy-site.sh` directly, whose gate rejects a directory Lintel has not reviewed. This does not replace GUI validation or post issue comments.

## Credits and license

Based on [sunnyyoung/WeChatTweak](https://github.com/sunnyyoung/WeChatTweak), with the engine maintained at [zengtianli/WeChatTweak](https://github.com/zengtianli/WeChatTweak). The 4.x keep-notice approach references [fzlzjerry/wechat-antirecall](https://github.com/fzlzjerry/wechat-antirecall).

Code is licensed under [AGPL-3.0](LICENSE). The icon was generated with Seedream; see [provenance](icon/provenance.json).
