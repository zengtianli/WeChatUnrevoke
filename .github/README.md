# WeChatUnrevoke: keep recalled WeChat messages on Mac

**English** · [中文说明](../README.md) · [Full documentation](../README_EN.md)

Anti-recall for WeChat on macOS. When someone recalls a message, it stays in your chat. One window to check, turn on and undo.

Mac 微信防撤回。中文说明、安装图解看[这里](../README.md)，或打开[产品主页](https://unrevoke.tianli.cyou/)直接下载。

<p align="center"><img src="../docs/media/demo-en.gif" width="800" alt="WeChatUnrevoke: check the installed WeChat build, enable anti-recall, protection active"></p>

## Install

```bash
brew install --cask zengtianli/tap/wechat-unrevoke
```

Or download the ZIP from the [latest release](https://github.com/zengtianli/WeChatUnrevoke/releases/latest). macOS 13 or later, Apple Silicon or Intel. The interface is available in English and Chinese.

The app is not notarized by Apple. If macOS blocks it, run this once:

```bash
xattr -dr com.apple.quarantine /Applications/WeChatUnrevoke.app
```

It works with the WeChat builds listed in [WeChatTweak](https://github.com/zengtianli/WeChatTweak/blob/master/README_EN.md#supported-versions), and the app tells you whether yours is one of them.

## What it does

- Keep notice mode keeps the message and the recall notice in private chats. In group chats the message stays; whether a notice shows depends on the WeChat build.
- Blocks WeChat’s own updater where it can, because an update removes the patch. It can also patch again after an update.
- Restore puts the original bytes back.
- A second WeChat, as a separate copy with its own login.
- No activation code, no need to turn off SIP, no kernel extension.

[Website](https://unrevoke.tianli.cyou/) (Chinese) · [Releases](https://github.com/zengtianli/WeChatUnrevoke/releases) · [Report an issue](https://github.com/zengtianli/WeChatUnrevoke/issues)

This is an unofficial tool with no connection to Tencent. It modifies WeChat on your Mac, so weigh the risk yourself.

AGPL-3.0. Based on [sunnyyoung/WeChatTweak](https://github.com/sunnyyoung/WeChatTweak); the keep notice approach references [fzlzjerry/wechat-antirecall](https://github.com/fzlzjerry/wechat-antirecall).
