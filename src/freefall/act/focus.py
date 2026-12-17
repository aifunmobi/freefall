"""Bring the target app back to the front before keyboard input (issue #236).

The CLI posts keys to whichever app has focus. To answer a terminal
confirmation the user brings the terminal forward (cmd-tab or a click), so
after the prompt an approved `type` or `press` would land in the terminal.
The brain records the app in front when a prompt opens and, before the next
keyboard line, activates it again and checks it is frontmost
(`bring_to_front`); if it cannot, the line is refused and nothing is typed.
Activation is asked of AppKit first; `activateWithOptions_` is deprecated
from macOS 14 and may be declined for a process that is not an app with a
main run loop (the CLI), so when the target is not read back in front the
app is opened by its bundle id (`/usr/bin/open -b`) and read back again.

On macOS the frontmost app is read from LaunchServices (`lsappinfo`),
which is always current: NSWorkspace's frontmostApplication is refreshed on
the main run loop, which the CLI does not run, so it can be stale. Windows
pins the foreground window and its owning process and checks both again
before typing. Other platforms have no reader (`make_front_app` returns None): no target is
recorded and keyboard lines go to whichever app has focus, as before.
"""

from __future__ import annotations

import re
import subprocess
import sys
import time
from dataclasses import dataclass
from typing import Callable, Protocol, TypeVar

LSAPPINFO = "/usr/bin/lsappinfo"
OPEN = "/usr/bin/open"
# NSApplicationActivateIgnoringOtherApps
ACTIVATE_IGNORING_OTHER_APPS = 1 << 1
# How long the target app has to become frontmost after it is activated.
REFOCUS_TIMEOUT_S = 1.0
REFOCUS_POLL_S = 0.05
_PID = re.compile(r'"pid"\s*=\s*(\d+)')
# A bundle id as `open -b` takes it; anything else (NULL, an option-like
# string) is not passed on.
_BUNDLE = re.compile(r'"CFBundleIdentifier"\s*=\s*"([A-Za-z0-9][A-Za-z0-9.\-]*)"')
_NAME = re.compile(r'"LSDisplayName"\s*=\s*"(.*)"\s*$', re.M)


@dataclass(frozen=True)
class WindowTarget:
    hwnd: int
    pid: int


FocusTarget = int | WindowTarget
T = TypeVar("T", bound=FocusTarget)


class FrontApp(Protocol[T]):
    def front_pid(self) -> T | None:
        """The foreground target, None if it cannot be read."""

    def activate(self, pid: T) -> bool:
        """Ask for the app with this identity to come to the front."""

    def open_app(self, pid: T) -> bool:
        """Fallback: open the app with this pid by its bundle id."""

    def bundle_id(self, pid: T) -> str | None:
        """The app's bundle id, None if it cannot be read."""

    def app_name(self, pid: T) -> str | None:
        """The app's display name, None if it cannot be read."""


class MacFrontApp:
    def _run(self, *args: str) -> str:
        return subprocess.run([LSAPPINFO, *args], capture_output=True, text=True, timeout=2, check=False).stdout.strip()

    def front_pid(self) -> int | None:
        try:
            asn = self._run("front")
            if not asn:
                return None
            m = _PID.search(self._run("info", "-only", "pid", asn))
        except Exception:
            return None
        return int(m.group(1)) if m else None

    def activate(self, pid: int) -> bool:
        try:
            from AppKit import NSRunningApplication

            app = NSRunningApplication.runningApplicationWithProcessIdentifier_(pid)
            return bool(app is not None and app.activateWithOptions_(ACTIVATE_IGNORING_OTHER_APPS))
        except Exception:
            return False

    def bundle_id(self, pid: int) -> str | None:
        try:
            m = _BUNDLE.search(self._run("info", "-only", "bundleid", f"#{pid}"))
        except Exception:
            return None
        return m.group(1) if m else None

    def app_name(self, pid: int) -> str | None:
        """The display name for a prompt: control characters dropped, at
        most 60 characters."""
        try:
            m = _NAME.search(self._run("info", "-only", "name", f"#{pid}"))
        except Exception:
            return None
        if not m:
            return None
        name = "".join(ch for ch in m.group(1) if ch.isprintable())[:60].strip()
        return name or None

    def open_app(self, pid: int) -> bool:
        """`/usr/bin/open -b <bundle id>`: a fixed argv, no shell. If several
        instances share the bundle id, another may come forward; the caller
        reads the front app back by pid, so that fails closed."""
        bundle = self.bundle_id(pid)
        if bundle is None:
            return False
        try:
            done = subprocess.run([OPEN, "-b", bundle], capture_output=True, text=True, timeout=5, check=False)
        except Exception:
            return False
        return done.returncode == 0


def _windows_api():
    import ctypes
    from ctypes import wintypes

    if sys.platform == "win32":
        user = ctypes.WinDLL("user32", use_last_error=True)
        user.GetForegroundWindow.argtypes = []
        user.GetForegroundWindow.restype = wintypes.HWND
        user.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
        user.GetWindowThreadProcessId.restype = wintypes.DWORD
        user.SetForegroundWindow.argtypes = [wintypes.HWND]
        user.SetForegroundWindow.restype = wintypes.BOOL
        return user
    return None


class WindowsFrontApp:
    """Restore only the window seen before the CLI prompt (#1834).

    A process can own multiple windows. A window handle can also be reused
    by another process. Neither value alone identifies the intended target.
    Windows can deny activation. Never force it or launch a replacement.
    """

    def __init__(self) -> None:
        try:
            self.user = _windows_api()
        except (AttributeError, OSError):
            # Keep the reader installed: unknown focus must refuse the line.
            self.user = None

    def _target(self, hwnd: int) -> WindowTarget | None:
        from ctypes import byref, wintypes

        if not hwnd or self.user is None:
            return None
        pid = wintypes.DWORD()
        if self.user.GetWindowThreadProcessId(hwnd, byref(pid)) and pid.value:
            return WindowTarget(hwnd, pid.value)
        return None

    def front_pid(self) -> WindowTarget | None:
        try:
            return self._target(self.user.GetForegroundWindow()) if self.user is not None else None
        except OSError:
            return None

    def activate(self, pid: WindowTarget) -> bool:
        try:
            if self.user is None or self._target(pid.hwnd) != pid:
                return False
            return bool(self.user.SetForegroundWindow(pid.hwnd))
        except OSError:
            return False

    def open_app(self, pid: WindowTarget) -> bool:
        return False

    def bundle_id(self, pid: WindowTarget) -> str | None:
        return None

    def app_name(self, pid: WindowTarget) -> str | None:
        return None


def bring_to_front(
    front: FrontApp[T],
    pid: T,
    timeout_s: float = REFOCUS_TIMEOUT_S,
    poll_s: float = REFOCUS_POLL_S,
    sleep: Callable[[float], None] = time.sleep,
) -> str | None:
    """Bring `pid` to the front and wait until it is frontmost. Returns how it
    got there ("already", "activate", "open") only once the frontmost app has
    been read back as `pid`; None if it never was (activation declined or not
    obeyed, and the `open -b` fallback did not bring it either)."""
    if front.front_pid() == pid:
        return "already"

    def read_back() -> bool:
        for _ in range(max(1, round(timeout_s / poll_s))):
            sleep(poll_s)
            if front.front_pid() == pid:
                return True
        return False

    if front.activate(pid) and read_back():
        return "activate"
    if front.open_app(pid) and read_back():
        return "open"
    return None


def make_front_app() -> FrontApp | None:
    if sys.platform == "win32":
        return WindowsFrontApp()
    return MacFrontApp() if sys.platform == "darwin" else None
