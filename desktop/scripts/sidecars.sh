#!/bin/sh
# 准备核心并放到 Tauri 要求的位置：src-tauri/binaries/<名字>-<目标三元组>[.exe]
# 都是 velum-engine 的 Rust 核心（见 engine.sh）；目标三元组来自 tauri build --target（TAURI_ENV_TARGET_TRIPLE）。
# Windows 没有 velum-helper，另带 wintun.dll。
set -e
root="$(cd "$(dirname "$0")/../.." && pwd)"
triple="${TAURI_ENV_TARGET_TRIPLE:-$(rustc -vV | sed -n 's/^host: //p')}"
case "$triple" in
  *-apple-darwin) os=darwin; ext=""; bins="velumd velum-helper vlu" ;;
  *-windows-*) os=windows; ext=".exe"; bins="velumd vlu" ;;
  *) echo "sidecars: 不支持的目标 $triple" >&2; exit 1 ;;
esac
mkdir -p "$root/desktop/src-tauri/binaries"
# 签名构建：helper 只接受该团队签名的 velumd（从源码编译时读 VELUM_TEAM_ID；下载的是发布时编进去的）
if [ "$os" = darwin ] && [ -n "$VELUM_TEAM_ID" ] && [ -z "$APPLE_SIGNING_IDENTITY" ]; then
  echo "sidecars: 设置了 VELUM_TEAM_ID，但没有 APPLE_SIGNING_IDENTITY（velumd 不会被签名）" >&2; exit 1
fi
rs="$root/desktop/src-tauri/binaries/rust-$triple"
rm -rf "$rs"
sh "$root/desktop/scripts/engine.sh" core "$triple" "$rs"
for b in $bins; do
  cp "$rs/$b$ext" "$root/desktop/src-tauri/binaries/$b-$triple$ext"
done
# Windows：TUN 驱动 wintun.dll、Tailscale 动态库 vel_ts.dll 与许可证（安装到 velumd.exe 旁边，见 tauri.windows.conf.json）
if [ "$os" = windows ]; then
  cp "$rs/vel_ts.dll" "$rs/wintun.dll" "$rs/wintun-LICENSE.txt" "$root/desktop/src-tauri/binaries/"
fi
res="$root/desktop/src-tauri/core-res"
mkdir -p "$res"
# 核心报告的版本（与 App 相同，App 据此判断后台核心是否要重启）与核心的英文表：
# macOS 放进 App 包的 Resources，Windows 放在安装目录（velumd.exe 旁边）
version="${VELUM_VERSION:-$(sed -n 's/^  "version": "\(.*\)",$/\1/p' "$root/desktop/src-tauri/tauri.conf.json")}"
printf '%s\n' "$version" > "$res/VERSION"
sh "$root/core/scripts/core-i18n.sh" "$res/core-en.json" >/dev/null
echo "sidecars: ${triple}（版本 ${version}）"
