#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$ROOT_DIR/out"
DEFCONFIG="blossom_defconfig"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-$HOME/tc/a3-clang}"
CLANG_DIR="${CLANG_DIR:-$TOOLCHAIN_DIR/bin}"
A3_CLANG_BRANCH="16.x"
DEFAULT_TAR_REPO="https://github.com/a3-Prjkt/a3-llvmbuild"
TOOLCHAIN_METHOD="${TOOLCHAIN_METHOD:-tar}"
TOOLCHAIN_URL="${TOOLCHAIN_URL:-}"
TOOLCHAIN_BRANCH="${TOOLCHAIN_BRANCH:-$A3_CLANG_BRANCH}"
USE_CCACHE="${USE_CCACHE:-auto}"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
CROSS_COMPILE_COMPAT="${CROSS_COMPILE_COMPAT:-arm-linux-androideabi-}"
if [[ -z "${ANYKERNEL3_DIR:-}" ]]; then
	if [[ -d "$ROOT_DIR/AnyKernel3" ]]; then
		ANYKERNEL3_DIR="$ROOT_DIR/AnyKernel3"
	elif [[ -d "$ROOT_DIR/ak3" ]]; then
		ANYKERNEL3_DIR="$ROOT_DIR/ak3"
	else
		ANYKERNEL3_DIR="$ROOT_DIR/AnyKernel3"
	fi
fi
JOBS="${JOBS:-$(nproc --all)}"

usage() {
	cat <<'EOF'
Usage: ./build.sh [options]

Build the Xiaomi Blossom kernel using blossom_defconfig.
Options may be combined, for example: ./build.sh --deps --clean

Options:
  --deps                  Install build dependencies (bc, flex, bison, libssl-dev, libxml2), then build
  --clean                 Remove the output directory, then build
  --ccache                Require and enable ccache for kernel compilation
  --regen                 Regenerate arch/arm64/configs/blossom_defconfig and exit
  --resolve-toolchain-url Print the resolved toolchain URL/path and exit
  --help                  Show this help

Outputs:
  out/arch/arm64/boot/Image.gz   Compressed kernel image
  out/dtb.img                    Device tree blob (raw mtk.dtb)
  out/dtbo.img                   Device tree overlay image (mkdtimg format)

Optional environment variables:
  CLANG_DIR           Directory containing clang and LLVM tools
  TOOLCHAIN_DIR       Toolchain checkout/extract directory (default: ~/tc/a3-clang)
  TOOLCHAIN_METHOD    Toolchain source type: tar (default) or git
  TOOLCHAIN_URL       Git URL, .tar.gz/.tar.xz URL/path, GitHub repo URL (for latest release), or "latest"
  TOOLCHAIN_BRANCH    Git branch/tag when TOOLCHAIN_METHOD=git (default: 16.x)
  USE_CCACHE          Use ccache: auto (default), true, or false
  CCACHE_DIR          ccache cache directory (default: ~/.cache/ccache)
  CROSS_COMPILE       AArch64 GNU tool prefix (default: aarch64-linux-gnu-)
  CROSS_COMPILE_COMPAT ARM GNU tool prefix (default: arm-linux-androideabi-)
  ANYKERNEL3_DIR      AnyKernel3 directory to package with the kernel
  JOBS                Number of parallel build jobs
EOF
}

RUN_DEPS=false
CLEAN_OUT=false
REGENERATE=false
RESOLVE_TOOLCHAIN_URL=false
SHOW_HELP=false

for option in "$@"; do
	case "$option" in
		--help|-h) SHOW_HELP=true ;;
		--deps) RUN_DEPS=true ;;
		--clean|-c) CLEAN_OUT=true ;;
		--ccache) USE_CCACHE=true ;;
		--regen|-r) REGENERATE=true ;;
		--resolve-toolchain-url) RESOLVE_TOOLCHAIN_URL=true ;;
		*)
			printf 'Unknown option: %s\n' "$option" >&2
			usage >&2
			exit 2
			;;
	esac
done

if [[ "$SHOW_HELP" == true ]]; then
	usage
	return 0
fi

if [[ "$RUN_DEPS" == true ]]; then
	sudo apt-get update
	deps=(bc bison flex libelf-dev libssl-dev zip)
	if apt-cache show libxml2 >/dev/null 2>&1; then
		deps+=(libxml2)
	fi
	sudo apt-get install -y "${deps[@]}"
fi

if [[ "$CLEAN_OUT" == true ]]; then
	rm -rf -- "$OUT_DIR"
fi

if [[ "$REGENERATE" == true ]]; then
	make -C "$ROOT_DIR" O="$OUT_DIR" ARCH=arm64 "$DEFCONFIG" savedefconfig
	cp -- "$OUT_DIR/defconfig" "$ROOT_DIR/arch/arm64/configs/$DEFCONFIG"
	return 0
fi

resolve_github_tar_release() {
	local repo="$1"

	repo="${repo%/}"
	repo="${repo%/releases/latest}"
	repo="${repo%/releases}"
	repo="${repo%.git}"
	repo="${repo#https://github.com/}"
	repo="${repo#http://github.com/}"

	if [[ ! "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
		printf 'Invalid GitHub repository for tar release lookup: %s\n' "$1" >&2
		exit 1
	fi

	if ! command -v python3 >/dev/null 2>&1; then
		printf 'python3 is required to query GitHub release metadata.\n' >&2
		exit 1
	fi

	python3 - "$repo" <<'PY'
import json
import os
import sys
import urllib.error
import urllib.request

repo = sys.argv[1]
token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
headers = {
    "Accept": "application/vnd.github+json",
    "User-Agent": "sashimi-kernel-build",
}
if token:
    headers["Authorization"] = f"Bearer {token}"


def fetch_json(url):
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def pick_tar(release):
    if not isinstance(release, dict) or release.get("draft"):
        return None
    for asset in release.get("assets", []):
        name = asset.get("name", "")
        if name.startswith("a3-toolchain-") and (name.endswith(".tar.xz") or name.endswith(".tar.gz")):
            return asset.get("browser_download_url")
    for asset in release.get("assets", []):
        name = asset.get("name", "")
        if name.endswith(".tar.xz") or name.endswith(".tar.gz") or name.endswith(".tgz"):
            return asset.get("browser_download_url")
    return None


try:
    latest = fetch_json(f"https://api.github.com/repos/{repo}/releases/latest")
    url = pick_tar(latest)
    if url:
        print(url)
        sys.exit(0)
except urllib.error.HTTPError as exc:
    if exc.code != 404:
        raise

for release in fetch_json(f"https://api.github.com/repos/{repo}/releases?per_page=10"):
    url = pick_tar(release)
    if url:
        print(url)
        sys.exit(0)

sys.stderr.write(f"No .tar.xz or .tar.gz release asset found in {repo}\n")
sys.exit(1)
PY
}

resolve_tar_source() {
	local url="$1"

	if [[ -z "$url" ]]; then
		for archive in "$ROOT_DIR"/a3-toolchain*.tar.xz "$ROOT_DIR"/a3-toolchain*.tar.gz; do
			if [[ -f "$archive" ]]; then printf '%s\n' "$archive"; return 0; fi
		done
		resolve_github_tar_release "$DEFAULT_TAR_REPO"
		return 0
	fi

	if [[ "$url" == "latest" ]]; then
		resolve_github_tar_release "$DEFAULT_TAR_REPO"
		return 0
	fi

	if [[ "$url" != *.tar.gz && "$url" != *.tar.xz && "$url" != *.tgz && "$url" != */releases/download/* && "$url" != */archive/* ]]; then
		if [[ "$url" =~ ^https?://github\.com/ ]]; then
			resolve_github_tar_release "$url"
			return 0
		fi
		if [[ ! -e "$url" && "$url" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
			resolve_github_tar_release "$url"
			return 0
		fi
	fi

	printf '%s\n' "$url"
}

if [[ "$RESOLVE_TOOLCHAIN_URL" == true ]]; then
	case "$TOOLCHAIN_METHOD" in tar.gz|targz|tar.xz) TOOLCHAIN_METHOD=tar ;; esac
	case "$TOOLCHAIN_METHOD" in
		git)
			printf '%s\n' "${TOOLCHAIN_URL:-https://gitlab.com/a3-Prjkt/a3-clang.git}"
			;;
		tar)
			resolve_tar_source "$TOOLCHAIN_URL"
			;;
		*)
			printf 'Unsupported TOOLCHAIN_METHOD: %s (expected git or tar)\n' "$TOOLCHAIN_METHOD" >&2
			exit 2
			;;
	esac
	exit 0
fi

fetch_toolchain() {
	local method="$1"
	local url="$2"
	local branch="$3"
	case "$method" in tar.gz|targz|tar.xz) method=tar ;; esac

	mkdir -p -- "$(dirname -- "$TOOLCHAIN_DIR")"

	case "$method" in
		git)
			if ! command -v git >/dev/null 2>&1; then
				printf 'git is required to fetch the toolchain.\n' >&2
				exit 1
			fi
			local repo="${url:-https://gitlab.com/a3-Prjkt/a3-clang.git}"
			local clone_args=(--depth=1)
			if [[ -n "$branch" ]]; then
				clone_args+=(--branch "$branch")
			fi
			printf 'Cloning toolchain (%s) into %s\n' "$repo" "$TOOLCHAIN_DIR"
			git clone "${clone_args[@]}" "$repo" "$TOOLCHAIN_DIR"
			;;
		tar)
			url="$(resolve_tar_source "$url")"
			if ! command -v tar >/dev/null 2>&1; then
				printf 'tar is required to extract the toolchain archive.\n' >&2
				exit 1
			fi

			(
				local tmp_dir archive extract_dir clang_bin src_root
				tmp_dir="$(mktemp -d)"
				trap 'rm -rf -- "$tmp_dir"' EXIT
				extract_dir="$tmp_dir/extract"
				mkdir -p -- "$extract_dir"

				if [[ "$url" =~ ^https?:// ]]; then
					if ! command -v curl >/dev/null 2>&1; then
						printf 'curl is required to download the toolchain archive.\n' >&2
						exit 1
					fi
					archive="$tmp_dir/toolchain-archive"
					printf 'Downloading toolchain archive %s\n' "$url"
					curl -fSL --retry 3 --retry-delay 5 -o "$archive" "$url"
				else
					if [[ ! -f "$url" ]]; then
						printf 'Toolchain archive not found: %s\n' "$url" >&2
						exit 1
					fi
					archive="$url"
					printf 'Extracting local toolchain archive %s\n' "$archive"
				fi

				tar -xf "$archive" -C "$extract_dir"

				if [[ -x "$extract_dir/bin/clang" ]]; then
					src_root="$extract_dir"
				else
					clang_bin="$(find "$extract_dir" -maxdepth 3 \( -type f -o -type l \) -name clang -path '*/bin/clang' -print -quit)"
					if [[ -z "$clang_bin" ]]; then
						printf 'Extracted archive does not contain bin/clang.\n' >&2
						exit 1
					fi
					src_root="$(dirname -- "$(dirname -- "$clang_bin")")"
				fi

				mv -- "$src_root" "$TOOLCHAIN_DIR"
			)
			;;
		*)
			printf 'Unsupported TOOLCHAIN_METHOD: %s (expected git or tar)\n' "$method" >&2
			exit 2
			;;
	esac
}

if [[ ! -x "$CLANG_DIR/clang" ]]; then
	if [[ "$CLANG_DIR" != "$TOOLCHAIN_DIR/bin" ]]; then
		printf 'Clang not found in CLANG_DIR: %s\n' "$CLANG_DIR" >&2
		exit 1
	fi
	if [[ -e "$TOOLCHAIN_DIR" ]]; then
		printf 'Toolchain directory exists but clang is missing: %s\n' "$TOOLCHAIN_DIR" >&2
		exit 1
	fi
	fetch_toolchain "$TOOLCHAIN_METHOD" "$TOOLCHAIN_URL" "$TOOLCHAIN_BRANCH"
fi
export PATH="$CLANG_DIR:$PATH"

for tool in make clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-readelf llvm-strip; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		printf 'Required tool not found: %s\n' "$tool" >&2
		if [[ ! -d "$CLANG_DIR" ]]; then
			printf 'Set CLANG_DIR to a directory containing the LLVM toolchain.\n' >&2
		fi
		exit 1
	fi
done

export KBUILD_BUILD_USER="forest"
export KBUILD_BUILD_HOST="Disconnect0"
export KBUILD_BUILD_VERSION="1"

printf 'Building Xiaomi Blossom kernel with %s\n' "$(clang --version | head -n 1)"

KERNEL_MAKE_ARGS=(
	O="$OUT_DIR"
	ARCH=arm64
	LLVM=1
	LLVM_IAS=1
	CROSS_COMPILE="$CROSS_COMPILE"
	CROSS_COMPILE_COMPAT="$CROSS_COMPILE_COMPAT"
)
if ! command -v llvm-size >/dev/null 2>&1 && command -v "${CROSS_COMPILE}size" >/dev/null 2>&1; then
	KERNEL_MAKE_ARGS+=(OBJSIZE="${CROSS_COMPILE}size")
fi

CCACHE_ENABLED=false
case "$USE_CCACHE" in
	auto)
		if command -v ccache >/dev/null 2>&1; then
			CCACHE_ENABLED=true
		fi
		;;
	true|1|yes)
		if ! command -v ccache >/dev/null 2>&1; then
			printf 'USE_CCACHE=%s requested but ccache is not installed.\n' "$USE_CCACHE" >&2
			exit 1
		fi
		CCACHE_ENABLED=true
		;;
	false|0|no) ;;
	*)
		printf 'Unsupported USE_CCACHE value: %s (expected auto, true, or false)\n' "$USE_CCACHE" >&2
		exit 2
		;;
esac

if [[ "$CCACHE_ENABLED" == true ]]; then
	CCACHE_BIN="$(command -v ccache)"
	export CCACHE_DIR="${CCACHE_DIR:-$HOME/.cache/ccache}"
	export CCACHE_COMPRESS="${CCACHE_COMPRESS:-true}"
	export CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-2G}"
	export CCACHE_BASEDIR="${CCACHE_BASEDIR:-$ROOT_DIR}"
	export CCACHE_NOHASHDIR="${CCACHE_NOHASHDIR:-true}"
	export CCACHE_SLOPPINESS="${CCACHE_SLOPPINESS:-file_macro,include_file_mtime,include_file_ctime,time_macros}"
	CCACHE_WRAPPER_DIR="$(mktemp -d)"
	trap 'rm -rf -- "$CCACHE_WRAPPER_DIR"' EXIT
	ln -s -- "$CCACHE_BIN" "$CCACHE_WRAPPER_DIR/clang"
	ln -s -- "$CCACHE_BIN" "$CCACHE_WRAPPER_DIR/clang++"
	export PATH="$CCACHE_WRAPPER_DIR:$PATH"
	"$CCACHE_BIN" -z >/dev/null
	printf 'ccache enabled (dir: %s, max size: %s)\n' "$CCACHE_DIR" "$CCACHE_MAXSIZE"
fi

make -C "$ROOT_DIR" "${KERNEL_MAKE_ARGS[@]}" "$DEFCONFIG"
make -C "$ROOT_DIR" "${KERNEL_MAKE_ARGS[@]}" olddefconfig
make -C "$ROOT_DIR" -j"$JOBS" "${KERNEL_MAKE_ARGS[@]}" Image.gz dtbs

if [[ "$CCACHE_ENABLED" == true ]]; then
	"$CCACHE_BIN" -s
fi

IMAGE="$OUT_DIR/arch/arm64/boot/Image.gz"
if [[ ! -f "$IMAGE" ]]; then
	printf 'Build completed without the expected kernel image: %s\n' "$IMAGE" >&2
	exit 1
fi

printf 'Kernel image: %s\n' "$IMAGE"

# Build device tree images (dtb.img and dtbo.img).
# dtb.img  - raw device tree blob (mtk.dtb, concatenated main DTB)
# dtbo.img - device tree overlay image (mkdtimg format from dtboimg.cfg)
DTB="$OUT_DIR/arch/arm64/boot/mtk.dtb"
DTBOIMG_CFG="$OUT_DIR/dtboimg.cfg"

if [[ -f "$DTB" ]]; then
	cp -- "$DTB" "$OUT_DIR/dtb.img"
	printf 'dtb.img: %s\n' "$OUT_DIR/dtb.img"
else
	printf 'dtb not found: %s; skipping dtb.img.\n' "$DTB" >&2
fi

if [[ -f "$DTBOIMG_CFG" ]]; then
	if ! command -v python3 >/dev/null 2>&1; then
		printf 'python3 is required to build dtbo.img.\n' >&2
		exit 1
	fi
	python3 "$ROOT_DIR/scripts/mkdtimg.py" dtbo "$OUT_DIR/dtbo.img" "$DTBOIMG_CFG"
else
	printf 'dtboimg.cfg not found; skipping dtbo.img.\n'
fi

if [[ -d "$ANYKERNEL3_DIR" ]]; then
	if ! command -v zip >/dev/null 2>&1; then
		printf 'AnyKernel3 packaging requested but zip is not installed.\n' >&2
		exit 1
	fi

	ZIPNAME="Sashimi-Blossom-$(TZ=Asia/Manila date +"%Y%m%d-%H%M").zip"
	ARCHIVE="$OUT_DIR/$ZIPNAME"
	(
		STAGING_DIR="$(mktemp -d "$OUT_DIR/package.XXXXXX")"
		trap 'rm -rf -- "$STAGING_DIR"' EXIT
		cp -a -- "$ANYKERNEL3_DIR/." "$STAGING_DIR/"
		cp -- "$IMAGE" "$STAGING_DIR/Image.gz"
		if [[ -f "$OUT_DIR/dtb.img" ]]; then
			cp -- "$OUT_DIR/dtb.img" "$STAGING_DIR/dtb.img"
		fi
		if [[ -f "$OUT_DIR/dtbo.img" ]]; then
			cp -- "$OUT_DIR/dtbo.img" "$STAGING_DIR/dtbo.img"
		fi
		cd "$STAGING_DIR"
		zip -r9 "$ARCHIVE" . -x '.git' '.git/*' 'README.md' '*placeholder*'
	)
	printf 'Flashable package: %s\n' "$ARCHIVE"
else
	printf 'AnyKernel3 not found; skipping package creation.\n'
	printf 'Set ANYKERNEL3_DIR to package the image with an AnyKernel3 tree.\n'
fi
