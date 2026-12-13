#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="$ROOT_DIR/out"
DEFCONFIG="blossom_defconfig"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-$HOME/tc/a3-clang}"
CLANG_DIR="${CLANG_DIR:-$TOOLCHAIN_DIR/bin}"
A3_CLANG_BRANCH="16.x"
CROSS_COMPILE="${CROSS_COMPILE:-aarch64-linux-gnu-}"
CROSS_COMPILE_COMPAT="${CROSS_COMPILE_COMPAT:-arm-linux-androideabi-}"
ANYKERNEL3_DIR="${ANYKERNEL3_DIR:-$ROOT_DIR/AnyKernel3}"
JOBS="${JOBS:-$(nproc --all)}"

usage() {
	cat <<'EOF'
Usage: ./build.sh [options]

Build the Xiaomi Blossom kernel using blossom_defconfig.
Options may be combined, for example: ./build.sh --deps --clean

Options:
  --deps   Install build dependencies (bc and flex), then build
  --clean  Remove the output directory, then build
  --regen  Regenerate arch/arm64/configs/blossom_defconfig and exit
  --help   Show this help

Optional environment variables:
  CLANG_DIR           Directory containing clang and LLVM tools
  TOOLCHAIN_DIR       A3 Clang checkout directory (default: ~/tc/a3-clang)
  CROSS_COMPILE       AArch64 GNU tool prefix (default: aarch64-linux-gnu-)
  CROSS_COMPILE_COMPAT ARM GNU tool prefix (default: arm-linux-androideabi-)
  ANYKERNEL3_DIR      AnyKernel3 directory to package with the kernel
  JOBS                Number of parallel build jobs
EOF
}

RUN_DEPS=false
CLEAN_OUT=false
REGENERATE=false
SHOW_HELP=false

for option in "$@"; do
	case "$option" in
		--help|-h) SHOW_HELP=true ;;
		--deps) RUN_DEPS=true ;;
		--clean|-c) CLEAN_OUT=true ;;
		--regen|-r) REGENERATE=true ;;
		*)
			printf 'Unknown option: %s\n' "$option" >&2
			usage >&2
			exit 2
			;;
	esac
done

if [[ "$SHOW_HELP" == true ]]; then
	usage
	exit 0
fi

if [[ "$RUN_DEPS" == true ]]; then
	sudo apt-get update && sudo apt-get install -y bc flex
fi

if [[ "$CLEAN_OUT" == true ]]; then
	rm -rf -- "$OUT_DIR"
fi

if [[ "$REGENERATE" == true ]]; then
	make -C "$ROOT_DIR" O="$OUT_DIR" ARCH=arm64 "$DEFCONFIG" savedefconfig
	cp -- "$OUT_DIR/defconfig" "$ROOT_DIR/arch/arm64/configs/$DEFCONFIG"
	exit 0
fi

if [[ ! -x "$CLANG_DIR/clang" ]]; then
	if [[ "$CLANG_DIR" != "$TOOLCHAIN_DIR/bin" ]]; then
		printf 'Clang not found in CLANG_DIR: %s\n' "$CLANG_DIR" >&2
		exit 1
	fi
	if [[ -e "$TOOLCHAIN_DIR" ]]; then
		printf 'Toolchain directory exists but clang is missing: %s\n' "$TOOLCHAIN_DIR" >&2
		exit 1
	fi
	if ! command -v git >/dev/null 2>&1; then
		printf 'git is required to fetch the A3 Clang toolchain.\n' >&2
		exit 1
	fi
	mkdir -p -- "$(dirname -- "$TOOLCHAIN_DIR")"
	printf 'Cloning A3 Clang branch %s into %s\n' "$A3_CLANG_BRANCH" "$TOOLCHAIN_DIR"
	git clone --depth=1 --branch "$A3_CLANG_BRANCH" \
		https://gitlab.com/a3-Prjkt/a3-clang.git "$TOOLCHAIN_DIR"
fi
export PATH="$CLANG_DIR:$PATH"

for tool in make clang ld.lld llvm-ar llvm-nm llvm-objcopy llvm-objdump llvm-readelf llvm-size llvm-strip; do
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

make -C "$ROOT_DIR" "${KERNEL_MAKE_ARGS[@]}" "$DEFCONFIG"
make -C "$ROOT_DIR" "${KERNEL_MAKE_ARGS[@]}" olddefconfig
make -C "$ROOT_DIR" -j"$JOBS" "${KERNEL_MAKE_ARGS[@]}" Image.gz

IMAGE="$OUT_DIR/arch/arm64/boot/Image.gz"
if [[ ! -f "$IMAGE" ]]; then
	printf 'Build completed without the expected kernel image: %s\n' "$IMAGE" >&2
	exit 1
fi

printf 'Kernel image: %s\n' "$IMAGE"

if [[ -d "$ANYKERNEL3_DIR" ]]; then
	if ! command -v zip >/dev/null 2>&1; then
		printf 'AnyKernel3 packaging requested but zip is not installed.\n' >&2
		exit 1
	fi

	ARCHIVE="$OUT_DIR/sashimi-blossom-$(date -u +%Y%m%d-%H%M).zip"
	(
		STAGING_DIR="$(mktemp -d "$OUT_DIR/package.XXXXXX")"
		trap 'rm -rf -- "$STAGING_DIR"' EXIT
		cp -a -- "$ANYKERNEL3_DIR/." "$STAGING_DIR/"
		cp -- "$IMAGE" "$STAGING_DIR/Image.gz"
		cd "$STAGING_DIR"
		zip -r9 "$ARCHIVE" . -x '.git/*' 'README.md' '*placeholder*'
	)
	printf 'Flashable package: %s\n' "$ARCHIVE"
else
	printf 'AnyKernel3 not found; skipping package creation.\n'
	printf 'Set ANYKERNEL3_DIR to package the image with an AnyKernel3 tree.\n'
fi
