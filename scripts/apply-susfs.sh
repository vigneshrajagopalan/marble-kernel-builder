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
    echo "Applying SUSFS fs/stat.c vfs_statx error-check compat fixup"
    python3 - "${main_patch}" "${work_root}/susfs-compat.patch" <<'PY'
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
old = (
    " \terror = vfs_getattr(&path, stat, request_mask, flags);\n"
    "+#ifdef CONFIG_KSU_SUSFS_SUS_KSTAT\n"
    "+\tif (stat->result_mask & (STATX_SUS_KSTAT_FUSE | STATX_SUS_KSTAT)) {\n"
    "+\t\tstat->result_mask &= ~(STATX_SUS_KSTAT_FUSE | STATX_SUS_KSTAT);\n"
    "+\t\tgoto bypass_orig_flow;\n"
    "+\t}\n"
    "+#endif // #ifdef CONFIG_KSU_SUSFS_SUS_KSTAT\n"
    " \tstat->mnt_id = real_mount(path.mnt)->mnt_id;"
)
new = (
    " \terror = vfs_getattr(&path, stat, request_mask, flags);\n"
    " \tif (error)\n"
    " \t\tgoto out_path;\n"
    "+#ifdef CONFIG_KSU_SUSFS_SUS_KSTAT\n"
    "+\tif (stat->result_mask & (STATX_SUS_KSTAT_FUSE | STATX_SUS_KSTAT)) {\n"
    "+\t\tstat->result_mask &= ~(STATX_SUS_KSTAT_FUSE | STATX_SUS_KSTAT);\n"
    "+\t\tgoto bypass_orig_flow;\n"
    "+\t}\n"
    "+#endif // #ifdef CONFIG_KSU_SUSFS_SUS_KSTAT\n"
    " \tstat->mnt_id = real_mount(path.mnt)->mnt_id;"
)
if old in text:
    text = text.replace(old, new, 1)
    text = text.replace("@@ -190,12 +254,37 @@", "@@ -190,14 +254,39 @@", 1)
Path(sys.argv[2]).write_text(text, encoding="utf-8")
PY
    patch -p1 < "${work_root}/susfs-compat.patch"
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
