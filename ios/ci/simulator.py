"""从 `xcrun simctl list devices available --json` 的输出中选模拟器（ios/ci/simulator.sh 调用）。

选最新 iOS 运行时上第一台可用的 iPhone，UDID 输出到 stdout，名称输出到 stderr。
兼容 macOS 自带的较旧 Python 3。
"""

import json
import re
import sys


def runtime_version(runtime):
    match = re.search(r"iOS-(\d+)-(\d+)", runtime)
    return (int(match.group(1)), int(match.group(2))) if match else None


def pick(devices):
    runtimes = [r for r in devices if runtime_version(r) is not None]
    for runtime in sorted(runtimes, key=runtime_version, reverse=True):
        for device in devices[runtime]:
            if device["name"].startswith("iPhone") and device.get("isAvailable", True):
                return device, runtime
    return None, None


def main():
    device, runtime = pick(json.load(sys.stdin)["devices"])
    if device is None:
        sys.exit("没有可用的 iPhone 模拟器")
    major, minor = runtime_version(runtime)
    sys.stderr.write("%s（iOS %d.%d）\n" % (device["name"], major, minor))
    print(device["udid"])


if __name__ == "__main__":
    main()
