#!/bin/bash
# devauth keyChain 首启播种（幂等，only-if-missing）：
#   /mnt/sheng-persist/data/devauth/*  →  /mnt/vendor/persist/data/devauth/*
# 只有当 rootfs 侧 keyChain 文件缺失或 0 字节时才播种——绝不覆盖已有健康 keyChain：
# Linux 侧联网开通（sheng-devauth-online-provision）写入的 keyChain 只在 rootfs 侧，
# 开机自动覆盖会把它冲掉（persist 分区上是 Android 时代的旧件）。
# 权限铁律：root:root 700/600——qteesupplicant 无 CAP_DAC_OVERRIDE（见台账 §7B）。
set -u
SRC=/mnt/sheng-persist/data/devauth
DST=/mnt/vendor/persist/data/devauth
KC="34303030303030325f646576617574685f6f6e6c696e65446572697665645f6b6579"  # "40000002_devauth_onlineDerived_key"

# rootfs 侧已有健康 keyChain → 不动
if [ -s "$DST/$KC" ]; then
  echo "seed-keychain: healthy keychain present, skip"
  exit 0
fi

ls "$SRC"/. >/dev/null 2>&1 || { echo "seed-keychain: persist not mounted at $SRC"; exit 0; }
mkdir -p "$DST"

copied=0
for f in "$SRC"/*; do
  [ -s "$f" ] || continue
  cat "$f" > "$DST/$(basename "$f")" && copied=$((copied + 1))
done

if [ "$copied" -gt 0 ]; then
  chown -R root:root "$DST" 2>/dev/null || true
  chmod 700 "$DST" 2>/dev/null || true
  chmod 600 "$DST"/* 2>/dev/null || true
  echo "seed-keychain: copied $copied file(s) from persist"
else
  echo "seed-keychain: persist has no usable keychain (boot Android once and authenticate the keyboard there; or run sheng-devauth-online-provision)"
fi
exit 0
