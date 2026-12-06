#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RUST_DIR="$ROOT_DIR/RustCore"
OHOS_LIBS_DIR="$ROOT_DIR/HarmonyOS/entry/src/main/cpp/libs"
WRAPPER_DIR="$RUST_DIR/target/ohos-wrappers"
MODE="all"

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

for arg in "$@"; do
  case "$arg" in
    --arm64-only)
      MODE="arm64"
      ;;
    --x86_64-only)
      MODE="x86_64"
      ;;
    *)
      echo "Unknown argument: $arg (expected --arm64-only or --x86_64-only)" >&2
      exit 1
      ;;
  esac
done

export PATH="$HOME/.cargo/bin:$PATH"

detect_ohos_ndk() {
  if [ -n "${OHOS_NDK_HOME:-}" ] && [ -d "$OHOS_NDK_HOME/llvm" ]; then
    echo "$OHOS_NDK_HOME"
    return 0
  fi
  if [ -n "${OHOS_NDK_HOME:-}" ] && [ -d "$OHOS_NDK_HOME/native/llvm" ]; then
    echo "$OHOS_NDK_HOME/native"
    return 0
  fi
  local candidates=(
    "${DEVECO_SDK_HOME:-}/default/openharmony/native"
    "${HOS_SDK_HOME:-}/default/openharmony/native"
    "$HOME/ohos-sdk/command-line-tools/sdk/default/openharmony/native"
    "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
    "$HOME/command-line-tools/sdk/default/openharmony/native"
    "$HOME/Library/Huawei/Sdk/openharmony/native"
    "$HOME/Library/OpenHarmony/Sdk/native"
  )
  for dir in "${candidates[@]}"; do
    if [ -n "$dir" ] && [ -d "$dir/llvm" ] && [ -d "$dir/sysroot" ]; then
      echo "$dir"
      return 0
    fi
  done
  return 1
}

OHOS_NDK="$(detect_ohos_ndk || true)"
if [ -z "$OHOS_NDK" ]; then
  cat >&2 <<'EOF'
ERROR: HarmonyOS / OpenHarmony Native NDK not found.
Please install DevEco Studio 5.0+ or HarmonyOS Command Line Tools, or set OHOS_NDK_HOME:
  export OHOS_NDK_HOME="/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native"
  ./scripts/build-rust-ohos.sh
EOF
  exit 1
fi

LLVM_BIN="$OHOS_NDK/llvm/bin"
SYSROOT="$OHOS_NDK/sysroot"
mkdir -p "$WRAPPER_DIR"

make_clang_wrapper() {
  local triple="$1"
  local wrapper="$WRAPPER_DIR/${triple}-clang.sh"
  cat > "$wrapper" <<EOF
#!/usr/bin/env bash
exec "$LLVM_BIN/clang" --target=${triple} --sysroot="$SYSROOT" -D__MUSL__ "\$@"
EOF
  chmod +x "$wrapper"
  echo "$wrapper"
}

build_target() {
  local rust_target="$1"
  local clang_triple="$2"
  local ohos_abi="$3"
  local env_key
  env_key="$(echo "$rust_target" | tr '[:lower:]-' '[:upper:]_')"
  local cc_key
  cc_key="$(echo "$rust_target" | tr '-' '_')"

  local wrapper
  wrapper="$(make_clang_wrapper "$clang_triple")"

  echo "==> Ensuring Rust target $rust_target is installed..."
  if ! rustup target list --installed | grep -qx "$rust_target"; then
    rustup target add "$rust_target"
  fi

  echo "==> Building RustCore ($rust_target -> $ohos_abi)..."
  (
    cd "$RUST_DIR"
    export "CARGO_TARGET_${env_key}_LINKER=$wrapper"
    export "CC_${cc_key}=$wrapper"
    export "AR_${cc_key}=$LLVM_BIN/llvm-ar"
    export "RANLIB_${cc_key}=$LLVM_BIN/llvm-ranlib"
    cargo build --release --target "$rust_target"
  )

  local dest_dir="$OHOS_LIBS_DIR/$ohos_abi"
  mkdir -p "$dest_dir"
  cp "$RUST_DIR/target/$rust_target/release/libxboxpad_nano.a" "$dest_dir/libxboxpad_nano.a"
  ls -lh "$dest_dir/libxboxpad_nano.a"
}

if [ "$MODE" = "arm64" ] || [ "$MODE" = "all" ]; then
  build_target "aarch64-unknown-linux-ohos" "aarch64-linux-ohos" "arm64-v8a"
fi

if [ "$MODE" = "x86_64" ] || [ "$MODE" = "all" ]; then
  build_target "x86_64-unknown-linux-ohos" "x86_64-linux-ohos" "x86_64"
fi

echo "==> Done! RustCore static libraries ready under: $OHOS_LIBS_DIR"
