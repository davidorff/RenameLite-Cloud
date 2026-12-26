import sys
from pathlib import Path
root=Path(sys.argv[1]).resolve()
win=(root/"src/win/RenameLiteWin.cpp").read_text(encoding="utf-8")
header=(root/"src/core/RenameEngine.h").read_text(encoding="utf-8")
cmake=(root/"CMakeLists.txt").read_text(encoding="utf-8")
iss=(root/"packaging/RenameLite.iss").read_text(encoding="utf-8")
checks=[
 ("bool applied{};" in header,"per-file applied state retained"),
 ('bool HasExactFilenameOnDisk(const std::wstring& fullPath)' in win,"exact directory-entry verification retained"),
 ('if (!HasExactFilenameOnDisk(s.to))' in win,"transaction fails when exact case was not persisted"),
 ('preview.applied ? L"변경 완료"' in win,"completion labels remain per file"),
 ('L"RenameLite 0.1.23\\r\\n"' in win,"completion dialog displays explicit build identity"),
 ('L"요청한 대소문자가 디스크에 기록된 것을 확인했습니다.' in win,"completion text says exact case was checked on disk"),
 ('L"완료 - RenameLite 0.1.23"' in win,"completion dialog title identifies current build"),
 ("project(RenameLite VERSION 0.1.23 LANGUAGES CXX)" in cmake,"CMake version is 0.1.23"),
 ('#define ProductVersion "0.1.23"' in iss and "VersionInfoVersion=0.1.23.0" in iss,"installer metadata is 0.1.23"),
]
for ok,label in checks: print(("PASS " if ok else "FAIL ")+label)
bad=[label for ok,label in checks if not ok]
if bad: raise SystemExit("0.1.23 static validation failed: "+"; ".join(bad))
print("All RenameLite 0.1.23 diagnostic validations passed.")
