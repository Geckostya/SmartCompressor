"""Run a Windows command and its descendants on a private, non-input desktop.

Start this file with pythonw.exe. Output and exact exit status go to --log-dir.
The private desktop also contains consoles explicitly opened by descendants.
"""
import argparse
import ctypes as c
from ctypes import wintypes as w
import json
import msvcrt
import os
from pathlib import Path
import subprocess
import sys
import traceback
import uuid

class StartupInfo(c.Structure):
    _fields_ = [("cb", w.DWORD), ("reserved", w.LPWSTR),
        ("desktop", w.LPWSTR), ("title", w.LPWSTR),
        ("x", w.DWORD), ("y", w.DWORD), ("width", w.DWORD),
        ("height", w.DWORD), ("chars_x", w.DWORD), ("chars_y", w.DWORD),
        ("fill", w.DWORD), ("flags", w.DWORD), ("show", w.WORD),
        ("reserved_size", w.WORD), ("reserved_ptr", c.c_void_p),
        ("stdin", w.HANDLE), ("stdout", w.HANDLE), ("stderr", w.HANDLE)]

class ProcessInfo(c.Structure):
    _fields_ = [("process", w.HANDLE), ("thread", w.HANDLE),
        ("pid", w.DWORD), ("tid", w.DWORD)]

def bind(lib, name, result, *args):
    fn = getattr(lib, name)
    fn.restype, fn.argtypes = result, args
    return fn

def checked(value):
    if not value:
        raise c.WinError(c.get_last_error())
    return value

def save(path, data):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    temporary.replace(path)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cwd", required=True)
    parser.add_argument("--log-dir", required=True)
    parser.add_argument("--timeout-seconds", type=int, default=1200)
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command or not 1 <= args.timeout_seconds <= 4294967:
        parser.error("Supply a command and a positive timeout of at most 4294967 seconds")
    root = Path(args.log_dir).resolve()
    root.mkdir(parents=True, exist_ok=True)
    # Reusing a log directory could expose stale results to a caller.
    result_path = root / "result.json"
    if result_path.exists() or (root / "running.json").exists():
        raise FileExistsError("Use a fresh log directory for each launch")
    desktop = None
    proc = ProcessInfo()
    kernel = c.WinDLL("kernel32", use_last_error=True)
    user = c.WinDLL("user32", use_last_error=True)
    create_desktop = bind(user, "CreateDesktopW", w.HANDLE,
        w.LPCWSTR, w.LPCWSTR, c.c_void_p, w.DWORD, w.DWORD, c.c_void_p)
    close_desktop = bind(user, "CloseDesktop", w.BOOL, w.HANDLE)
    create_process = bind(kernel, "CreateProcessW", w.BOOL,
        w.LPCWSTR, w.LPWSTR, c.c_void_p, c.c_void_p, w.BOOL,
        w.DWORD, c.c_void_p, w.LPCWSTR, c.POINTER(StartupInfo), c.POINTER(ProcessInfo))
    close = bind(kernel, "CloseHandle", w.BOOL, w.HANDLE)
    wait = bind(kernel, "WaitForSingleObject", w.DWORD, w.HANDLE, w.DWORD)
    exit_code = bind(kernel, "GetExitCodeProcess", w.BOOL, w.HANDLE, c.POINTER(w.DWORD))
    terminate = bind(kernel, "TerminateProcess", w.BOOL, w.HANDLE, w.UINT)
    try:
        name = "SmartCompressorSilent-" + uuid.uuid4().hex
        desktop = checked(create_desktop(name, None, None, 0, 0x10000000, None))
        startup = StartupInfo()
        startup.cb = c.sizeof(startup)
        startup.desktop = "WinSta0\\" + name
        startup.flags = 0x100 | 1  # STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW
        startup.show = 0  # SW_HIDE
        with (root / "output.log").open("wb") as output, open(os.devnull, "rb") as null:
            os.set_inheritable(output.fileno(), True)
            os.set_inheritable(null.fileno(), True)
            startup.stdout = startup.stderr = msvcrt.get_osfhandle(output.fileno())
            startup.stdin = msvcrt.get_osfhandle(null.fileno())
            line = c.create_unicode_buffer(subprocess.list2cmdline(command))
            checked(create_process(command[0], line, None, None, True,
                0x08000000, None, str(Path(args.cwd).resolve()), c.byref(startup), c.byref(proc)))
        close(proc.thread)
        proc.thread = None
        save(root / "running.json", {"pid": proc.pid, "desktop": name})
        status = wait(proc.process, args.timeout_seconds * 1000)
        timed_out = status == 258
        if timed_out:
            # Kill the owned process tree, including children that opened a console.
            subprocess.run([str(Path(os.environ["SystemRoot"]) / "System32/taskkill.exe"),
                "/PID", str(proc.pid), "/T", "/F"], stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                creationflags=0x08000000, timeout=15, check=False)
            if wait(proc.process, 4000) == 258:
                checked(terminate(proc.process, 1223))
                checked(wait(proc.process, 4000) == 0)
        elif status != 0:
            raise c.WinError(c.get_last_error())
        code = w.DWORD()
        checked(exit_code(proc.process, c.byref(code)))
        save(result_path, {"code": code.value, "timedOut": timed_out})
        return code.value if not timed_out else 1223
    except BaseException:
        save(result_path, {"error": traceback.format_exc()})
        return 1
    finally:
        if proc.thread:
            close(proc.thread)
        if proc.process:
            close(proc.process)
        if desktop:
            close_desktop(desktop)

if __name__ == "__main__":
    sys.exit(main())
