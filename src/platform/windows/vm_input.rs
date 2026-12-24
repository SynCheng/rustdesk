use std::{
    mem::{size_of, zeroed},
    ptr::null_mut,
    sync::Mutex,
    time::{Duration, Instant},
};

use winapi::{
    ctypes::c_int,
    shared::{
        basetsd::ULONG_PTR,
        minwindef::UINT,
        windef::{HWND, RECT},
    },
    um::winuser::{
        GetAsyncKeyState, GetClipCursor, GetCursorInfo, GetForegroundWindow, GetKeyboardLayout,
        GetSystemMetrics, GetWindowThreadProcessId, MapVirtualKeyExW, SendInput, VkKeyScanExW,
        CURSORINFO, CURSOR_SHOWING, INPUT, INPUT_KEYBOARD, INPUT_u, KEYBDINPUT,
        KEYEVENTF_EXTENDEDKEY, KEYEVENTF_KEYUP, KEYEVENTF_SCANCODE, LPINPUT, SM_CXVIRTUALSCREEN,
        SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN, VK_CONTROL, VK_MENU, VK_SHIFT,
    },
};

const ENIGO_INPUT_EXTRA_VALUE: ULONG_PTR = 100;
const MAPVK_VK_TO_VSC_EX: UINT = 4;
const FG_CACHE_TTL: Duration = Duration::from_millis(80);
const VM_RELATIVE_RESET_IDLE: Duration = Duration::from_millis(500);
const MAX_VM_RELATIVE_DELTA: i32 = 10_000;

const VM_PROCESS_NAMES: &[&str] = &[
    "vmware.exe",
    "vmware-vmx.exe",
    "vmplayer.exe",
    "vmware-remotemks.exe",
    "virtualbox.exe",
    "virtualboxvm.exe",
    "vboxheadless.exe",
    "vmconnect.exe",
    "mumuplayer.exe",
    "mumuheadless.exe",
    "dnplayer.exe",
    "hd-player.exe",
    "nox.exe",
    "mstsc.exe",
];

#[derive(Clone, Copy)]
struct ForegroundVmCache {
    hwnd: usize,
    checked_at: Instant,
    is_vm: bool,
    cursor_grabbed: bool,
}

#[derive(Default)]
struct VmRelativeDeltaTracker {
    active_conn: Option<i32>,
    last_pos: Option<(i32, i32)>,
    last_at: Option<Instant>,
}

impl VmRelativeDeltaTracker {
    fn reset(&mut self) {
        self.active_conn = None;
        self.last_pos = None;
        self.last_at = None;
    }

    fn next_delta(&mut self, conn: i32, x: i32, y: i32, now: Instant) -> (i32, i32) {
        let expired = self
            .last_at
            .map(|t| now.saturating_duration_since(t) > VM_RELATIVE_RESET_IDLE)
            .unwrap_or(true);
        if self.active_conn != Some(conn) || expired {
            self.active_conn = Some(conn);
            self.last_pos = Some((x, y));
            self.last_at = Some(now);
            return (0, 0);
        }
        let delta = match self.last_pos {
            Some((lx, ly)) => (
                x.saturating_sub(lx)
                    .clamp(-MAX_VM_RELATIVE_DELTA, MAX_VM_RELATIVE_DELTA),
                y.saturating_sub(ly)
                    .clamp(-MAX_VM_RELATIVE_DELTA, MAX_VM_RELATIVE_DELTA),
            ),
            None => (0, 0),
        };
        self.last_pos = Some((x, y));
        self.last_at = Some(now);
        delta
    }
}

lazy_static::lazy_static! {
    static ref FG_VM_CACHE: Mutex<Option<ForegroundVmCache>> = Mutex::new(None);
    static ref VM_DELTA_TRACKER: Mutex<VmRelativeDeltaTracker> = Mutex::new(VmRelativeDeltaTracker::default());
}

pub fn is_vm_process_name(name: &str) -> bool {
    let lower = name.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return false;
    }
    if VM_PROCESS_NAMES.contains(&lower.as_str()) {
        return true;
    }
    lower.starts_with("qemu-system-") && lower.ends_with(".exe")
}

fn scancode_flags_and_byte(raw_scan: u32) -> Option<(u32, u16)> {
    if raw_scan == 0 {
        return None;
    }
    let prefix = (raw_scan >> 8) & 0xFF;
    let mut flags = KEYEVENTF_SCANCODE;
    if prefix == 0xE0 || prefix == 0xE1 {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    let scan = (raw_scan & 0xFF) as u16;
    if scan == 0 {
        return None;
    }
    Some((flags, scan))
}

fn is_cursor_grabbed() -> bool {
    unsafe {
        let mut info: CURSORINFO = zeroed();
        info.cbSize = size_of::<CURSORINFO>() as u32;
        if GetCursorInfo(&mut info) != 0 && (info.flags & CURSOR_SHOWING) == 0 {
            return true;
        }
        let mut clip: RECT = zeroed();
        if GetClipCursor(&mut clip) != 0 {
            let vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            let vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
            let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
            let vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
            if vw > 0 && vh > 0 {
                let clip_w = clip.right - clip.left;
                let clip_h = clip.bottom - clip.top;
                // Hypervisors confine cursor to the guest viewport or a tiny center rect while grabbed.
                if clip_w > 0
                    && clip_h > 0
                    && (clip.left > vx
                        || clip.top > vy
                        || clip.right < vx + vw
                        || clip.bottom < vy + vh)
                {
                    return true;
                }
            }
        }
    }
    false
}

fn query_foreground_vm_state() -> (bool, bool) {
    let hwnd: HWND = unsafe { GetForegroundWindow() };
    if hwnd.is_null() {
        return (false, false);
    }
    let hwnd_key = hwnd as usize;
    let now = Instant::now();
    {
        let cache = FG_VM_CACHE.lock().unwrap();
        if let Some(entry) = *cache {
            if entry.hwnd == hwnd_key && now.saturating_duration_since(entry.checked_at) < FG_CACHE_TTL
            {
                return (entry.is_vm, entry.cursor_grabbed);
            }
        }
    }

    let mut pid = 0u32;
    unsafe {
        GetWindowThreadProcessId(hwnd, &mut pid);
    }
    let is_vm = if pid != 0 {
        super::get_process_executable_path(pid)
            .ok()
            .and_then(|p| p.file_name().map(|n| n.to_string_lossy().into_owned()))
            .map(|name| is_vm_process_name(&name))
            .unwrap_or(false)
    } else {
        false
    };
    let cursor_grabbed = if is_vm { is_cursor_grabbed() } else { false };

    let mut cache = FG_VM_CACHE.lock().unwrap();
    *cache = Some(ForegroundVmCache {
        hwnd: hwnd_key,
        checked_at: now,
        is_vm,
        cursor_grabbed,
    });
    (is_vm, cursor_grabbed)
}

#[inline]
pub fn is_vm_foreground() -> bool {
    query_foreground_vm_state().0
}

pub fn try_vm_relative_move(conn: i32, x: i32, y: i32) -> Option<(i32, i32)> {
    let (is_vm, cursor_grabbed) = query_foreground_vm_state();
    let mut tracker = VM_DELTA_TRACKER.lock().unwrap();
    if !is_vm || !cursor_grabbed {
        tracker.reset();
        return None;
    }
    Some(tracker.next_delta(conn, x, y, Instant::now()))
}

fn send_scancode_input(flags: u32, scan: u16) -> bool {
    let mut u: INPUT_u = unsafe { zeroed() };
    unsafe {
        *u.ki_mut() = KEYBDINPUT {
            wVk: 0,
            wScan: scan,
            dwFlags: flags,
            time: 0,
            dwExtraInfo: ENIGO_INPUT_EXTRA_VALUE,
        };
    }
    let mut input = INPUT {
        type_: INPUT_KEYBOARD,
        u,
    };
    unsafe { SendInput(1, &mut input as LPINPUT, size_of::<INPUT>() as c_int) != 0 }
}

fn is_vk_down(vk: i32) -> bool {
    unsafe { (GetAsyncKeyState(vk) as u16 & 0x8000) != 0 }
}

fn send_vk_scancode(vk: u32, layout: winapi::shared::minwindef::HKL, down: bool) -> bool {
    let raw_scan = unsafe { MapVirtualKeyExW(vk, MAPVK_VK_TO_VSC_EX, layout) };
    let Some((mut flags, scan)) = scancode_flags_and_byte(raw_scan) else {
        return false;
    };
    if !down {
        flags |= KEYEVENTF_KEYUP;
    }
    send_scancode_input(flags, scan)
}

fn send_char_scancode_impl(ch: char, down: bool, tap: bool) -> bool {
    let mut utf16 = [0u16; 2];
    let encoded = ch.encode_utf16(&mut utf16);
    if encoded.len() != 1 {
        return false;
    }
    let layout = unsafe {
        let tid = GetWindowThreadProcessId(GetForegroundWindow(), null_mut());
        GetKeyboardLayout(tid)
    };
    let vk_res = unsafe { VkKeyScanExW(encoded[0], layout) };
    if vk_res == -1 {
        return false;
    }
    let vk = (vk_res & 0xFF) as u32;
    let shift_state = ((vk_res >> 8) & 0xFF) as u16;
    let raw_scan = unsafe { MapVirtualKeyExW(vk, MAPVK_VK_TO_VSC_EX, layout) };
    let Some((base_flags, scan)) = scancode_flags_and_byte(raw_scan) else {
        return false;
    };

    let mut pressed_mods = Vec::new();
    if down || tap {
        let mod_specs = [
            (0x01u16, VK_SHIFT),
            (0x02u16, VK_CONTROL),
            (0x04u16, VK_MENU),
        ];
        for (bit, mod_vk) in mod_specs {
            if (shift_state & bit) != 0 && !is_vk_down(mod_vk) {
                if send_vk_scancode(mod_vk as u32, layout, true) {
                    pressed_mods.push(mod_vk);
                }
            }
        }
    }

    let ok = if tap {
        let down_ok = send_scancode_input(base_flags, scan);
        let up_ok = send_scancode_input(base_flags | KEYEVENTF_KEYUP, scan);
        down_ok && up_ok
    } else {
        let flags = if down {
            base_flags
        } else {
            base_flags | KEYEVENTF_KEYUP
        };
        send_scancode_input(flags, scan)
    };

    for mod_vk in pressed_mods.into_iter().rev() {
        send_vk_scancode(mod_vk as u32, layout, false);
    }

    ok
}

pub fn send_char_as_scancode(ch: char, down: bool) -> bool {
    send_char_scancode_impl(ch, down, false)
}

pub fn tap_char_as_scancode(ch: char) -> bool {
    send_char_scancode_impl(ch, true, true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognizes_common_vm_and_hypervisor_processes() {
        assert!(is_vm_process_name("vmware.exe"));
        assert!(is_vm_process_name("VMware-VMX.EXE"));
        assert!(is_vm_process_name("VirtualBoxVM.exe"));
        assert!(is_vm_process_name("vmconnect.exe"));
        assert!(is_vm_process_name("qemu-system-x86_64.exe"));
        assert!(is_vm_process_name("MuMuPlayer.exe"));
        assert!(!is_vm_process_name("notepad.exe"));
        assert!(!is_vm_process_name("explorer.exe"));
        assert!(!is_vm_process_name(""));
    }

    #[test]
    fn decodes_standard_and_extended_scancodes() {
        assert_eq!(scancode_flags_and_byte(0), None);
        assert_eq!(scancode_flags_and_byte(0x1E), Some((KEYEVENTF_SCANCODE, 0x1E)));
        assert_eq!(
            scancode_flags_and_byte(0xE048),
            Some((KEYEVENTF_SCANCODE | KEYEVENTF_EXTENDEDKEY, 0x48))
        );
        assert_eq!(
            scancode_flags_and_byte(0xE11D),
            Some((KEYEVENTF_SCANCODE | KEYEVENTF_EXTENDEDKEY, 0x1D))
        );
    }

    #[test]
    fn vm_relative_delta_tracker_emits_deltas_without_initial_jump() {
        let mut tracker = VmRelativeDeltaTracker::default();
        let t0 = Instant::now();
        assert_eq!(tracker.next_delta(1, 500, 400, t0), (0, 0));
        assert_eq!(
            tracker.next_delta(1, 512, 390, t0 + Duration::from_millis(16)),
            (12, -10)
        );
        assert_eq!(
            tracker.next_delta(1, 100, 100, t0 + Duration::from_secs(2)),
            (0, 0),
            "idle gap must reset anchor instead of jumping"
        );
        assert_eq!(
            tracker.next_delta(2, 300, 300, t0 + Duration::from_secs(2) + Duration::from_millis(10)),
            (0, 0),
            "switching connection must reset anchor"
        );
    }
}
