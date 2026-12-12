#!/usr/bin/env python3
"""sheng-tablet-mode: 合成 SW_TABLET_MODE 开关，修复"拔掉键盘后旋转 UI 消失"。

背景：sheng 的 gpio-keys（折叠霍尔）只在键盘后折时报 SW_TABLET_MODE=1，
拔掉/平铺吸附都报 0（laptop），mutter 因此在纯平板形态下关闭 touch_mode、
隐藏旋转 UI（panel_orientation_managed=false）。
本守护进程合成一个开关设备：tablet = 键盘未吸附 OR 真实开关=1。
mutter 对多开关近似 last-event-wins，故在每次真实开关事件后立即重 assert。
守护进程退出时合成设备消失，自动回退到内核原生行为（安全降级）。
"""
import array
import fcntl
import sys
import threading
import time

from evdev import UInput, InputDevice, ecodes, list_devices

ATTACHED_SYSFS = ('/sys/devices/platform/soc@0/8c0000.geniqup/884000.i2c/'
                  'i2c-2/2-004c/misc/nanosic_hinge/keyboard_attached')
REAL_NAME = 'gpio-keys'
UI_NAME = 'sheng-tablet-mode-synthetic'
POLL_SEC = 0.3


def attached():
    try:
        return open(ATTACHED_SYSFS).read().strip() == '1'
    except OSError:
        return False


def find_real():
    for p in list_devices():
        try:
            d = InputDevice(p)
        except OSError:
            continue
        if d.name == REAL_NAME:
            return d
    return None


def get_real_tablet_mode(dev):
    """EVIOCGSW 读初始态（bit0 = SW_TABLET_MODE）"""
    size = 16
    req = (2 << 30) | (0x45 << 8) | 0x1a | (size << 16)  # _IOC(_IOC_READ,'E',0x1a,16)
    buf = array.array('B', bytes(size))
    try:
        fcntl.ioctl(dev.fd, req, buf, True)
        return bool(buf[0] & 0x1)
    except OSError:
        return False


class TabletMirror:
    def __init__(self):
        self.last_real_tm = False
        self.cur = None
        self.ui = None
        self.lock = threading.Lock()

    def desired(self):
        return (not attached()) or self.last_real_tm

    def sync(self):
        with self.lock:
            d = self.desired()
            if self.cur != d:
                self.ui.write(ecodes.EV_SW, ecodes.SW_TABLET_MODE, int(d))
                self.ui.syn()
                self.cur = d
                print(f'tablet-mode -> {int(d)} (attached={attached()} '
                      f'real_tm={int(self.last_real_tm)})', flush=True)

    def monitor(self, dev):
        try:
            for ev in dev.read_loop():
                if ev.type == ecodes.EV_SW and ev.code == ecodes.SW_TABLET_MODE:
                    self.last_real_tm = bool(ev.value)
                    self.sync()
        except (OSError, RuntimeError):
            pass  # 设备消失 → 退出交给 systemd 重启
        finally:
            sys.exit(1)


def main():
    real = find_real()
    if real is None:
        print('gpio-keys not found', flush=True)
        sys.exit(1)
    m = TabletMirror()
    m.last_real_tm = get_real_tablet_mode(real)
    m.ui = UInput(name=UI_NAME, events={ecodes.EV_SW: [ecodes.SW_TABLET_MODE]})
    threading.Thread(target=m.monitor, args=(real,), daemon=True).start()
    print(f'started: attached={attached()} real_tm={int(m.last_real_tm)}', flush=True)
    while True:
        m.sync()
        time.sleep(POLL_SEC)


if __name__ == '__main__':
    main()
