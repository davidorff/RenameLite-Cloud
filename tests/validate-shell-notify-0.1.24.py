import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
win = (root / "src/win/RenameLiteWin.cpp").read_text(encoding="utf-8")
cmake = (root / "CMakeLists.txt").read_text(encoding="utf-8")
iss = (root / "packaging/RenameLite.iss").read_text(encoding="utf-8")

checks = [
    ("#include <shlobj.h>" in win, "Windows Shell API header is included"),
    ('using ShellChangeNotifyFunction = void (WINAPI*)(LONG, UINT, LPCVOID, LPCVOID);' in win, "Shell notification function pointer has the documented four-argument ABI"),
    ('GetProcAddress(shell32Module, "SHChangeNotify")' in win, "SHChangeNotify is resolved from Shell32.dll"),
    ("shellChangeNotify(" in win, "Shell notification function pointer is invoked"),
    ("SHCNE_RENAMEITEM" in win, "rename-item event is used"),
    ("SHCNF_PATHW | SHCNF_FLUSHNOWAIT" in win, "Unicode full paths and nonblocking delivery are selected"),
    ("stage.from.c_str()" in win and "stage.to.c_str()" in win, "both original and final staged transaction paths are supplied"),
    (win.count('GetProcAddress(shell32Module, "SHChangeNotify")') == 1, "one transaction-level notification resolver is used"),
    ('L"완료 - RenameLite 0.1.24"' in win, "Apply dialog identifies the 0.1.24 build"),
    ("project(RenameLite VERSION 0.1.24 LANGUAGES CXX)" in cmake, "CMake product version is 0.1.24"),
    ('#define ProductVersion "0.1.24"' in iss and "VersionInfoVersion=0.1.24.0" in iss, "installer metadata is 0.1.24"),
]

transaction_start = win.find("bool RunMoveTransaction(")
verify_pos = win.find("if (!HasExactFilenameOnDisk(s.to))", transaction_start + 1) if transaction_start >= 0 else -1
notify_pos = win.find("shellChangeNotify(", transaction_start + 1) if transaction_start >= 0 else -1
return_pos = win.find("return true;", verify_pos + 1) if verify_pos >= 0 else -1
rollback_after_notify = (
    "return false;" in win[notify_pos:return_pos]
    if notify_pos >= 0 and return_pos > notify_pos else True
)
checks.append((
    transaction_start >= 0 and verify_pos > transaction_start and
    notify_pos > verify_pos and return_pos > notify_pos and
    not rollback_after_notify,
    "notification follows exact-case verification, precedes the successful return, and has no rollback exit after it",
))

for ok, label in checks:
    print(("PASS " if ok else "FAIL ") + label)

failed = [label for ok, label in checks if not ok]
if failed:
    raise SystemExit("0.1.24 Shell notification validation failed: " + "; ".join(failed))
print("All RenameLite 0.1.24 Shell notification validations passed.")
