#!/usr/bin/env bash
# 输出最新 iOS 运行时上第一台可用 iPhone 模拟器的 UDID，供 xcodebuild -destination 使用。
# 不写死设备名称：GitHub 的 macOS 镜像随 Xcode 版本更换模拟器。
set -euo pipefail
xcrun simctl list devices available --json | python3 "$(dirname "$0")/simulator.py"
