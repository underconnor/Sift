#!/bin/bash
set -euo pipefail
if [[ $# != 1 ]]; then
  echo 'Usage: build-summary-helper.sh <runtime destination directory>' >&2
  exit 2
fi
destination="$1"
release=b12927
case "${SIFT_SUMMARY_ARCH:-$(uname -m)}" in
  arm64) architecture=arm64; digest=6a1ddb4b73d89569138a81ac04e4646621cc12fb4484753f78f6b7069be965ab ;;
  x86_64|x64) architecture=x64; digest=9b0909fcc6bd82867dad2e351d76d5bf2a01e9c8a0161c5a5f312c8ce64931f9 ;;
  *) echo 'Unsupported summary runtime architecture' >&2; exit 1 ;;
esac
archive="llama-${release}-bin-macos-${architecture}.tar.gz"
cache="${SIFT_BUILD_CACHE:-$HOME/Library/Caches/Sift/Build}/llama.cpp"
mkdir -p "$cache" "$destination"
work="$(mktemp -d "${TMPDIR:-/tmp}/sift-summary-helper.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
valid_file() { [[ -f "$1" ]] && [[ "$(shasum -a 256 "$1" | cut -d' ' -f1)" == "$digest" ]]; }
if ! valid_file "$cache/$archive"; then
  curl --fail --silent --show-error --location --retry 2 "https://github.com/ggml-org/llama.cpp/releases/download/$release/$archive" -o "$work/download"
  valid_file "$work/download" || { echo 'llama.cpp archive checksum mismatch' >&2; exit 1; }
  mv "$work/download" "$cache/$archive"
fi
tar -xzf "$cache/$archive" -C "$work"
# The release executable links versioned sibling dylibs. Install only its transitive closure,
# dereferencing the upstream aliases under the names the Mach-O loader actually uses.
python3 - "$work/llama-$release" "$destination" "${SIFT_SIGN_IDENTITY:--}" <<'PY'
from pathlib import Path
import shutil, subprocess, sys
source, target = Path(sys.argv[1]), Path(sys.argv[2])
done = set()
def copy(name):
    if name in done:
        return
    done.add(name)
    src = (source / name).resolve(strict=True)
    if src.parent != source.resolve():
        raise RuntimeError("dependency outside archive")
    for line in subprocess.check_output(["otool", "-L", str(src)], text=True).splitlines()[1:]:
        dep = line.strip().split(" (compatibility", 1)[0]
        if dep.startswith("@rpath/"):
            child = dep[len("@rpath/"):]
            if Path(child).name != child:
                raise RuntimeError("unexpected dependency path")
            copy(child)
    out = target / name
    shutil.copy2(src, out)
    out.chmod(0o755)
    sign = ["codesign", "--force", "--sign", sys.argv[3]]
    if sys.argv[3] != "-":
        sign.extend(["--options", "runtime", "--timestamp"])
    subprocess.run([*sign, str(out)], check=True)
copy("llama-completion")
# Preserve the notices delivered with this pinned upstream artifact.
for entry in source.iterdir():
    if entry.is_file() and ("license" in entry.name.lower() or "notice" in entry.name.lower()):
        shutil.copy2(entry, target / entry.name)
print(f"Installed {len(done)} signed runtime components")
PY
