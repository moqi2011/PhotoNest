#!/usr/bin/env bash
# 修改 mobile/pigeons/native.dart（原生接口，文档 07 第 4 节）后重新生成 Dart 与 Swift 代码：
#   mobile/lib/native/native.g.dart、mobile/ios/Runner/Native/Native.g.swift
# 在与测试相同的 Flutter 镜像中运行，生成结果提交到仓库（scripts/test.sh app 检查一致）。
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
docker build -q -f deploy/Dockerfile --target flutter -t photonest-flutter . >/dev/null
docker volume create photonest-pub >/dev/null
docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e PUB_CACHE=/pub -v photonest-pub:/pub \
  -v "$PWD/mobile:/app" -w /app photonest-flutter \
  sh -c 'flutter pub get >/dev/null && dart run pigeon --input pigeons/native.dart && dart format lib/native >/dev/null'
git status --short mobile/lib/native mobile/ios/Runner/Native
