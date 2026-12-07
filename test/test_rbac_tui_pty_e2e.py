#!/usr/bin/env python3
"""Live PTY RBAC E2E smoke suite for masc_tui.exe.

Spawns the real compiled masc_tui.exe binary inside a real macOS/Linux PTY
(140x48) against a live unified multi-account main_eio.exe server and
asserts real role badges, Auth_gate modals, and locked admin/player screens.
"""

from __future__ import annotations

import codecs
import fcntl
import json
import os
import pty
import select
import signal
import struct
import sys
import termios
import time
from urllib.parse import urlparse


COLS = 140
ROWS = 48
BOOT_TIMEOUT_SEC = 20.0
STEP_TIMEOUT_SEC = 10.0


class MiniVT100:
    """Minimal VT100 screen buffer so cursor-positioned TUI frames render cleanly."""

    def __init__(self, rows: int = ROWS, cols: int = COLS) -> None:
        self.rows = rows
        self.cols = cols
        self.grid = [[" "] * cols for _ in range(rows)]
        self.r = 0
        self.c = 0
        self.decoder = codecs.getincrementaldecoder("utf-8")(errors="replace")
        self.state = "normal"
        self.csi_buf = ""

    def _clear_line(self, row: int, start: int = 0, end: int | None = None) -> None:
        if 0 <= row < self.rows:
            hi = self.cols if end is None else min(end, self.cols)
            for col in range(max(0, start), hi):
                self.grid[row][col] = " "

    def _clear_screen(self) -> None:
        for row in range(self.rows):
            self._clear_line(row)

    def _apply_csi(self, final: str, params_raw: str) -> None:
        clean = params_raw.lstrip("?><!")
        parts = [int(p) if p.isdigit() else 0 for p in clean.split(";")] if clean else []

        def p(idx: int, default: int = 1) -> int:
            if idx < len(parts) and parts[idx] > 0:
                return parts[idx]
            return default

        if final in ("H", "f"):
            self.r = max(0, min(self.rows - 1, p(0, 1) - 1))
            self.c = max(0, min(self.cols - 1, p(1, 1) - 1))
        elif final == "A":
            self.r = max(0, self.r - p(0, 1))
        elif final == "B":
            self.r = min(self.rows - 1, self.r + p(0, 1))
        elif final == "C":
            self.c = min(self.cols - 1, self.c + p(0, 1))
        elif final == "D":
            self.c = max(0, self.c - p(0, 1))
        elif final == "G":
            self.c = max(0, min(self.cols - 1, p(0, 1) - 1))
        elif final == "J":
            mode = parts[0] if parts else 0
            if mode in (2, 3):
                self._clear_screen()
            elif mode == 0:
                self._clear_line(self.r, self.c)
                for row in range(self.r + 1, self.rows):
                    self._clear_line(row)
        elif final == "K":
            mode = parts[0] if parts else 0
            if mode == 0:
                self._clear_line(self.r, self.c)
            elif mode == 1:
                self._clear_line(self.r, 0, self.c + 1)
            elif mode == 2:
                self._clear_line(self.r)

    def feed(self, data: bytes) -> None:
        text = self.decoder.decode(data, final=False)
        for ch in text:
            if self.state == "normal":
                if ch == "\x1b":
                    self.state = "esc"
                elif ch == "\r":
                    self.c = 0
                elif ch == "\n":
                    self.r = min(self.rows - 1, self.r + 1)
                elif ch == "\b":
                    self.c = max(0, self.c - 1)
                elif ord(ch) >= 0x20:
                    if 0 <= self.r < self.rows and 0 <= self.c < self.cols:
                        self.grid[self.r][self.c] = ch
                        self.c += 1
            elif self.state == "esc":
                if ch == "[":
                    self.state = "csi"
                    self.csi_buf = ""
                elif ch == "]":
                    self.state = "osc"
                elif ch in ("(", ")", "*", "+"):
                    self.state = "charset"
                else:
                    self.state = "normal"
            elif self.state == "charset":
                self.state = "normal"
            elif self.state == "osc":
                if ch == "\x07":
                    self.state = "normal"
                elif ch == "\x1b":
                    self.state = "osc_esc"
            elif self.state == "osc_esc":
                self.state = "normal"
            elif self.state == "csi":
                if "@" <= ch <= "~":
                    self._apply_csi(ch, self.csi_buf)
                    self.state = "normal"
                else:
                    self.csi_buf += ch

    def text(self) -> str:
        return "\n".join("".join(row).rstrip() for row in self.grid)


def set_winsize(fd: int, rows: int, cols: int) -> None:
    packed = struct.pack("HHHH", rows, cols, 0, 0)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, packed)


class TuiPtySession:
    def __init__(
        self,
        tui_bin: str,
        base_path: str,
        url: str,
        token: str | None = None,
        extra_env: dict[str, str] | None = None,
    ) -> None:
        parsed = urlparse(url)
        port = parsed.port
        assert port is not None, f"missing port in url {url}"
        self.vt = MiniVT100(ROWS, COLS)
        self.raw_bytes = bytearray()

        master_fd, slave_fd = pty.openpty()
        set_winsize(slave_fd, ROWS, COLS)

        pid = os.fork()
        if pid == 0:
            try:
                os.close(master_fd)
                os.setsid()
                try:
                    fcntl.ioctl(slave_fd, termios.TIOCSCTTY, 0)
                except OSError:
                    pass
                os.dup2(slave_fd, 0)
                os.dup2(slave_fd, 1)
                os.dup2(slave_fd, 2)
                if slave_fd > 2:
                    os.close(slave_fd)

                env = {
                    k: v
                    for k, v in os.environ.items()
                    if not k.startswith("MASC_") and not k.startswith("AGENT_CORE_")
                }
                env["TERM"] = "xterm-256color"
                env["COLORTERM"] = "truecolor"
                env["LANG"] = "en_US.UTF-8"
                env["LC_ALL"] = "en_US.UTF-8"
                if extra_env:
                    env.update(extra_env)
                if token is not None:
                    env["MASC_TOKEN"] = token

                argv = [
                    tui_bin,
                    "--base-path",
                    base_path,
                    "--host",
                    "127.0.0.1",
                    "--port",
                    str(port),
                    "--lang",
                    "en",
                    "--no-auto-start",
                ]
                os.execve(tui_bin, argv, env)
            except BaseException:
                os._exit(127)

        os.close(slave_fd)
        self.pid = pid
        self.fd = master_fd
        self.closed = False
        self.reaped = False

    def _poll_exit(self) -> tuple[int, int]:
        if self.reaped:
            return (self.pid, 0)
        try:
            waited, status = os.waitpid(self.pid, os.WNOHANG)
        except ChildProcessError:
            self.reaped = True
            return (self.pid, 0)
        if waited == self.pid:
            self.reaped = True
        return (waited, status)

    def _drain(self, timeout: float = 0.1) -> bool:
        got = False
        while select.select([self.fd], [], [], timeout)[0]:
            try:
                chunk = os.read(self.fd, 65536)
            except OSError:
                break
            if not chunk:
                break
            self.raw_bytes.extend(chunk)
            self.vt.feed(chunk)
            got = True
            timeout = 0.02
        return got

    def wait_for_any(self, needles: list[str], timeout: float = BOOT_TIMEOUT_SEC) -> str:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self._drain(0.1)
            screen = self.vt.text()
            for needle in needles:
                if needle in screen:
                    return screen
            waited, status = self._poll_exit()
            if waited == self.pid:
                raise AssertionError(
                    f"masc_tui exited early (status={status}) waiting for {needles}.\n"
                    f"--- SCREEN ---\n{screen}\n--- RAW TAIL ---\n"
                    f"{self.raw_bytes[-1200:].decode('utf-8', errors='replace')}"
                )
        screen = self.vt.text()
        raise AssertionError(
            f"Timed out after {timeout}s waiting for any of {needles}.\n"
            f"--- SCREEN ---\n{screen}"
        )

    def wait_for_absent(self, needle: str, timeout: float = STEP_TIMEOUT_SEC) -> str:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self._drain(0.1)
            screen = self.vt.text()
            if needle not in screen:
                return screen
            waited, status = self._poll_exit()
            if waited == self.pid:
                raise AssertionError(
                    f"masc_tui exited early (status={status}) waiting for {needle!r} to clear.\n"
                    f"--- SCREEN ---\n{screen}"
                )
        screen = self.vt.text()
        raise AssertionError(
            f"Timed out after {timeout}s waiting for {needle!r} to disappear.\n"
            f"--- SCREEN ---\n{screen}"
        )

    def send(self, data: bytes) -> None:
        os.write(self.fd, data)

    def close_cleanly(self) -> None:
        if self.closed:
            return
        self.closed = True
        if not self.reaped:
            try:
                os.write(self.fd, b"\x11")  # Ctrl+Q graceful exit
            except OSError:
                pass
            deadline = time.monotonic() + 5.0
            while not self.reaped and time.monotonic() < deadline:
                self._drain(0.05)
                self._poll_exit()
            if not self.reaped:
                for sig in (signal.SIGTERM, signal.SIGKILL):
                    try:
                        os.kill(self.pid, sig)
                    except ProcessLookupError:
                        self.reaped = True
                        break
                    end = time.monotonic() + 2.0
                    while not self.reaped and time.monotonic() < end:
                        self._poll_exit()
                        if not self.reaped:
                            time.sleep(0.05)
                    if self.reaped:
                        break
        try:
            os.close(self.fd)
        except OSError:
            pass


def assert_not_present(screen: str, forbidden: list[str], label: str) -> None:
    for bad in forbidden:
        if bad in screen:
            raise AssertionError(f"{label}: unexpected text {bad!r} rendered.\n--- SCREEN ---\n{screen}")


def run_case(name: str, fn) -> None:
    fn()
    print(f"[tui-pty-e2e] PASS {name}", flush=True)


def main() -> int:
    tui_bin = os.environ["RBAC_TUI_BIN"]
    manifest_path = os.environ["RBAC_E2E_MANIFEST"]
    ma_url = os.environ["RBAC_MA_URL"]

    with open(manifest_path, "r", encoding="utf-8") as fh:
        manifest = json.load(fh)

    ma_pats = manifest["ma"]["pats"]
    ma_svc = manifest["ma"]["service_token"]
    iso_home = os.path.join(manifest["root"], "tui_home")
    # Use a client-side base-path with no server .masc/auth/* files so
    # every TUI case proves authentic over-the-wire token/gate behavior.
    client_base = os.path.join(manifest["root"], "tui_client_ws")
    os.makedirs(iso_home, exist_ok=True)
    os.makedirs(client_base, exist_ok=True)
    iso_env = {"HOME": iso_home, "XDG_CONFIG_HOME": os.path.join(iso_home, "xdg")}
    ma_base = client_base

    print("\n=== Phase 3: Live TUI PTY RBAC E2E ===", flush=True)

    # 1. Multi-account signed_out -> Auth_gate
    def case_ma_signed_out() -> None:
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=None, extra_env=iso_env)
        try:
            screen = s.wait_for_any(["Multi-account Sign-in Required"])
            assert "PAT" in screen, f"ma_signed_out gate should mention PAT remediation:\n{screen}"
        finally:
            s.close_cleanly()

    # 2. Multi-account Worker PAT -> MA WORKER·PAT badge + locked Infra & Settings
    def case_ma_worker_pat() -> None:
        pat = ma_pats["worker_provider"]
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=pat, extra_env=iso_env)
        try:
            screen = s.wait_for_any(["MA WORKER"])
            assert "PAT" in screen, f"ma_worker_pat badge missing PAT:\n{screen}"
            assert_not_present(screen, ["Multi-account Sign-in Required", pat], "ma_worker_pat")
            # Attempt Settings (,) on Pulse -> RBAC gate refuses without mounting Settings overlay.
            s.send(b",")
            locked_set = s.wait_for_any(["Admin role is required"], timeout=STEP_TIMEOUT_SEC)
            assert "Admin role is required" in locked_set
            assert_not_present(locked_set, ["General & UI Preferences", "[Ctrl+S] Save"], "ma_worker_pat_settings_blocked")
            # Switch to Infra (6) -> locked workspace screen for MA Worker.
            s.send(b"6")
            locked_infra = s.wait_for_any(["Sandboxes"], timeout=STEP_TIMEOUT_SEC)
            assert "LOCKED" in locked_infra and "Admin role is required" in locked_infra
        finally:
            s.close_cleanly()

    # 3. Multi-account Admin PAT -> MA ADMIN·PAT badge + CANNOT admin (Pat_cannot_admin)
    def case_ma_admin_pat() -> None:
        pat = ma_pats["admin1"]
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=pat, extra_env=iso_env)
        try:
            screen = s.wait_for_any(["MA ADMIN"])
            assert "PAT" in screen, f"ma_admin_pat badge missing PAT:\n{screen}"
            assert_not_present(screen, [pat], "ma_admin_pat")
            s.send(b",")
            locked = s.wait_for_any(
                ["Multi-account PATs cannot hold admin permissions", "PAT credentials cannot perform admin actions"],
                timeout=STEP_TIMEOUT_SEC,
            )
            assert "PAT" in locked
        finally:
            s.close_cleanly()

    # 4. Multi-account Service credential -> MA WORKER·SVC badge + locked Infra & Personal Keepers
    def case_ma_service() -> None:
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=ma_svc, extra_env=iso_env)
        try:
            screen = s.wait_for_any(["SVC"])
            assert_not_present(screen, ["Multi-account Sign-in Required", ma_svc], "ma_service")
            s.send(b"6")
            locked = s.wait_for_any(["Admin role is required"], timeout=STEP_TIMEOUT_SEC)
            assert "Admin role is required" in locked
            s.send(b"4")
            locked_keepers = s.wait_for_any(["LOCKED"], timeout=STEP_TIMEOUT_SEC)
            assert "LOCKED" in locked_keepers
        finally:
            s.close_cleanly()

    # 5. Multi-account Auth_gate PAT entry -> MA WORKER·PAT -> /account own-provider view
    def case_ma_account_overlay_pat_and_providers() -> None:
        pat = ma_pats["worker_provider"]
        worker_pa = manifest["ma"]["worker_provider_account_id"]
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=None, extra_env=iso_env)
        try:
            s.wait_for_any(["Multi-account Sign-in Required"])
            s.send(b"t")
            s.wait_for_any(["Bearer / PAT (masked):"], timeout=STEP_TIMEOUT_SEC)
            s.send(pat.encode("ascii"))
            masked_screen = s.wait_for_any(["•"], timeout=STEP_TIMEOUT_SEC)
            assert_not_present(masked_screen, [pat], "ma_auth_gate_masked_editor")
            s.send(b"\r")
            unlocked = s.wait_for_any(["MA WORKER"], timeout=BOOT_TIMEOUT_SEC)
            assert "PAT" in unlocked
            assert_not_present(unlocked, [pat, "Multi-account Sign-in Required"], "ma_pat_unlocked")

            # Open Account & Session via Alt+A and verify both integrations and personal provider accounts load.
            s.send(b"\x1ba")
            acct = s.wait_for_any(["Multi-Account Own Providers"], timeout=STEP_TIMEOUT_SEC)
            assert "Account & Session" in acct
            assert "Multi_account" in acct
            loaded = s.wait_for_any([worker_pa], timeout=STEP_TIMEOUT_SEC)
            assert worker_pa in loaded and "ollama_cloud" in loaded, (
                f"ma_account_overlay missing provider account {worker_pa!r} or ollama_cloud:\n{loaded}"
            )
            assert_not_present(loaded, [pat], "ma_account_overlay_no_pat_leak")
        finally:
            s.close_cleanly()

    # 6. Multi-account read-only PAT (no manage_own_provider) -> explicit HTTP 403 banner without dropping session
    def case_ma_readonly_pat_403_banner() -> None:
        pat = ma_pats["worker_readonly"]
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=pat, extra_env=iso_env)
        try:
            screen = s.wait_for_any(["MA WORKER"])
            assert "PAT" in screen
            assert_not_present(screen, [pat], "ma_readonly_pat_boot")
            s.send(b"\x1ba")
            acct = s.wait_for_any(["HTTP 403"], timeout=STEP_TIMEOUT_SEC)
            assert "Account & Session" in acct
            assert "manage_own_provider" in acct
            assert_not_present(acct, ["Multi-account Sign-in Required", pat], "ma_readonly_pat_keeps_session")
        finally:
            s.close_cleanly()

    # 7. Multi-account Worker PAT (manage_own_keeper): Personal Keepers list -> create -> assign -> conv -> 2-step delete
    def case_ma_personal_keepers_lifecycle() -> None:
        pat = ma_pats["worker_provider"]
        worker_rt = manifest["ma"]["worker_runtime_id"]
        keeper_name = "tui-worker-keeper-1"
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=pat, extra_env=iso_env)
        try:
            booted = s.wait_for_any(["MA WORKER"])
            assert "PAT" in booted
            assert_not_present(booted, [pat, "Multi-account Sign-in Required"], "ma_pk_boot")

            # Open Keepers workspace (4) -> MA Personal Keepers screen loads owned runtimes with zero 404s.
            s.send(b"4")
            pk_screen = s.wait_for_any(["Personal Keepers"], timeout=STEP_TIMEOUT_SEC)
            assert "Personal Conversation" in pk_screen
            rt_prefix = worker_rt[:24]
            rt_loaded = s.wait_for_any([rt_prefix], timeout=STEP_TIMEOUT_SEC)
            assert "Owned Runtimes" in rt_loaded
            assert_not_present(rt_loaded, [pat, "HTTP 404", "Multi-account Sign-in Required"], "ma_pk_initial")

            # Create personal keeper via [n] modal.
            s.send(b"n")
            modal = s.wait_for_any(["Create Personal Keeper"], timeout=STEP_TIMEOUT_SEC)
            assert "Personal keeper ID" in modal
            s.send(keeper_name.encode("ascii") + b"\r")
            created = s.wait_for_any([f"Keeper: {keeper_name}"], timeout=STEP_TIMEOUT_SEC)
            assert keeper_name in created
            assert_not_present(created, [pat, "HTTP 404"], "ma_pk_created")

            # Assign seeded personal runtime via [a] modal (pre-filled with owned runtime).
            s.send(b"a")
            assign_modal = s.wait_for_any([f"Assign Runtime · {keeper_name}"], timeout=STEP_TIMEOUT_SEC)
            assert "Owned runtime ID" in assign_modal
            s.send(b"\r")
            assigned = s.wait_for_any([f"Runtime: {rt_prefix}"], timeout=STEP_TIMEOUT_SEC)
            assert "unassigned" not in assigned
            assert_not_present(assigned, [pat, "HTTP 404"], "ma_pk_assigned")

            # Start a new conversation via [N] and verify conversation row + active Turns header appear.
            s.send(b"N")
            started = s.wait_for_any(["Turns · "], timeout=STEP_TIMEOUT_SEC)
            assert "▸ " in started
            assert_not_present(started, [pat, "HTTP 404"], "ma_pk_conv_started")

            # 2-step delete conversation: 1st [d] arms without deleting -> [Esc] cancels -> [d][d] deletes cleanly.
            s.send(b"d")
            del_armed = s.wait_for_any(["Press [d] again to delete conversation"], timeout=STEP_TIMEOUT_SEC)
            assert "Turns · " in del_armed
            s.send(b"\x1b")
            del_cancelled = s.wait_for_absent("Press [d] again to delete conversation", timeout=STEP_TIMEOUT_SEC)
            assert "Turns · " in del_cancelled

            s.send(b"d")
            s.wait_for_any(["Press [d] again to delete conversation"], timeout=STEP_TIMEOUT_SEC)
            s.send(b"d")
            deleted = s.wait_for_any(["Delete status:"], timeout=STEP_TIMEOUT_SEC)
            s.wait_for_absent("Turns · ", timeout=STEP_TIMEOUT_SEC)
            assert_not_present(
                deleted,
                [pat, "HTTP 404", "Multi-account Sign-in Required", "[I]"],
                "ma_pk_deleted_clean",
            )
        finally:
            s.close_cleanly()

    # 8. Multi-account read-only PAT (no manage_own_keeper): Personal Keepers shows explicit HTTP 403 non-logout banner
    def case_ma_personal_keepers_readonly_403() -> None:
        pat = ma_pats["worker_readonly"]
        s = TuiPtySession(tui_bin, ma_base, ma_url, token=pat, extra_env=iso_env)
        try:
            booted = s.wait_for_any(["MA WORKER"])
            assert "PAT" in booted
            assert_not_present(booted, [pat, "Multi-account Sign-in Required"], "ma_pk_ro_boot")

            s.send(b"4")
            denied = s.wait_for_any(["HTTP 403"], timeout=STEP_TIMEOUT_SEC)
            assert "Personal Keepers" in denied
            assert "manage_own_keeper" in denied
            assert "MA WORKER" in denied
            assert_not_present(
                denied,
                ["Multi-account Sign-in Required", pat, "HTTP 404"],
                "ma_pk_ro_keeps_session",
            )
        finally:
            s.close_cleanly()

    run_case("tui.ma_signed_out_gate", case_ma_signed_out)
    run_case("tui.ma_worker_pat", case_ma_worker_pat)
    run_case("tui.ma_admin_pat_no_elevation", case_ma_admin_pat)
    run_case("tui.ma_service_cred", case_ma_service)
    run_case("tui.ma_account_overlay_pat_and_providers", case_ma_account_overlay_pat_and_providers)
    run_case("tui.ma_readonly_pat_403_banner", case_ma_readonly_pat_403_banner)
    run_case("tui.ma_personal_keepers_lifecycle", case_ma_personal_keepers_lifecycle)
    run_case("tui.ma_personal_keepers_readonly_403", case_ma_personal_keepers_readonly_403)

    print("[tui-pty-e2e] ALL 8 LIVE PTY CASES PASSED", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
