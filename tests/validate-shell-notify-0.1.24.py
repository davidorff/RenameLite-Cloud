import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
win = (root / "src/win/RenameLiteWin.cpp").read_text(encoding="utf-8")
cmake = (root / "CMakeLists.txt").read_text(encoding="utf-8")
iss = (root / "packaging/RenameLite.iss").read_text(encoding="utf-8")

checks = [
    ("#include <shlobj.h>" in win, "Windows Shell API header is included"),
    ('#pragma comment(lib, "Shell32.lib")' in win, "Shell32 import library is linked"),
    ("SHChangeNotify(" in win, "Shell notification call is present"),
    ("SHCNE_RENAMEITEM" in win, "rename-item event is used"),
    ("SHCNF_PATHW | SHCNF_FLUSHNOWAIT" in win, "Unicode full paths and nonblocking delivery are selected"),
    ("move.from.c_str()" in win and "move.to.c_str()" in win, "both original and final paths are supplied"),
    (win.count("SHChangeNotify(") == 1, "one transaction-level notification call site is used"),
    ('L"완료 - RenameLite 0.1.24"' in win, "Apply dialog identifies the 0.1.24 build"),
    ("Windows 탐색기에 변경 사항을 통지했습니다." in win, "Apply dialog confirms the Shell notification step"),
    ("project(RenameLite VERSION 0.1.24 LANGUAGES CXX)" in cmake, "CMake product version is 0.1.24"),
    ('#define ProductVersion "0.1.24"' in iss and "VersionInfoVersion=0.1.24.0" in iss, "installer metadata is 0.1.24"),
]

transaction_start = win.find("bool RunMoveTransaction(")
transaction_end = win.find("\n}", transaction_start + 1) if transaction_start >= 0 else -1
notify_pos = win.find("SHChangeNotify(", transaction_start + 1) if transaction_start >= 0 else -1
verify_pos = win.find("if (!HasExactFilenameOnDisk(s.to))", transaction_start + 1) if transaction_start >= 0 else -1
return_pos = win.find("return true;", transaction_start + 1) if transaction_start >= 0 else -1
checks.append((
    transaction_start >= 0 and transaction_end > transaction_start and
    verify_pos > transaction_start and notify_pos > verify_pos and
    return_pos > notify_pos and notify_pos < transaction_end,
    "notification occurs after exact destination verification and before successful transaction return",
))

for ok, label in checks:
    print(("PASS " if ok else "FAIL ") + label)

failed = [label for ok, label in checks if not ok]
if failed:
    raise SystemExit("0.1.24 Shell notification validation failed: " + "; ".join(failed))
print("All RenameLite 0.1.24 Shell notification validations passed.")
