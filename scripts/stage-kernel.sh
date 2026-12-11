#!/usr/bin/env bash
# stage-kernel.sh —— 用 sm8550-mainline 源码编译内核，并把产物铺成
# linux-xiaomi-sheng 的 custom PKGBUILD 所需的 stage/ 树
#
# 与上游 ianchb/debian-sheng 的 build-kernel 作业保持一致的编译设定
# （clang + LLVM=1 + ccache），因此产物与 Debian 版内核等价
#
# 用法: scripts/stage-kernel.sh <kernel_src_dir> <sm8550.config> <stage_dir>
#
# 产出:
#   <stage>/usr/lib/modules/<kver>/...         模块（makepkg 由此推导 pkgver）
#   <stage>/boot/Image.gz-dtb_sheng            内核+DTB（供 mkbootimg 生成 boot.img）
#   <stage>/boot/vmlinuz-linux-xiaomi-sheng    Arch 惯例命名（供 mkinitcpio / 参考）
#   <stage>/boot/config-<kver>  System.map-<kver>
set -euo pipefail

SRC="${1:?需要内核源码目录}"
CFG="${2:?需要内核 config 文件}"
STAGE="${3:?需要 stage 目录}"
JOBS="${JOBS:-$(nproc)}"

[[ -d "$SRC" ]] || { echo "[stage-kernel] 找不到源码目录: $SRC" >&2; exit 1; }
[[ -f "$CFG" ]] || { echo "[stage-kernel] 找不到 config: $CFG" >&2; exit 1; }

# 全部转绝对路径——make -C "$SRC" 会把 make 的 CWD 切进内核树，INSTALL_MOD_PATH、
# M= 等相对路径会相对内核树解析（实测 stage/usr 落到 linux-src/packages/... 下，
# pkgver() 找不到模块目录直接失败；install/cat 系列用 bash CWD 反而写对了位置，
# 于是出现 stage/boot 在正确位置、stage/usr 在错误位置的诡异分裂）
SRC="$(readlink -f "$SRC")"
CFG="$(readlink -f "$CFG")"
install -d "$STAGE"
STAGE="$(readlink -f "$STAGE")"

# ccache（存在则启用）
if command -v ccache >/dev/null 2>&1; then
  export CCACHE_DIR="${CCACHE_DIR:-$HOME/.ccache}"
  export PATH="/usr/lib/ccache:$PATH"
  export CC="ccache clang"
  export CXX="ccache clang++"
  ccache --set-config=max_size=10G >/dev/null 2>&1 || true
  echo "[stage-kernel] ccache 已启用: $CCACHE_DIR"
else
  export CC=clang
  export CXX=clang++
fi

install -Dm644 "$CFG" "$SRC/.config"

echo "[stage-kernel] 编译内核 (JOBS=$JOBS)"
make -C "$SRC" -j"$JOBS" ARCH=arm64 LLVM=1

KVER="$(make -C "$SRC" -s ARCH=arm64 LLVM=1 kernelrelease)"
[[ -n "$KVER" ]] || { echo "[stage-kernel] 无法获取 kernelrelease" >&2; exit 1; }
echo "[stage-kernel] 内核版本: $KVER"

echo "[stage-kernel] 安装模块 -> $STAGE/usr/lib/modules/$KVER"
make -C "$SRC" -j"$JOBS" ARCH=arm64 LLVM=1 INSTALL_MOD_PATH="$STAGE/usr" modules_install
rm -rf "$STAGE/usr/lib/modules/$KVER/build" "$STAGE/usr/lib/modules/$KVER/source"

# ---------------------------------------------------------------------------
# v4l2loopback（sheng-camera-bridge 的内核侧依赖）：vermagic 必须与刚编好的内核
# 逐字一致，因此只在本脚本（custom_build 路径）里对同一棵树外部模块方式编译；
# 不走 DKMS（镜像内无内核头包）。模块装入 extra/ 后必须重跑 depmod——
# modules_install 自带的 depmod 先于本次安装执行，否则 modules.dep 不含该模块。
# ---------------------------------------------------------------------------
if [[ "${V4L2LOOPBACK:-1}" == "1" ]]; then
  echo "[stage-kernel] 编译 v4l2loopback (v0.15.4)"
  V4L_SRC="$SRC/../v4l2loopback"
  [[ -d "$V4L_SRC" ]] || git clone --depth 1 --branch v0.15.4 \
    https://github.com/umlaeute/v4l2loopback "$V4L_SRC"
  make -C "$SRC" M="$V4L_SRC" ARCH=arm64 LLVM=1 -j"$JOBS" modules
  install -Dm644 "$V4L_SRC/v4l2loopback.ko" \
    "$STAGE/usr/lib/modules/$KVER/extra/v4l2loopback.ko"
  depmod -b "$STAGE/usr" "$KVER"
  grep -q "extra/v4l2loopback.ko" \
    "$STAGE/usr/lib/modules/$KVER/modules.dep" \
    || { echo "[stage-kernel] modules.dep 未收录 v4l2loopback" >&2; exit 1; }
  VM="$(modinfo -F vermagic "$STAGE/usr/lib/modules/$KVER/extra/v4l2loopback.ko")"
  case "$VM" in
    "$KVER "*) echo "[stage-kernel] v4l2loopback vermagic OK: $VM" ;;
    *) echo "[stage-kernel] vermagic 不匹配: $VM" >&2; exit 1 ;;
  esac
else
  echo "[stage-kernel] V4L2LOOPBACK=0，跳过 v4l2loopback（sheng-camera-bridge 将不可用）"
fi

install -d "$STAGE/boot"
cat "$SRC/arch/arm64/boot/Image.gz" \
    "$SRC/arch/arm64/boot/dts/qcom/sm8550-xiaomi-sheng.dtb" \
    > "$STAGE/boot/Image.gz-dtb_sheng"
install -Dm644 "$SRC/arch/arm64/boot/Image.gz" "$STAGE/boot/vmlinuz-linux-xiaomi-sheng"
install -Dm644 "$SRC/.config"                  "$STAGE/boot/config-$KVER"
install -Dm644 "$SRC/System.map"               "$STAGE/boot/System.map-$KVER"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    echo "kernel_version=$KVER"
    echo "kernel_image=$STAGE/boot/Image.gz-dtb_sheng"
  } >> "$GITHUB_OUTPUT"
fi

echo "[stage-kernel] 完成"
du -h "$STAGE/boot/Image.gz-dtb_sheng" | sed 's/^/    /'
