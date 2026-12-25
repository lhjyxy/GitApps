#!/bin/bash
# APK 成品终检（零构建成本）：验成品本身，不信构建配置。
# 用法：apk-final-check.sh <apk> <beta|formal> [期望包名] [期望versionCode]
# 例：  apk-final-check.sh app.apk beta com.lhjyxy99.gitapps 61
# 只证明成品声明与身份，不证明功能真伪/流畅/真机可用。
set -u
APK="${1:?用法: apk-final-check.sh <apk> <beta|formal> [包名] [versionCode]}"
CHANNEL="${2:?渠道 beta 或 formal}"
EXPECT_PKG="${3:-}"
EXPECT_VC="${4:-}"
SDK="${ANDROID_HOME:-$HOME/workspace/toolchain/android-sdk}"
BT=$(ls -d "$SDK"/build-tools/*/ 2>/dev/null | sort -V | tail -1)
FAIL=0
say() { printf '%s\n' "$*"; }
bad() { say "FAIL: $*"; FAIL=1; }

[ -f "$APK" ] || { say "FAIL: APK 不存在 $APK"; exit 1; }
say "== APK 终检 $APK 渠道=$CHANNEL =="
say "大小: $(stat -c%s "$APK") bytes"
say "SHA-256: $(sha256sum "$APK" | cut -d' ' -f1)"

# 签名：统一钥匙指纹 cea14cda…ed52，v2 必须 true
if [ -x "${BT}apksigner" ]; then
  OUT=$("${BT}apksigner" verify --verbose --print-certs "$APK" 2>&1) || bad "apksigner verify 失败"
  say "$OUT" | grep -E 'Verified using v[0-9]|certificate SHA-256' || true
  FP=$(say "$OUT" | grep -oiE 'certificate SHA-256 digest: [0-9a-f]+' | head -1 | grep -oiE '[0-9a-f]{64}')
  case "$FP" in
    cea14cda*ed52) say "PASS: 签名指纹统一钥匙 ${FP:0:8}…${FP: -4}" ;;
    "") bad "读不到签名证书指纹" ;;
    *) bad "签名指纹不是统一钥匙: ${FP:0:8}…${FP: -4}" ;;
  esac
  say "$OUT" | grep -q 'Verified using v2 scheme.*: true' || bad "v2 签名不是 true"
else
  bad "找不到 apksigner（$BT）"
fi

# 包名/版本/sdk/debuggable/权限
if [ -x "${BT}aapt2" ]; then
  BADGE=$("${BT}aapt2" dump badging "$APK" 2>/dev/null) || bad "aapt2 dump badging 失败"
  say "$BADGE" | grep -E "^package:|^(sdkVersion|minSdkVersion):|^targetSdkVersion:|^application-debuggable" || true
  PKG=$(say "$BADGE" | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -1)
  VC=$(say "$BADGE" | sed -n "s/^package:.*versionCode='\([^']*\)'.*/\1/p" | head -1)
  VN=$(say "$BADGE" | sed -n "s/^package:.*versionName='\([^']*\)'.*/\1/p" | head -1)
  MINSDK=$(say "$BADGE" | sed -nE "s/^(sdkVersion|minSdkVersion):'([^']*)'.*/\2/p" | head -1)
  say "包名=$PKG versionName=$VN versionCode=$VC minSdk=$MINSDK"
  [ -n "$EXPECT_PKG" ] && [ "$PKG" != "$EXPECT_PKG" ] && bad "包名不符 期望$EXPECT_PKG 实际$PKG"
  [ -n "$EXPECT_VC" ] && [ "$VC" != "$EXPECT_VC" ] && bad "versionCode不符 期望$EXPECT_VC 实际$VC"
  [ -n "$MINSDK" ] && [ "$MINSDK" -gt 28 ] && bad "minSdk=$MINSDK 高于安卓9(API28)"
  if say "$BADGE" | grep -q '^application-debuggable'; then DBG=true; else DBG=false; fi
  case "$CHANNEL" in
    beta)   [ "$DBG" = true ]  && say "PASS: beta debuggable=true"  || bad "beta 应 debuggable=true，实际 false" ;;
    formal) [ "$DBG" = false ] && say "PASS: formal debuggable=false" || bad "formal 应 debuggable=false，实际 true" ;;
    *) bad "渠道只能 beta/formal" ;;
  esac
  say "-- 权限清单（与上版 diff，新增必须有理由）--"
  "${BT}aapt2" dump permissions "$APK" 2>/dev/null | sort || true
else
  bad "找不到 aapt2（$BT）"
fi

# 16KB 页对齐
if [ -x "${BT}zipalign" ]; then
  if "${BT}zipalign" -c -P 16 -v 4 "$APK" >/dev/null 2>&1; then
    say "PASS: zipalign 16KB 对齐"
  else
    say "WARN: zipalign -P 16 未通过（安卓9/鸿蒙可装，16KB 设备需处理）"
  fi
fi

[ "$FAIL" = 0 ] && say "== 终检 PASS ==" || say "== 终检 FAIL =="
exit "$FAIL"
