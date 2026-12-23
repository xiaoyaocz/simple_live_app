#!/usr/bin/env bash
# 为云端 Linux x86_64 开发环境补齐桌面端（GPUI + FFmpeg + 密钥环）与 Android（NDK + Rust 目标 + 演示素材）完整构建与测试依赖。
set -euo pipefail

if [ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]; then
  echo "仅支持 Linux x86_64 云端环境，跳过自动安装。"
  exit 0
fi

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
cd "$REPO_ROOT"

# 1. 系统编译、桌面图形/音频、密钥环与测试依赖（与 .github/workflows/release.yml 对齐）
APT_PACKAGES=(
  build-essential pkg-config curl ca-certificates clang llvm libclang-dev nasm
  libssl-dev libva-dev libffmpeg-nvenc-dev libpulse-dev libfontconfig1-dev libfreetype-dev
  libwayland-dev libxcb1-dev libxkbcommon-dev libxkbcommon-x11-dev libegl1
  libgl1-mesa-dri mesa-vulkan-drivers libvulkan1 fonts-noto-cjk
  desktop-file-utils patchelf dpkg binutils gzip xvfb xauth xdotool python3-xlib ffmpeg
  dbus libglib2.0-bin gnome-keyring libsecret-tools
)

MISSING_APT=()
for pkg in "${APT_PACKAGES[@]}"; do
  if ! dpkg-query -W -f='${Status}\n' "$pkg" 2>/dev/null | grep -qx 'install ok installed'; then
    MISSING_APT+=("$pkg")
  fi
done

if [ "${#MISSING_APT[@]}" -gt 0 ]; then
  sudo DEBIAN_FRONTEND=noninteractive apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${MISSING_APT[@]}"
fi

# 2. Rust 标准库许可文档组件与 Android 四架构目标
INSTALLED_COMPONENTS="$(rustup component list --installed)"
if ! printf '%s\n' "$INSTALLED_COMPONENTS" | grep -q '^rust-docs'; then
  rustup component add rust-docs
fi

INSTALLED_TARGETS="$(rustup target list --installed)"
MISSING_TARGETS=()
for target in aarch64-linux-android armv7-linux-androideabi i686-linux-android x86_64-linux-android; do
  if ! printf '%s\n' "$INSTALLED_TARGETS" | grep -qx "$target"; then
    MISSING_TARGETS+=("$target")
  fi
done
if [ "${#MISSING_TARGETS[@]}" -gt 0 ]; then
  rustup target add "${MISSING_TARGETS[@]}"
fi

# 3. Android SDK / NDK（与 apps/android/core-bridge/build.gradle.kts 对齐）
NDK_VERSION="28.2.13676358"
ANDROID_ROOT="${ANDROID_HOME:-/opt/android-sdk}"
SDKMANAGER="$ANDROID_ROOT/cmdline-tools/latest/bin/sdkmanager"
if [ -x "$SDKMANAGER" ]; then
  MISSING_SDK=()
  [ -d "$ANDROID_ROOT/platforms/android-36" ] || MISSING_SDK+=("platforms;android-36")
  [ -d "$ANDROID_ROOT/build-tools/36.0.0" ] || MISSING_SDK+=("build-tools;36.0.0")
  [ -d "$ANDROID_ROOT/ndk/$NDK_VERSION" ] || MISSING_SDK+=("ndk;$NDK_VERSION")
  if [ "${#MISSING_SDK[@]}" -gt 0 ]; then
    yes | "$SDKMANAGER" --licenses >/dev/null || true
    "$SDKMANAGER" "${MISSING_SDK[@]}"
  fi
fi

# 4. Linux 精简 FFmpeg SDK（与 docs/build.md 一致）
FFMPEG_PREFIX="${FFMPEG_DIR:-$REPO_ROOT/target/ffmpeg-linux}"
if [ ! -f "$FFMPEG_PREFIX/lib/pkgconfig/libavcodec.pc" ]; then
  JOBS="$(nproc)" FFMPEG_DIR="$FFMPEG_PREFIX" sh tools/build-ffmpeg-linux.sh
fi

# 5. 预拉取全部平台 Cargo 依赖，保证离线许可收集（generateDebugNotices）与构建可用
cargo fetch --locked

# 6. 配置 Gradle 使用 Google 官方 Maven Central 镜像，避免云端出口 IP 触发 429 限流
mkdir -p "$HOME/.gradle/init.d"
cat > "$HOME/.gradle/init.d/maven-central-mirror.gradle" <<'EOF'
def mirrorUrl = "https://maven-central.storage-download.googleapis.com/maven2/"
def rewrite = { RepositoryHandler repos ->
    repos.all { ArtifactRepository repo ->
        if (repo instanceof MavenArtifactRepository && repo.url != null) {
            def u = repo.url.toString()
            if (u.startsWith("https://repo.maven.apache.org/maven2") || u.startsWith("https://repo1.maven.org/maven2")) {
                repo.setUrl(mirrorUrl)
            }
        }
    }
}
beforeSettings { settings ->
    rewrite(settings.pluginManagement.repositories)
    rewrite(settings.dependencyResolutionManagement.repositories)
}
allprojects {
    rewrite(buildscript.repositories)
    rewrite(repositories)
}
EOF

# 7. 持久化非交互 shell 环境变量到 ~/.bashrc
touch "$HOME/.bashrc"
sed -i '/case \$- in/,/esac/d' "$HOME/.bashrc" 2>/dev/null || true
LIBCLANG_DIR="$(llvm-config --libdir)"
for line in \
  "export FFMPEG_DIR=\"$FFMPEG_PREFIX\"" \
  "export LIBCLANG_PATH=\"$LIBCLANG_DIR\"" \
  'export LD_LIBRARY_PATH="$FFMPEG_DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"' \
  "export ANDROID_NDK_HOME=\"$ANDROID_ROOT/ndk/$NDK_VERSION\""
do
  grep -qxF "$line" "$HOME/.bashrc" || echo "$line" >> "$HOME/.bashrc"
done
