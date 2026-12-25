#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUST_DIR="$ROOT_DIR/RustCore"
ANDROID_LIBS_DIR="$ROOT_DIR/Android/app/src/main/cpp/libs"
API_LEVEL="${ANDROID_API_LEVEL:-29}"

if [ -f "$ROOT_DIR/.env.deploy.local" ]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT_DIR/.env.deploy.local"
  set +a
fi

if [ -n "${XBOXPAD_BUILTIN_ICE_NODES:-}" ]; then
  echo "==> Built-in STUN/TURN relay nodes: ENABLED (injected at RustCore compile time)"
else
  echo "==> Built-in STUN/TURN relay nodes: DISABLED (open-source / local build)"
fi

export PATH="$HOME/.cargo/bin:$PATH"

detect_android_ndk() {
  local explicit_candidates=(
    "${ANDROID_NDK_HOME:-}"
    "${ANDROID_NDK_ROOT:-}"
    "${NDK_HOME:-}"
    "$HOME/Library/Android/sdk/ndk/28.2.13676358"
  )
  for dir in "${explicit_candidates[@]}"; do
    if [ -n "$dir" ] && [ -d "$dir/toolchains/llvm/prebuilt" ]; then
      echo "$dir"
      return 0
    fi
  done

  local sdk_roots=(
    "${ANDROID_HOME:-}"
    "${ANDROID_SDK_ROOT:-}"
    "$HOME/Library/Android/sdk"
    "$HOME/Android/Sdk"
  )
  for sdk in "${sdk_roots[@]}"; do
    if [ -n "$sdk" ] && [ -d "$sdk/ndk" ]; then
      local latest
      latest="$(ls -1d "$sdk/ndk"/* 2>/dev/null | sort -V | tail -n 1 || true)"
      if [ -n "$latest" ] && [ -d "$latest/toolchains/llvm/prebuilt" ]; then
        echo "$latest"
        return 0
      fi
    fi
  done
  return 1
}

ANDROID_NDK="$(detect_android_ndk || true)"
if [ -z "$ANDROID_NDK" ]; then
  cat >&2 <<'EOF'
ERROR: Android NDK not found.
Please install Android NDK (e.g. 28.2.13676358) via Android Studio SDK Manager, or set ANDROID_NDK_HOME:
  export ANDROID_NDK_HOME="$HOME/Library/Android/sdk/ndk/28.2.13676358"
  ./scripts/build-rust-android.sh
EOF
  exit 1
fi

TOOLCHAIN_BIN=""
for host_tag in darwin-x86_64 darwin-arm64 linux-x86_64; do
  if [ -d "$ANDROID_NDK/toolchains/llvm/prebuilt/$host_tag/bin" ]; then
    TOOLCHAIN_BIN="$ANDROID_NDK/toolchains/llvm/prebuilt/$host_tag/bin"
    break
  fi
done

if [ -z "$TOOLCHAIN_BIN" ]; then
  echo "ERROR: Could not locate LLVM prebuilt bin directory under $ANDROID_NDK/toolchains/llvm/prebuilt" >&2
  exit 1
fi

RUST_TARGET="x86_64-linux-android"
ANDROID_ABI="x86_64"
CLANG="$TOOLCHAIN_BIN/x86_64-linux-android${API_LEVEL}-clang"
CLANGXX="$TOOLCHAIN_BIN/x86_64-linux-android${API_LEVEL}-clang++"
LLVM_AR="$TOOLCHAIN_BIN/llvm-ar"
LLVM_RANLIB="$TOOLCHAIN_BIN/llvm-ranlib"

if [ ! -x "$CLANG" ]; then
  echo "ERROR: Expected NDK compiler not found: $CLANG" >&2
  exit 1
fi

echo "==> Using Android NDK: $ANDROID_NDK"
echo "==> Using Clang: $CLANG"

if ! rustup target list --installed | grep -qx "$RUST_TARGET"; then
  echo "==> Installing Rust target $RUST_TARGET..."
  rustup target add "$RUST_TARGET"
fi

echo "==> Building RustCore ($RUST_TARGET -> $ANDROID_ABI, API $API_LEVEL)..."
(
  cd "$RUST_DIR"
  export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$CLANG"
  export CC_x86_64_linux_android="$CLANG"
  export CXX_x86_64_linux_android="$CLANGXX"
  export AR_x86_64_linux_android="$LLVM_AR"
  export RANLIB_x86_64_linux_android="$LLVM_RANLIB"
  cargo build --release --target "$RUST_TARGET"
)

DEST_DIR="$ANDROID_LIBS_DIR/$ANDROID_ABI"
mkdir -p "$DEST_DIR"
cp "$RUST_DIR/target/$RUST_TARGET/release/libxboxpad_nano.a" "$DEST_DIR/libxboxpad_nano.a"
ls -lh "$DEST_DIR/libxboxpad_nano.a"
echo "==> Done! RustCore Android static library ready at: $DEST_DIR/libxboxpad_nano.a"
