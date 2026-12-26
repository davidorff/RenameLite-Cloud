import sys
from pathlib import Path

root = Path(sys.argv[1]).resolve()
header = (root / "src/core/RenameEngine.h").read_text(encoding="utf-8")
win = (root / "src/win/RenameLiteWin.cpp").read_text(encoding="utf-8")
cmake = (root / "CMakeLists.txt").read_text(encoding="utf-8")
iss = (root / "packaging/RenameLite.iss").read_text(encoding="utf-8")

checks = [
    ("bool applied{};" in header, "PreviewResult stores per-file applied state"),
    ("bool HasExactFilenameOnDisk(const std::wstring& fullPath)" in win, "exact filename verification helper exists"),
    ("FindFirstFileW(searchPattern.c_str(), &data)" in win and "wanted == data.cFileName" in win, "verification compares the exact case-preserved directory entry"),
    ("if (!HasExactFilenameOnDisk(s.to))" in win, "transaction rejects a filesystem no-op or case-preserving mismatch"),
    ("preview.applied ? L\"변경 완료\"" in win, "preview row completion is per file"),
    ("preview.applied = false;" in win and "p.applied=true" in win, "applied state resets on preview and marks only committed rows"),
    ("(g.previewApplied ? L\"변경 완료\"" not in win, "batch-wide completion status was removed"),
    ("project(RenameLite VERSION 0.1.22 LANGUAGES CXX)" in cmake, "CMake product version is 0.1.22"),
    ('#define ProductVersion \"0.1.22\"' in iss and "VersionInfoVersion=0.1.22.0" in iss, "installer version metadata is 0.1.22"),
]
failed = [label for ok, label in checks if not ok]
for ok, label in checks:
    print(("PASS " if ok else "FAIL ") + label)
if failed:
    raise SystemExit("RenameLite 0.1.22 Apply regression validation failed: " + "; ".join(failed))
print("All RenameLite 0.1.22 exact-case Apply validations passed.")
