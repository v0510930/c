#!/bin/bash
set -e

# 在 macOS / iOS SDK 环境下编译 arm64 设备用 dylib。
# 上传到 Codemagic（mac_mini，Xcode 27）执行，产物 ActivationHook.dylib 下载后注入 IPA。

SDK=$(xcrun --sdk iphoneos --show-sdk-path)
CC="$(xcrun --sdk iphoneos -f clang)"
echo "SDK: $SDK"

"$CC" -dynamiclib \
  -arch arm64 \
  -isysroot "$SDK" \
  -miphoneos-version-min=18.0 \
  -fobjc-arc \
  -framework Foundation \
  -framework UIKit \
  -framework Security \
  -framework CommonCrypto \
  -o ActivationHook.dylib \
  ActivationHook.m

echo "=== 产物 ==="
ls -lh ActivationHook.dylib
file ActivationHook.dylib
