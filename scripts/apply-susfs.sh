#!/usr/bin/env bash
set -euo pipefail

KERNEL_DIR="${KERNEL_DIR:-kernel-source}"
ENABLE_SUSFS="${ENABLE_SUSFS:-false}"

if [[ "${ENABLE_SUSFS}" != "true" ]]; then
  echo "SUSFS disabled"
  exit 0
fi

source config/marble.env
source release/resolved-refs.env

if [[ -z "${susfs_commit}" || -z "${susfs_kernel_branch}" ]]; then
  echo "::error::SUSFS resolution missing commit or kernel branch"
  exit 1
fi

work_root="$(pwd)"
susfs_dir="${work_root}/susfs4ksu"
git clone "${SUSFS_REPO}" "${susfs_dir}"
git -C "${susfs_dir}" checkout "${susfs_commit}"

patch_root="${susfs_dir}/kernel_patches"
if [[ ! -d "${patch_root}" ]]; then
  echo "::error::Missing SUSFS patch directory: ${patch_root}"
  exit 1
fi

pushd "${KERNEL_DIR}" >/dev/null
patch_suffix="${susfs_kernel_branch#gki-}"
main_patch="${patch_root}/50_add_susfs_in_gki-${patch_suffix}.patch"
if [[ -f "${main_patch}" ]]; then
  if grep -q 'error = vfs_getattr(&path, stat, request_mask, flags);' fs/stat.c \
     && grep -A2 'error = vfs_getattr(&path, stat, request_mask, flags);' fs/stat.c | grep -q 'goto out_path;'; then
    echo "Applying SUSFS 5.10.276 zero-fuzz compat fixup (fs/namespace.c + fs/stat.c)"
    python3 - "${main_patch}" "${work_root}/susfs-compat.patch" <<'PY'
import re
import sys
from pathlib import Path

def replace_once(text, old, new):
    if text.count(old) != 1:
        raise SystemExit(f"Unexpected SUSFS patch context: {old!r}")
    return text.replace(old, new, 1)

patch = Path(sys.argv[1]).read_text(encoding="utf-8")
parts = re.split(r"(?=^diff --git )", patch, flags=re.M)
seen = set()
for i, part in enumerate(parts):
    if part.startswith("diff --git a/fs/namespace.c b/fs/namespace.c\n"):
        old = " \tmnt->mnt.mnt_flags &= ~(MNT_WRITE_HOLD|MNT_MARKED|MNT_INTERNAL);\n"
        if old in part:
            parts[i] = replace_once(part, old, old.replace("MNT_INTERNAL)", "MNT_INTERNAL|MNT_UMOUNT)"))
            seen.add("namespace")
    elif part.startswith("diff --git a/fs/stat.c b/fs/stat.c\n"):
        hunks = re.split(r"(?=^@@ )", part, flags=re.M)
        for j, hunk in enumerate(hunks):
            if hunk.startswith("@@ -190,12 +254,37 @@"):
                anchor = " \terror = vfs_getattr(&path, stat, request_mask, flags);\n"
                hunk = replace_once(hunk, anchor, anchor + " \tif (error)\n \t\tgoto out_path;\n")
                hunks[j] = replace_once(hunk, "@@ -190,12 +254,37 @@", "@@ -190,14 +254,39 @@")
                seen.add("stat")
        parts[i] = "".join(hunks)
if "stat" not in seen:
    raise SystemExit("Expected fs/stat.c SUSFS compatibility hunk")
Path(sys.argv[2]).write_text("".join(parts), encoding="utf-8")
print(f"Adjusted SUSFS context hunks: {sorted(seen)}")
PY
    if grep -q 'MNT_INTERNAL|MNT_UMOUNT' fs/namespace.c; then
      patch --dry-run --batch --forward --fuzz=0 -p1 < "${work_root}/susfs-compat.patch"
      patch --batch --forward --fuzz=0 -p1 < "${work_root}/susfs-compat.patch"
    else
      patch -p1 < "${work_root}/susfs-compat.patch"
    fi
  else
    patch -p1 < "${main_patch}"
  fi
else
  echo "::error::Missing main SUSFS kernel patch for ${susfs_kernel_branch}"
  exit 1
fi

rsync -a "${susfs_dir}/kernel_patches/fs/" fs/
rsync -a "${susfs_dir}/kernel_patches/include/" include/

manager_kconfig=""
for candidate in KernelSU/kernel/Kconfig KernelSU-Next/kernel/Kconfig drivers/kernelsu/Kconfig; do
  if [[ -f "${candidate}" ]]; then
    manager_kconfig="${candidate}"
    break
  fi
done

if [[ -z "${manager_kconfig}" ]]; then
  echo "::error::Could not find manager source directory for SUSFS integration"
  exit 1
fi

if ! grep -q '^config KSU_SUSFS$' "${manager_kconfig}"; then
  echo "::error::Official manager ref ${manager_repo}@${manager_ref} does not include manager-side SUSFS support"
  exit 1
fi

echo "Using manager-side SUSFS support from ${manager_repo}@${manager_ref}"

popd >/dev/null
echo "SUSFS applied from ${susfs_commit}"
