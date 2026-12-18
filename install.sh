#!/bin/sh
# Voice Context one-line installer for macOS.
# Automatically prepares a private portable Node.js 22 LTS runtime if Node.js 20+
# is not already installed, registers the `voice-context` command on the user PATH
# (~/.voice-context/bin), then launches `npx --yes voice-context`.
#
# Usage:
#   curl -fsSL https://maaa2005.github.io/voice-context-support/install.sh | sh
#   curl -fsSL https://maaa2005.github.io/voice-context-support/install.sh | sh -s -- status
set -eu

LANG_CODE="${LC_ALL:-${LANG:-}}"
case "$LANG_CODE" in
  ja*|JA*) IS_JA=1 ;;
  *) IS_JA=0 ;;
esac

say() {
  if [ "$IS_JA" -eq 1 ]; then
    printf '%s\n' "$1"
  else
    printf '%s\n' "$2"
  fi
}

die() {
  if [ "$IS_JA" -eq 1 ]; then
    printf 'エラー: %s\n' "$1" >&2
  else
    printf 'Error: %s\n' "$2" >&2
  fi
  exit 1
}

OS="$(uname -s)"
case "$OS" in
  Darwin) ;;
  MINGW*|MSYS*|CYGWIN*)
    die \
      "WindowsではPowerShellを開いて次の1行を実行してください: irm https://maaa2005.github.io/voice-context-support/install.ps1 | iex" \
      "On Windows, open PowerShell and run: irm https://maaa2005.github.io/voice-context-support/install.ps1 | iex"
    ;;
  *)
    die \
      "このコマンドはMac専用です（検出されたOS: $OS）。" \
      "This installer is for macOS only (detected OS: $OS)."
    ;;
esac

RAW_ARCH="$(uname -m)"
case "$RAW_ARCH" in
  arm64|aarch64) NODE_ARCH="darwin-arm64" ;;
  x86_64) NODE_ARCH="darwin-x64" ;;
  *)
    die \
      "未対応のCPUアーキテクチャです: $RAW_ARCH" \
      "Unsupported CPU architecture: $RAW_ARCH"
    ;;
esac

node_major() {
  ver="$("$1" -v 2>/dev/null || true)"
  case "$ver" in
    v*)
      major="$(printf '%s' "$ver" | sed -E 's/^v([0-9]+)\..*$/\1/')"
      case "$major" in
        ''|*[!0-9]*) printf '0' ;;
        *) printf '%s' "$major" ;;
      esac
      ;;
    *) printf '0' ;;
  esac
}

if [ -z "${HOME:-}" ]; then
  die "ホームフォルダ（HOME）が見つかりません。" "HOME directory is not set."
fi

RUNTIME_ROOT="$HOME/.voice-context-runtime"
MANAGED_NODE_DIR="$RUNTIME_ROOT/node"
NODE_BIN_DIR=""

# Always validate managed runtime paths against symlinks before reusing or writing.
check_managed_links() {
  if [ -L "$RUNTIME_ROOT" ] || [ -L "$MANAGED_NODE_DIR" ] || [ -L "$MANAGED_NODE_DIR/bin" ] || [ -L "$MANAGED_NODE_DIR/bin/node" ]; then
    die \
      "$RUNTIME_ROOT 配下にシンボリックリンクがあるため中止しました。" \
      "Refusing to use symlinked runtime path under: $RUNTIME_ROOT"
  fi
}

# 1. Reuse system Node.js >= 20 if both node and npx are available.
if command -v node >/dev/null 2>&1 && command -v npx >/dev/null 2>&1; then
  SYS_NODE="$(command -v node)"
  if [ "$(node_major "$SYS_NODE")" -ge 20 ]; then
    NODE_BIN_DIR="$(dirname "$SYS_NODE")"
  fi
fi

# 2. Otherwise reuse our previously downloaded portable Node.js >= 20.
if [ -z "$NODE_BIN_DIR" ]; then
  check_managed_links
  if [ -x "$MANAGED_NODE_DIR/bin/node" ] && [ -x "$MANAGED_NODE_DIR/bin/npx" ]; then
    if [ "$(node_major "$MANAGED_NODE_DIR/bin/node")" -ge 20 ]; then
      NODE_BIN_DIR="$MANAGED_NODE_DIR/bin"
    fi
  fi
fi

# 3. Otherwise download official portable Node.js 22 LTS with SHA-256 verification.
if [ -z "$NODE_BIN_DIR" ]; then
  check_managed_links

  command -v curl >/dev/null 2>&1 || die "curl が見つかりません。" "curl is required."
  command -v tar >/dev/null 2>&1 || die "tar が見つかりません。" "tar is required."
  command -v shasum >/dev/null 2>&1 || die "shasum が見つかりません。" "shasum is required."

  mkdir -p "$RUNTIME_ROOT"
  chmod 700 "$RUNTIME_ROOT"

  say \
    "Node.js が入っていないため、自動で準備しています（初回のみ数十秒かかります）..." \
    "Node.js 20+ was not found. Preparing a private Node.js runtime (first time only)..."

  BASE_URL="https://nodejs.org/dist/latest-v22.x"
  TMP_DIR="$(mktemp -d "$RUNTIME_ROOT/.tmp-XXXXXX")"
  cleanup() {
    if [ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ]; then
      rm -rf "$TMP_DIR" 2>/dev/null || true
    fi
  }
  trap cleanup EXIT INT TERM

  SHASUMS_FILE="$TMP_DIR/SHASUMS256.txt"
  curl -fsSL "$BASE_URL/SHASUMS256.txt" -o "$SHASUMS_FILE" \
    || die "Node.js の配布情報を取得できませんでした。ネットワーク接続を確認してください。" \
           "Failed to fetch Node.js release metadata. Check your internet connection."

  MATCH_LINE="$(grep -E "  node-v22\.[0-9]+\.[0-9]+-${NODE_ARCH}\.tar\.gz$" "$SHASUMS_FILE" | head -n 1 || true)"
  if [ -z "$MATCH_LINE" ]; then
    die "このMac向けのNode.jsパッケージが見つかりませんでした。" "Could not find a matching Node.js package for $NODE_ARCH."
  fi

  EXPECTED_SHA="$(printf '%s' "$MATCH_LINE" | awk '{print $1}')"
  TARBALL_NAME="$(printf '%s' "$MATCH_LINE" | awk '{print $2}')"

  case "$EXPECTED_SHA" in
    *[!0-9a-fA-F]*|'') die "チェックサムの形式が不正です。" "Invalid checksum format." ;;
  esac
  if [ "${#EXPECTED_SHA}" -ne 64 ]; then
    die "チェックサムの長さが不正です。" "Invalid checksum length."
  fi
  case "$TARBALL_NAME" in
    node-v22.*-"$NODE_ARCH".tar.gz) ;;
    *) die "パッケージ名が不正です。" "Unexpected package filename." ;;
  esac

  TARBALL_PATH="$TMP_DIR/$TARBALL_NAME"
  curl -fsSL "$BASE_URL/$TARBALL_NAME" -o "$TARBALL_PATH" \
    || die "Node.js のダウンロードに失敗しました。" "Failed to download Node.js."

  ACTUAL_SHA="$(shasum -a 256 "$TARBALL_PATH" | awk '{print $1}')"
  if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
    die \
      "ダウンロードしたファイルの検証（SHA-256）に失敗しました。中止します。" \
      "SHA-256 verification failed for downloaded Node.js archive. Aborting."
  fi

  EXTRACT_DIR="$TMP_DIR/extract"
  mkdir -p "$EXTRACT_DIR"
  tar -xzf "$TARBALL_PATH" -C "$EXTRACT_DIR"

  EXTRACTED_ROOT="$EXTRACT_DIR/${TARBALL_NAME%.tar.gz}"
  if [ ! -x "$EXTRACTED_ROOT/bin/node" ] || [ ! -x "$EXTRACTED_ROOT/bin/npx" ]; then
    die "Node.js の展開に失敗しました。" "Failed to extract Node.js runtime."
  fi

  rm -rf "$MANAGED_NODE_DIR"
  mv "$EXTRACTED_ROOT" "$MANAGED_NODE_DIR"
  cleanup
  NODE_BIN_DIR="$MANAGED_NODE_DIR/bin"

  say "準備ができました。Voice Context を起動します..." "Runtime ready. Starting Voice Context..."
fi

# 4. Register the `voice-context` command so it also works from a new terminal
# without typing `npx`. Everything here is optional: a failure only prints a note
# and never stops the installation.
VC_HOME="$HOME/.voice-context"
VC_BIN="$VC_HOME/bin"
VC_WRAPPER="$VC_BIN/voice-context"
VC_PATH_MARK="# Voice Context: voice-context command"
VC_PATH_LINE='export PATH="$HOME/.voice-context/bin:$PATH"'
COMMAND_REGISTERED=0

# Pick the login-shell startup file of the user's shell (Terminal opens login shells).
profile_file() {
  case "${SHELL:-}" in
    */zsh) printf '%s' "${ZDOTDIR:-$HOME}/.zprofile" ;;
    */bash)
      # bash reads only the first of these that exists, so the line goes into that one;
      # a new .bash_profile would hide an existing .profile.
      for candidate in "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
        if [ -f "$candidate" ]; then
          printf '%s' "$candidate"
          return 0
        fi
      done
      printf '%s' "$HOME/.bash_profile"
      ;;
    *) printf '%s' "$HOME/.profile" ;;
  esac
}

write_wrapper() {
  # Never write through a link: it could point anywhere.
  for target in "$VC_HOME" "$VC_BIN" "$VC_WRAPPER"; do
    if [ -L "$target" ]; then
      return 1
    fi
  done
  (umask 077 && mkdir -p "$VC_BIN") || return 1
  tmp_wrapper="$(mktemp "$VC_BIN/.voice-context.XXXXXX")" || return 1
  cat > "$tmp_wrapper" <<'WRAPPER' || { rm -f "$tmp_wrapper"; return 1; }
#!/bin/sh
# voice-context command, written by the Voice Context installer.
# Runs the latest voice-context from the official npm registry using the private
# Node.js runtime the installer prepared, or any Node.js 20+ already installed.
set -eu
if [ -z "${HOME:-}" ]; then
  echo "voice-context: HOME is not set. / HOME が見つかりません。" >&2
  exit 1
fi
NPX_BIN=""
RUNTIME_BIN="$HOME/.voice-context-runtime/node/bin"
if [ -x "$RUNTIME_BIN/node" ] && [ -x "$RUNTIME_BIN/npx" ]; then
  PATH="$RUNTIME_BIN:$PATH"
  NPX_BIN="$RUNTIME_BIN/npx"
elif command -v node >/dev/null 2>&1 && command -v npx >/dev/null 2>&1; then
  major="$(node -v 2>/dev/null | sed -E 's/^v([0-9]+)\..*$/\1/')"
  case "$major" in ''|*[!0-9]*) major=0 ;; esac
  if [ "$major" -ge 20 ]; then
    NPX_BIN="$(command -v npx)"
  fi
fi
if [ -z "$NPX_BIN" ]; then
  echo "voice-context: Node.js 20+ was not found. Run the installer again: curl -fsSL https://maaa2005.github.io/voice-context-support/install.sh | sh" >&2
  echo "voice-context: Node.js 20 以上が見つかりません。上の1行をもう一度実行してください。" >&2
  exit 1
fi
# This command's own folder is taken off PATH so that nothing can ever call it again by name.
CLEAN_PATH=""
OLD_IFS="$IFS"
IFS=:
for dir in $PATH; do
  if [ "$dir" != "$HOME/.voice-context/bin" ]; then
    CLEAN_PATH="${CLEAN_PATH:+$CLEAN_PATH:}$dir"
  fi
done
IFS="$OLD_IFS"
PATH="$CLEAN_PATH"
export PATH
cd "$HOME"
exec "$NPX_BIN" --yes --registry=https://registry.npmjs.org voice-context "$@"
WRAPPER
  chmod 755 "$tmp_wrapper" || { rm -f "$tmp_wrapper"; return 1; }
  mv -f "$tmp_wrapper" "$VC_WRAPPER" || { rm -f "$tmp_wrapper"; return 1; }
  return 0
}

# Adds the PATH line once (a second run finds it and adds nothing). A startup file that is a
# link (often a dotfiles manager's) is never written through: it returns 2 and the user is told
# the line to add by hand.
register_path() {
  rc_file="$(profile_file)"
  if [ -L "$rc_file" ]; then
    return 2
  fi
  if [ -f "$rc_file" ] && grep -qF -e "$VC_PATH_LINE" "$rc_file"; then
    return 0
  fi
  printf '\n%s\n%s\n' "$VC_PATH_MARK" "$VC_PATH_LINE" >> "$rc_file" || return 1
  return 0
}

REGISTER_STATUS=0
if write_wrapper; then
  register_path || REGISTER_STATUS=$?
  if [ "$REGISTER_STATUS" -eq 0 ]; then
    COMMAND_REGISTERED=1
  else
    say \
      "メモ: PATH の設定ファイル（$(profile_file)）には書き込めませんでした（インストールは続けます）。voice-context を使うには、次の1行を自分で設定ファイルに足してください: $VC_PATH_LINE" \
      "Note: could not write the PATH line to your startup file ($(profile_file)); the installation continues. To use voice-context, add this line to it yourself: $VC_PATH_LINE"
  fi
else
  say \
    "メモ: voice-context コマンドの登録はできませんでした（インストールは続けます）。後で npx voice-context と入力しても同じです。" \
    "Note: could not register the voice-context command (the installation continues). npx voice-context works the same."
fi

# Run from HOME against the official npm registry so local project files or .npmrc are never picked up.
cd "$HOME"
export PATH="$NODE_BIN_DIR:$PATH"
NPX_BIN="$NODE_BIN_DIR/npx"
if [ ! -x "$NPX_BIN" ]; then
  NPX_BIN="$(command -v npx)"
fi

# Ctrl-C stops voice-context itself; this script then still prints the closing note.
trap ':' INT
STATUS=0
if ( : < /dev/tty ) 2>/dev/null; then
  "$NPX_BIN" --yes --registry=https://registry.npmjs.org voice-context "$@" < /dev/tty || STATUS=$?
else
  "$NPX_BIN" --yes --registry=https://registry.npmjs.org voice-context "$@" < /dev/null || STATUS=$?
fi

if [ "$COMMAND_REGISTERED" -eq 1 ]; then
  say \
    "次回から: 新しいターミナルを開くと「voice-context status」「voice-context pair」などが使えます（いま開いている窓では、まだ使えません）。" \
    "From now on: open a new Terminal window and use \"voice-context status\", \"voice-context pair\" and so on (this window cannot use them yet)."
fi
exit "$STATUS"
