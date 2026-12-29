# -*- coding: utf-8 -*-
"""Silent GUI-subsystem launcher for NjuptAutoLoginSupervisor.ps1.

Runs Windows PowerShell 5.1 with CREATE_NO_WINDOW so Windows 11 Task Scheduler
(Interactive / Limited) never flashes a Terminal/conhost window every minute.
Contains no network or credential logic; only forwards exit code.
"""
import os
import subprocess
import sys


def main():
    ops_dir = os.path.dirname(os.path.abspath(__file__))
    supervisor = os.path.join(ops_dir, "NjuptAutoLoginSupervisor.ps1")
    ps = os.path.join(
        os.environ.get("SystemRoot", r"C:\Windows"),
        "System32",
        "WindowsPowerShell",
        "v1.0",
        "powershell.exe",
    )
    flags = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
    proc = subprocess.run(
        [
            ps,
            "-NoProfile",
            "-NonInteractive",
            "-WindowStyle",
            "Hidden",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            supervisor,
        ],
        cwd=ops_dir,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        creationflags=flags,
    )
    return proc.returncode


if __name__ == "__main__":
    sys.exit(main())
