#!/usr/bin/env sh
set -e

__BINNAME="$0"
__FILE="$(readlink -f -- "$0")"
__DIR="$(dirname -- "$__FILE")"

TARGET_FILE='target.sh'
G_DEPS="stow sops"
_G_DOC_PARAMS=''

# Current recipe and its variant on stacks.
_G_TARGET=''
_G_VARIANT=''

# XDG defaults
export XDG_DATA_HOME="${XDG_DATA_HOME:-"$HOME/.local/share"}"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-"$HOME/.config"}"
export XDG_STATE_HOME="${XDG_STATE_HOME:-"$HOME/.local/state"}"

ESC=$(printf '\033')
BOLD="${ESC}[1m"
RESET="${ESC}[0m"
RED="${ESC}[31m"
CYAN="${ESC}[36m"
YELLOW="${ESC}[33m"
WHITE="${ESC}[37m"
GRAY="${ESC}[90m"

# HELPERS
# ------

pad_right() {
  str=$1
  width=$2
  padchar=${3:-" "} # default to space if not provided

  while [ "${#str}" -lt "$width" ]; do
    str="$str$padchar"
  done
  printf "%s" "$str"
}

die() {
  printf "%s%sError:%s %s%s%s\n" "$BOLD" "$RED" "$RESET" "$BOLD" "$WHITE" "$1" >&2
  exit 1
}

notify_err() {
  printf "%s%sError:%s %s%s%s%s\n" "$BOLD" "$RED" "$RESET" "$BOLD" "$WHITE" "$1" "$RESET" >&2
}

notify_step() {
  printf "%s%s:: %s%s\n" "$BOLD" "$WHITE" "$*" "$RESET"
}

notify_info() {
  printf "%s%sNOTE:%s %s\n" "$BOLD" "$CYAN" "$RESET" "$*"
}

notify_warn() {
  printf "%s%sWARNING:%s %s%s%s%s\n" "$BOLD" "$YELLOW" "$RESET" "$BOLD" "$WHITE" "$*" "$RESET"
}

debug_log() {
  if [ -n "$DEBUG" ]; then
    printf "%s[dbg] %s%s\n" "$GRAY" "$*" "$RESET" >&2
  fi
}

assert_in_target() {
  if [ -z "$CURRENT_TARGET" ]; then
    die 'should be inside a target'
  fi
}

assert_command() {
  if ! command -v "$1" >/dev/null 2>&1; then
    die "$1 is not installed"
    return
  fi
}

assert_def() {
  if [ -z "$1" ]; then
    die "$2"
  fi
}

command_exists() {
  if ! command -v "$1" >/dev/null 2>&1; then
    return 1
  fi

  return 0
}

# __files_equal - check if two regular files exist and have identical contents.
# @param $1 source file path
# @param $2 destination file path
__files_equal() {
  if [ -z "$1" ] || [ -z "$2" ]; then
    return 1
  fi

  if [ ! -f "$1" ] || [ ! -f "$2" ]; then
    return 1
  fi

  if cmp -s -- "$1" "$2" 2>/dev/null; then
    return 0
  fi

  return 1
}

# __symlink_valid - check if path is a symlink pointing to an existing target.
# Optionally verifies that it resolves to the same file as $2.
# @param $1 symlink path
# @param $2 optional expected target path
__symlink_valid() {
  if [ -z "$1" ] || [ ! -L "$1" ] || [ ! -e "$1" ]; then
    return 1
  fi

  if [ -n "$2" ] && ! [ "$1" -ef "$2" ]; then
    return 1
  fi

  return 0
}

# __symlink_broken - check if path is a broken symlink (target does not exist).
# @param $1 symlink path
__symlink_broken() {
  if [ -n "$1" ] && [ -L "$1" ] && [ ! -e "$1" ]; then
    return 0
  fi

  return 1
}

__STACK_EMPTY_VAR='-'

# Push a value onto the stack
# @param $1 var_name
# @param $2 value
stack_push() {
  stack_var="$1"
  value="$2"

  #HACK: shell skips empty entries. Use placeholder
  if [ -z "$value" ]; then
    value="$__STACK_EMPTY_VAR"
  fi

  eval "current_stack=\$$stack_var"
  if [ -z "$current_stack" ]; then
    eval "$stack_var=\"\$value\""
  else
    eval "$stack_var=\"\$current_stack,\$value\""
  fi
}

# Peek at the last value without removing it
# @param $1 var_name
stack_peek() {
  stack_var="$1"
  eval "current_stack=\$$stack_var"

  if [ -z "$current_stack" ] && [ "$(eval "echo \"\$$stack_var\"")" = "" ]; then
    return
  fi

  # Save IFS and set to comma
  old_ifs="$IFS"
  IFS=','

  # Get the last element
  last=""
  for item in $current_stack; do
    last="$item"
  done

  IFS="$old_ifs"
  if [ "$last" = "$__STACK_EMPTY_VAR" ]; then
    last=''
  fi

  echo "$last"
}

# Pop the last value from the stack
# @param $1 var_name
# @param $2 is_ret
stack_pop() {
  stack_var="$1"
  is_ret="$2"
  eval "current_stack=\$$stack_var"

  if [ -z "$current_stack" ] && [ "$(eval "echo \"\$$stack_var\"")" = "" ]; then
    return 1
  fi

  # Save IFS and set to comma
  old_ifs="$IFS"
  IFS=','

  # Count elements and get last
  count=0
  last=""
  for item in $current_stack; do
    count=$((count + 1))
    last="$item"
  done

  # Rebuild stack without last element
  new_stack=""
  i=0
  for item in $current_stack; do
    i=$((i + 1))
    if [ $i -lt $count ]; then
      if [ -z "$new_stack" ]; then
        new_stack="$item"
      else
        new_stack="$new_stack,$item"
      fi
    fi
  done

  IFS="$old_ifs"
  eval "$stack_var=\"\$new_stack\""
  if [ -n "$is_ret" ] && [ "$last" != "$__STACK_EMPTY_VAR" ]; then
    echo "$last"
  fi
}

current_target() {
  stack_peek '_G_TARGET'
}

current_variant() {
  stack_peek '_G_VARIANT'
}

# Target Functions
# ----------------

#-- Stow wrappers --

link_dot() {
  __private_stow 'link_dot' "$HOME" "$pkg" --dotfiles
}

link_home() {
  dst="$HOME"
  pkg="$1"
  if [ -n "$2" ]; then
    dst="$HOME/$1"
    pkg="$2"
    mkdir -p "$dst"
  fi

  __private_stow 'link_home' "$dst" "$pkg"
}

link_local_bin() {
  bindir="$HOME/.local/bin"
  mkdir -p "$bindir"
  __private_stow 'link_local_bin' "$bindir" "$1"
}

# link_xdg_config - stow a directory to "$XDG_CONFIG_HOME" (default: ~/.config)
# Usage:
#   link_xdg_config <src_dir> - Link files in a dir to $XDG_CONFIG_HOME
#   link_xdg_config <dst_dir> <src_dir> - Link files in a dir to $XDG_CONFIG_HOME/dst_dir
link_xdg_config() {
  src_dir="$1"
  bind_dir="$XDG_CONFIG_HOME"
  if [ -n "$2" ]; then
    bind_dir="$bind_dir/$1"
    src_dir="$2"
  fi

  __private_stow 'link_xdg_config' "$bind_dir" "$src_dir"
}

# link_xdg_data - stow a directory to "$XDG_DATA_HOME" (default: ~/.local/share)
# Usage:
#   link_xdg_data <src_dir> - Link files in a dir to $XDG_DATA_HOME
#   link_xdg_data <dst_dir> <src_dir> - Link files in a dir to $XDG_DATA_HOME/dst_dir
link_xdg_data() {
  src_dir="$1"
  bind_dir="$XDG_DATA_HOME"
  if [ -n "$2" ]; then
    bind_dir="$bind_dir/$1"
    src_dir="$2"
  fi

  __private_stow 'link_xdg_data' "$bind_dir" "$src_dir"
}

link_xdg_state() {
  __private_stow 'link_xdg_state' "$XDG_STATE_HOME" "$1"
}

# link_systemd_user - symlink systemd user units to "$XDG_CONFIG_HOME/systemd/user"
# Runs `systemctl --user daemon-reload` when unit symlinks are added or removed.
# Usage:
#   link_systemd_user [src_dir] - Link files in a dir to $XDG_CONFIG_HOME/systemd/user (default: systemd)
link_systemd_user() {
  assert_in_target
  src_dirname="${1:-systemd}"
  src_dir="$__DIR/$CURRENT_TARGET/$src_dirname"
  if [ ! -d "$src_dir" ]; then
    die "link_systemd_user: directory '$src_dir' doesn't exist"
  fi

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  dst_dir="$XDG_CONFIG_HOME/systemd/user"
  changed=0

  if [ -n "$G_REVERT" ]; then
    notify_step "Removing '$CURRENT_TARGET/$src_dirname' systemd user units..."
    for f in "$src_dir"/*; do
      [ -f "$f" ] || continue
      dst="$dst_dir/$(basename "$f")"
      if __symlink_valid "$dst" "$f"; then
        rm -v "$dst"
        changed=1
      fi
    done
  else
    notify_step "Symlink systemd user units from '$CURRENT_TARGET/$src_dirname' to '$dst_dir' ..."
    mkdir -p "$dst_dir"
    for f in "$src_dir"/*; do
      [ -f "$f" ] || continue
      dst="$dst_dir/$(basename "$f")"

      if __symlink_valid "$dst" "$f"; then
        debug_log "link_systemd_user: '$dst' already linked, skip"
        continue
      fi

      if __symlink_broken "$dst"; then
        notify_warn "link_systemd_user: removing broken symlink '$dst'"
        rm -v "$dst"
      elif [ -e "$dst" ] || [ -L "$dst" ]; then
        die "link_systemd_user: destination '$dst' already exists"
      fi

      ln -sv "$f" "$dst"
      changed=1
    done
  fi

  if [ "$changed" -eq 0 ]; then
    debug_log "link_systemd_user: no unit links changed, skip daemon-reload"
    return
  fi

  if ! command_exists 'systemctl'; then
    debug_log "link_systemd_user: systemctl not found, skip daemon-reload"
    return
  fi

  notify_step "Reloading systemd user daemon..."
  systemctl --user daemon-reload
}

# @param $1 operation name
# @param $2 dest path
# @param $3 target package (target/package)
# @param $4 raw stow opts
__private_stow() {
  assert_in_target
  assert_def "$2" "$1: missing dir name"
  assert_def "$3" "$1: missing package name"

  dst="$2"
  pkg="$3"
  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    notify_step "Removing '$CURRENT_TARGET/$pkg' symlinks..."
    __private_stow_unlink "$1" "$dst" "$pkg"
    return
  fi

  notify_step "Symlink item from '$CURRENT_TARGET/$pkg' to '$dst' ..."
  __private_stow_link "$1" "$dst" "$pkg"
}

# @param $1 operation name
# @param $2 dest path
# @param $3 target package (target/package)
# @param $4 raw stow opts
__private_stow_link() {
  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  assert_command stow
  mkdir -p "$2"

  recipes_dir="$__DIR/$CURRENT_TARGET"
  cmd="stow -v -t '$2' -d '$recipes_dir' '$3' $4"
  echo "$cmd"
  sh -c "$cmd"
}

# @param $1 operation name
# @param $2 dest path
# @param $3 target package (target/package)
# @param $4 raw stow opts
__private_stow_unlink() {
  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  assert_command stow
  if [ ! -d "$1" ]; then
    return
  fi

  recipes_dir="$CURRENT_TARGET"
  if [ ! -d "$recipes_dir/$3" ]; then
    die "$1: directory '$recipes_dir/$3' doesn't exist"
  fi

  stow -v -D -t "$2" -d "$recipes_dir" "$3" "$4"
}

# -- Package managers --

__private_assert_archlinux() {
  case "$G_DISTRO" in
  'arch' | 'archarm') ;;
  *)
    die "'$1' action is supported only when running inside ArchLinux systems."
    ;;
  esac
}

# install_root - Install system root directories (e.g. /etc)
# Optionally, takes a directory name as a source.
#
# Note: contrary to 'link_*' commands, this replaces original files if they're exist.
# Make sure to backup existing files first!
#
# Examples:
#   install_root       - Links target_dir/root
#   install_root foo   - Links target_dir/foo
#
# To handle a post-install or revert, define a hook "hook_<target_name>_install_root". For example:
#
#   hook_darwin_install_root() {
#     if [ -n "$G_REVERT" ]; then
#       ... Rollback logic ...
#     else
#       ... Post-install logic ...
#     fi
#   }
#
#   install_root
#
install_root() {
  src_dirname="${1:-root}"
  src_dir="$CURRENT_TARGET/$src_dirname"
  if [ ! -d "$src_dir" ]; then
    die "install_root: directory '$src_dir' doesn't exist"
  fi

  if [ -n "$G_DRY_RUN" ] && [ -z "$G_DRY_RUN_VERBOSE" ]; then
    return
  fi

  _install_root_changed=0
  if [ -n "$G_REVERT" ]; then
    __install_root_revert "$src_dir"
  else
    __install_root_install "$src_dir"
  fi

  if [ "$_install_root_changed" -eq 0 ]; then
    debug_log "install_root: no files changed, skip hook call"
    return
  fi

  hook_func_name="hook_${CURRENT_TARGET}_install_root"
  if ! command -v "$hook_func_name" >/dev/null 2>&1; then
    debug_log "install_root: $hook_func_name is undefined, skip hook call"
    return
  fi

  if [ -n "$G_DRY_RUN" ]; then
    notify_info "install_root: hook call is skipped in dry-run mode."
    return
  fi

  notify_step "Running post-install hook..."
  if ! "$hook_func_name"; then
    notify_err "Hook '$hook_func_name' returned an error"
  fi
}

__install_root_install() {
  src_dir="$1"
  notify_step "Copying system files..."
  files="$(find "$src_dir" -type f)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    dst="${f#"$src_dir"}"
    src="$(realpath "$f")"

    if __files_equal "$src" "$dst"; then
      debug_log "install_root: '$dst' is up to date, skip"
      continue
    fi

    _install_root_changed=1
    if [ -n "$G_DRY_RUN" ]; then
      echo "$src -> $dst"
      continue
    fi

    sudo mkdir -pv "$(dirname "$dst")"
    if [ -f "$dst" ]; then
      debug_log "install_root: remove '$dst'"
      sudo rm "$dst"
    fi

    sudo cp -v "$src" "$dst"
  done <<EOF
$files
EOF

  if [ "$_install_root_changed" -eq 0 ]; then
    notify_info "install_root: all files are up to date, skip"
  fi
}

__install_root_revert() {
  src_dir="$1"
  notify_step "Removing copied system files..."
  files="$(find "$src_dir" -type f)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    dst="${f#"$src_dir"}"
    if [ ! -f "$dst" ]; then
      continue
    fi

    _install_root_changed=1
    if [ -n "$G_DRY_RUN" ]; then
      echo "$dst"
      continue
    fi

    sudo rm -v "$dst"
  done <<EOF
$files
EOF
}

# brewfile - Install brew packages from file
brewfile() {
  assert_in_target
  assert_def "$1" "brewfile: missing package name"

  fp="$__DIR/$CURRENT_TARGET/$1"
  if [ ! -f "$fp" ]; then
    die "brewfile: cannot read packages file '$fp'"
  fi

  if ! command_exists 'brew'; then
    die 'Homebrew is not installed'
  fi

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    notify_info "brewfile: revert not supported this action"
    return
  fi

  brew bundle --file="$fp"
}

# __private_read_pkglist - Read packages list file
# Args:
# $1 - File path
__private_read_pkglist() {
  grep -v '^[[:space:]]*#' "$1" |          # remove comment lines
    grep -v '^[[:space:]]*$' |             # remove empty lines
    tr '\n' ' ' | sed 's/[[:space:]]\+$//' # join into single line, trim trailing space
}

# aptfile - Install packages from a file using apt package manager.
#
# Note: on Termux, `pkg` tool is used.
aptfile() {
  assert_in_target
  assert_def "$1" "aptfile: missing package list file"

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  # On Termux (Android): Run rootless 'pkg' wrapper
  # On real Linux: Run classic 'sudo apt'.
  pkgmgr='apt'
  verb='sudo'
  if [ "$G_DISTRO" = 'android' ]; then
    pkgmgr='pkg'
    verb=''
  fi

  if ! command_exists "$pkgmgr"; then
    die 'aptfile: APT package manager not available. Are you running in Debian-based distro?'
  fi

  fp="$__DIR/$CURRENT_TARGET/$1"
  if [ ! -f "$fp" ]; then
    die "aptfile: cannot read packages file '$fp'"
  fi

  if [ -n "$G_REVERT" ]; then
    notify_info 'aptfile: revert not supported this action'
    return
  fi

  debug_log "aptfile: read $fp"
  packages=$(__private_read_pkglist "$fp")
  debug_log "aptfile: pkgs - $packages"

  count=0
  missing=""
  for pkg in $packages; do
    if ! dpkg -s "$pkg" >/dev/null 2>&1; then
      missing="$missing $pkg"
      count=$((count + 1))
    fi
  done

  if [ -z "$missing" ]; then
    notify_info 'aptfile: no packages to install, skip'
    return
  fi

  notify_step "Installing $count package(s) using '$pkgmgr'..."
  install_cmd="$pkgmgr install -y --no-upgrade $missing"
  if [ -n "$verb" ]; then
    install_cmd="$verb $install_cmd"
  fi

  debug_log "aptfile: cmd - $install_cmd"
  if ! eval "$install_cmd"; then
    die "Failed to install packages using '$pkgmgr'"
  fi
}

# aurpkg - Clone and install Arch package from AUR
# Used to install aur helper, such as yay or paru.
#
# Note: use aurfile to install packages from AUR using a helper.
#
# Support: works only in Arch Linux, and other pacman-based distros.
AUR_URL_TEMPLATE="${AUR_URL_TEMPLATE:-https://aur.archlinux.org/%s.git}"
aurpkg() {
  assert_in_target
  assert_def "$1" "aurpkg: missing package name"
  __private_assert_archlinux 'aurpkg'
  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    notify_info "aurpkg: revert not supported this action"
    return
  fi

  not_installed=$(pacman -T -- "$@" || :)
  if [ -z "$not_installed" ]; then
    notify_info 'aurpkg: packages already installed, skip.'
    return
  fi

  if ! command_exists 'git'; then
    notify_info 'git is not installed, installing...'
    sudo pacman -S git
  fi

  oldwd="$PWD"
  debug_log "aurpkg: not installed: '$(printf "$not_installed" | tr '\n' ', ')'"
  for pkg in $not_installed; do
    notify_step "Downloading package '$pkg' from AUR..."

    clonedir="$(mktemp -d)"
    aururl=$(printf "$AUR_URL_TEMPLATE" "$pkg")
    debug_log "aurpkg: clone '$aururl' into '$clonedir'"

    if ! git clone "$aururl" "$clonedir"; then
      die "failed to clone '$aururl'"
    fi

    if [ ! -f "$clonedir/PKGBUILD" ]; then
      cd "$oldwd"
      rm -rf "$clonedir"
      die "package '$pkg' doesn't exist on AUR (PKGBUILD not found)"
    fi

    notify_step "Building package '$pkg'..."
    cd "$clonedir"
    if ! makepkg -si; then
      cd "$oldwd"
      rm -rf "$clonedir"
      die "failed to install AUR package '$pkg'"
    fi

    cd "$oldwd"
    rm -rf "$clonedir"
    unset clonedir
  done
}

# pacmanfile - Install Arch packages from a text file
#
# Support: works only in Arch Linux, and other pacman-based distros.
pacmanfile() {
  assert_in_target
  assert_def "$1" "pacmanfile: missing package list file"
  __private_assert_archlinux 'pacmanfile'

  fp="$__DIR/$CURRENT_TARGET/$1"
  if [ ! -f "$fp" ]; then
    die "pacmanfile: cannot read Pacman packages file '$fp'"
  fi

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    notify_info "pacmanfile: revert not supported this action"
    return
  fi

  debug_log "pacmanfile: read $fp"
  packages=$(__private_read_pkglist "$fp")
  pkgcount=$(printf '%s\n' "$packages" | tr ' ' '\n' | grep -v '^$' | wc -l)
  debug_log "pacmanfile: pkgs - $packages"

  if [ "$pkgcount" -le 0 ]; then
    notify_info "pacmanfile: empty packages list, skip."
    return
  fi

  verb='package'
  if [ "$pkgcount" -gt 1 ]; then
    verb="${verb}s"
  fi

  notify_step "Installing $pkgcount pacman $verb from '$fp'..."
  sudo pacman -S $packages --needed --noconfirm || {
    die 'failed to install packages, command returned an error'
  }
}

_G_AUR_HELPER=''
_G_AUR_HELPERS='yay paru yaourt'

__private_init_aurhelper() {
  if [ -n "$_G_AUR_HELPER" ]; then
    debug_log "aur: using AUR helper '$pkg'"
    return
  fi

  for pkg in $_G_AUR_HELPERS; do
    if command_exists "$pkg"; then
      debug_log "aur: detected AUR helper '$pkg'"
      _G_AUR_HELPER="$pkg"
      return
    fi
  done

  die "Failed to find AUR helper. Install one of following helpers using 'aurpkg' directive: $_G_AUR_HELPERS"
}

# aurfile - Install AUR packages from a file.
#
# @param $1 text file with list of packages.
#
# Note: this requires a working aur helper to be installed.
# Use `aurpkg` to install AUR helper (e.g.: `aurpkg yay`).
#
# Support: works only in Arch Linux, and other pacman-based distros.
aurfile() {
  assert_in_target
  assert_def "$1" "aurfile: missing package list file"
  __private_assert_archlinux 'aurfile'
  __private_init_aurhelper

  fp="$__DIR/$CURRENT_TARGET/$1"
  if [ ! -f "$fp" ]; then
    die "aurfile: cannot read packages file '$fp'"
  fi

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    notify_info "aurfile: revert not supported this action"
    return
  fi

  debug_log "aurfile: read $fp"
  packages=$(__private_read_pkglist "$fp")
  pkgcount=$(printf '%s\n' "$packages" | tr ' ' '\n' | grep -v '^$' | wc -l)
  debug_log "aurfile: pkgs - $packages"

  if [ "$pkgcount" -le 0 ]; then
    notify_info "aurfile: empty packages list, skip."
    return
  fi

  verb='package'
  if [ "$pkgcount" -gt 1 ]; then
    verb="${verb}s"
  fi

  notify_step "Installing $pkgcount AUR $verb from '$fp'..."
  "$_G_AUR_HELPER" -S $packages --needed --noconfirm || {
    die 'failed to install packages, command returned an error'
  }
}

# -- SOPS --

# Decrypts SOPS encrypted file.
#
# Second parameter is destination filename.
#
# Usage:
#   sops_decrypt 'filename.enc' 'dest'
#   sops_decrypt 'filename.enc' 'dest'
sops_decrypt() {
  assert_def "$1" 'source file name is required'
  assert_def "$2" 'destination file path is required'

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    notify_step "Removing encrypted file '$2'..."
    rm -f "$2"
    return
  fi

  src_file="$__DIR/$CURRENT_TARGET/$1"
  notify_step "Decrypting '$1' -> '$2'..."
  if [ ! -f "$src_file" ]; then
    die "sops_decrypt: file '$src_file' doesn't exist"
  fi

  parentdir="$(dirname "$2")"
  if [ ! -d "$parentdir" ]; then
    mkdir -p -v "$parentdir"
  fi

  rm -f "$2"
  GPG_TTY=$(tty) sops --decrypt "$src_file" >"$2"
}

# Appends a line to a file if line doesn't exist.
#
# Usage:
#   file_append_once 'filename' 'some line'
file_append_once() {
  assert_def "$1" 'file path is required'
  assert_def "$2" 'missing contents'

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    # TODO: implement revert
    notify_warn 'file_append_once: revert is not implemented yet'
    return
  fi

  notify_step "Updating file '$1'..."
  parentdir="$(dirname "$1")"

  if [ ! -d "$parentdir" ]; then
    mkdir -p -v "$parentdir"
  fi

  if grep -q "$ssh_include" ~/.ssh/config; then
    notify_info 'File is already updated, skip'
    return
  fi

  echo "$2" >>"$1"
}

# Adds an include into SSH config file ($HOME/.ssh/config).
#
# Usage:
#   ssh_config_include path
ssh_config_include() {
  assert_def "$1" 'file path is required'

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  # Replace $HOME to have conflg flexible
  rel_include_path="$(printf '%s\n' "$1" | sed "s|^$HOME|~|")"
  ssh_include="Include \"$rel_include_path\""

  if [ -n "$G_REVERT" ]; then
    # TODO: implement revert
    notify_warn 'ssh_config_include: revert is not implemented yet'
    return
  fi

  file_append_once "$HOME/.ssh/config" "$ssh_include"
}

# -- Core --

# @param $1 target
require() {
  assert_in_target
  if [ "$#" -eq 0 ]; then
    die 'require: missing target'
  fi

  while [ $# -gt 0 ]; do
    target_name="$(__private_parse_target_name "$1")"
    target_variant="$(__private_parse_target_variant "$1")"
    target_file="$__DIR/$target_name/$TARGET_FILE"
    shift

    if [ ! -f "$target_file" ]; then
      die "require: '$target_file' doesn't exist"
      return
    fi

    if [ -n "$G_DRY_RUN" ]; then
      _DOC_EXTENDS="$_DOC_EXTENDS $target_name"
      return
    fi

    notify_step "Processing parent target '$target_name' ..."
    __private_eval_target "$target_name" "$target_variant" 1
  done
}

# param - declare a recipe input parameter
# @param $1 - Paramerer
# @param $* - Options in format 'key:value'
param() {
  assert_in_target
  assert_def "$1" 'param: missing name'

  param_name="$1"
  shift

  descr="Set $param_name parameter"
  doc_validate=''
  param_required=''
  param_defaults=''

  debug_log "param: parse $param_name"
  for param in "$@"; do
    key="${param%%:*}"
    val="${param#*:}"

    debug_log "param: Name=$param_name; Opt='$key'; Val='$val';"
    case "$key" in
    description)
      descr="$val"
      ;;
    required)
      param_required='1'
      ;;
    validate)
      doc_validate="$val"
      ;;
    default)
      param_defaults="$val"
      ;;
    *)
      die "param: unsupported option - $key"
      ;;
    esac
  done

  if [ -n "$param_defaults" ] && [ -n "$param_required" ]; then
    notify_warn "param '$param_name' - option 'required' has no effect when default value is defined."
  fi

  # TODO: dedup
  if [ -n "$G_DRY_RUN" ]; then
    # Just assembly doc
    if [ -n "$doc_validate" ]; then
      descr="$descr ($doc_validate)"
    fi
    if [ -n "$param_defaults" ]; then
      descr="$descr (default: '$param_defaults')"
    fi
    if [ -n "$param_required" ]; then
      descr="$descr (required)"
    fi

    if [ -n "$_G_DOC_PARAMS" ]; then
      _G_DOC_PARAMS="$_G_DOC_PARAMS;"
    fi

    _G_DOC_PARAMS="${_G_DOC_PARAMS}${param_name}=${descr}"
    _G_TARGET_EXPECT_FLAGS="$_G_TARGET_EXPECT_FLAGS $param_name"
    return
  fi

  # If inside target - check if var is supplied
  # Check if there are validation requirements
  param_value=$(__get_flag_val "$param_name")
  if [ -n "$param_required" ]; then
    assert_def "$param_value" "flag '--$param_name' is required. See '$__BINNAME info $CURRENT_TARGET' for documentation."
  fi

  __private_validate_oneof "$param_name" "$param_value" "$doc_validate"

  if [ -n "$doc_oneof" ]; then
    eval "__G_PARAM_SPEC_${param_name}_ONEOF='$doc_oneof'"
  fi

  if [ -n "$param_required" ]; then
    eval "__G_PARAM_SPEC_${param_name}_REQUIRED='$doc_oneof'"
  fi
}

# get_param - return value of parameter declared using 'param' keyword.
# @param $1 name
get_param() {
  assert_def "$1" 'get_param: missing param name'
  __get_flag_val "$1"
}

# has_param - checks whetner parameter is defined.
# @param $1 name
has_param() {
  assert_def "$1" 'has_param: missing param name'
  echo "has_param: $1 V=$(__get_flag_val "$1")"
  if [ -n "$(__get_flag_val "$1")" ]; then
    return 0
  fi

  return 1
}

# @param $1 key
# @param $2 value
# @param $3 rule
__private_validate_oneof() {
  if [ -z "$3" ]; then
    debug_log "param.validate: no rules for param '$1'"
    return
  fi

  debug_log "param.validate: TEST '$1' Val='$2' Rule='$3'"
  if echo "$2" | grep -qE "^($3)$"; then
    return
  fi

  debug_log "param.validate: OK '$1'"
  die "invalid value of flag '--$1': value '$2' doesn't match rule '$3'"
}

# step - Run function as a part of target process.
# @param $1 func_name
# @param $2 optional, flag or var name
step() {
  assert_in_target
  assert_def "$1" 'step: missing function name'

  func_name="$1"
  binding="$2"

  if [ -n "$binding" ]; then
    __private_step_with_flag "$func_name" "$binding"
    return
  fi

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  if [ -n "$G_REVERT" ]; then
    rollback_func="$1_rollback"
    if ! command -v "$rollback_func" >/dev/null 2>&1; then
      notify_warn "missing rollback function for $func_name. Implement $rollback_func to support rollback."
      return
    fi

    notify_step "Rollback step '$func_name'..."
    func_name="$rollback_func"
  else
    notify_step "Running step '$func_name' ..."
  fi

  "$func_name" "$CURRENT_TARGET"
}

__private_step_with_flag() {
  assert_in_target
  func_name="$1"
  bind_opt="$(printf '%s' "$2" | cut -d':' -f1)"
  bind_val="$(printf '%s' "$2" | cut -d':' -f2)"
  assert_def "$func_name" 'step: missing func name'
  assert_def "$bind_opt" 'step: missing binding option'
  assert_def "$bind_val" 'step: missing binding value'
  if [ "$bind_opt" != 'flag' ]; then
    die "step: unsupported step binding: $bind_opt (at '$2')"
  fi

  if [ -n "$G_DRY_RUN" ]; then
    # Just assembly doc
    _DOC_FLAGS="$_DOC_FLAGS $bind_val:$func_name"
    _TARGET_EXPECT_FLAGS="$_TARGET_EXPECT_FLAGS $bind_val"
    return
  fi

  debug_log "condition: $func_name - flag:'$bind_val'"
  if ! __is_flag_defined "$bind_val" && ! __is_flag_defined 'all'; then
    notify_info "step '$func_name' skipped as $bind_opt --$bind_val is missing"
    return
  fi

  if [ -n "$G_REVERT" ]; then
    rollback_func="${func_name}_rollback"
    if ! command -v "$rollback_func" >/dev/null 2>&1; then
      notify_warn "missing rollback function for $func_name. Implement $rollback_func to support rollback."
      return
    fi

    notify_step "Rollback step '$func_name'..."
    func_name="$rollback_func"
  else
    notify_step "Running step '$func_name' ..."
  fi

  "$func_name" "$flag_value"
  unset flag_value
}

__EXPAND_TPL_AWK_SCRIPT=$(
  cat <<EOF
BEGIN { %s }
{
    for (k in v)
        gsub("{{" k "}}", v[k])
    print
}
EOF
)

# expand_template - Takes input template file and processes into output file.
# Accepts key-value pair of variables to expand in a template.
#
# Example:
#   expand_template 'config.tpl' "$XDG_CONFIG_HOME/config.txt" 'foo=bar' 'bar=baz'
#
# @param $1 source_file
# @param $2 target_file
# @param $@ key-value pair of variables and values.
expand_template() {
  assert_in_target
  assert_def "$1" 'expand_template: missing template file name'
  assert_def "$2" 'expand_template: missing destination file name'
  tpl_file="$__DIR/$CURRENT_TARGET/$1"
  dst_file="$2"
  shift 2

  if [ ! -f "$tpl_file" ]; then
    die "expand_template: source template file doesn't exist - '$tpl_file'"
  fi

  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  varlist=''
  for kv in "$@"; do
    case "$kv" in
    *=*)
      k="${kv%%=*}"
      v="${kv#*=}"

      v=$(printf '%s\n' "$v" | sed 's/\\/\\\\/g; s/"/\\"/g')
      varlist="$(printf '%s\nv["%s"]="%s"' "$varlist" "$k" "$v")"
      ;;
    *)
      die "expand_template: invalid key-value pair '$kv'"
      ;;
    esac
  done

  if [ -n "$G_REVERT" ]; then
    notify_step "Removing generated file '$dst_file'..."
    rm -f "$dst_file"
    return
  fi

  notify_step "Generating file '$dst_file'..."
  awk_script="$(printf "$__EXPAND_TPL_AWK_SCRIPT" "$varlist")"
  debug_log "expand_template: Src='$tpl_file' Dst='$dst_file'"
  debug_log "$awk_script"

  awk "$awk_script" "$tpl_file" >"$dst_file"
}

# Private Functions
# -----------------

# Installs prerequisites
__private_install_deps() {
  if [ -n "$G_DRY_RUN" ]; then
    return
  fi

  install_deps=""
  for pkg in $G_DEPS; do
    if ! command_exists "$pkg"; then
      if [ -z "$install_deps" ]; then
        install_deps="$pkg"
      else
        install_deps="$install_deps $pkg"
      fi
    fi
  done

  if [ -z "$install_deps" ]; then
    debug_log "[deps] all dependencies satisfied"
    return
  fi

  notify_step "Installing missing dependencies"
  echo "Packages to install: $install_deps"
  case "$G_OS" in
  'darwin')
    if ! command_exists 'brew'; then
      die 'Homebrew is required to install missing packages. See: https://brew.sh/'
    fi

    install_cmd="brew install $install_deps"
    echo "$ $install_cmd"
    eval "$install_cmd"
    return
    ;;
  'linux') ;;
  *)
    die 'Please install missing dependencies manually and re-run the script'
    ;;
  esac

  case "$G_DISTRO" in
  'arch' | 'archarm')
    install_cmd="sudo pacman -S --noconfirm --needed $install_deps"
    ;;
  'debian' | 'ubuntu')
    install_cmd="sudo apt install -y $install_deps"
    ;;
  'fedora')
    install_cmd="sudo dnf install $install_deps"
    ;;
  'android')
    install_cmd="pkg install -y $install_deps"
    ;;
  *)
    die "Unsupported Linux distro '$G_DISTRO'. Please install dependencies manually and re-run script"
    ;;
  esac

  echo "$ $install_cmd"
  if [ -n "$G_DRY_RUN" ]; then
    exit 0
  fi

  eval "$install_cmd"
}

__private_get_target_name() {
  dirname "$1" | xargs basename
}

__private_help() {
  cat <<EOF
Usage: $0 <command> [flags]

Applies or rollback a set of actions declared in a target file.

Each target is a sub-directory with a 'target.sh' file.

Commands:
  list                  Print list of available targets.
  apply <target>        Apply changes declared in a target file.
  rollback <target>     Rollback changes done by 'apply' command.
  info <target>         Show information about target and its allowed command-line flags.
  help                  Display this help.
EOF
}

# @param $1 key
__private_get_os_release_field() {
  line="$(grep -E "^$1=" /etc/os-release | head -n 1)"
  if [ -z "$line" ]; then
    return
  fi

  value="${line#*=}"
  case "$value" in
  \"*\")
    value="${value#\"}"
    value="${value%\"}"
    ;;
  esac
  echo "$value"
}

__private_init_build_constraints() {
  export G_OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
  export G_ARCH="$(uname -m | tr '[:upper:]' '[:lower:]')"
  export G_DISTRO='unknown'
  export G_DISTRO_VERSION='unknown'

  if [ "$G_OS" = 'darwin' ]; then
    G_DISTRO="$(sw_vers --productName)"
    G_DISTRO_VERSION="$(sw_vers --productVersion)"
    debug_log 'os-release: using values from sw_vers'
    return
  fi

  if [ -n "$ANDROID_DATA" ]; then
    G_DISTRO='android'
    G_DISTRO_VERSION="$ANDROID__BUILD_VERSION_SDK"
    debug_log "os-release: detected distro='$G_DISTRO' version='$G_DISTRO_VERSION'"
  fi

  if [ ! -f /etc/os-release ]; then
    debug_log 'os-release: not found'
    return
  fi

  G_DISTRO="$(__private_get_os_release_field ID)"
  if [ -z "$G_DISTRO" ]; then
    G_DISTRO='unknown'
  fi

  G_DISTRO_VERSION="$(__private_get_os_release_field VERSION_CODENAME)"
  if [ -z "$G_DISTRO_VERSION" ]; then
    debug_log 'os-release: VERSION_CODENAME is missing, trying VERSION_ID'
    G_DISTRO_VERSION="$(__private_get_os_release_field VERSION_ID)"
  fi

  if [ -z "$G_DISTRO_VERSION" ]; then
    debug_log 'os-release: VERSION_ID is missing, trying BUILD_ID'
    G_DISTRO_VERSION="$(__private_get_os_release_field BUILD_ID)"
  fi

  debug_log "os-release: detected distro='$G_DISTRO' version='$G_DISTRO_VERSION'"
}

# Reads annotation from a target file.
# @param $1 pragma name
# @param $1 script path
__private_get_target_pragma() {
  pragma_name="$1"
  script_path="$2"

  if [ ! -r "$script_path" ]; then
    die "file $script_path doesn't exist"
  fi

  grep_str="$(printf '^#%s:' "$pragma_name")"
  require_line="$(grep -E "$grep_str" "$script_path" | head -n 1)"
  if [ -z "$require_line" ]; then
    # no constraints
    return
  fi

  sed_line="$(printf 's/%s[[:space:]]*//' "$grep_str")"
  echo "$require_line" | sed "$sed_line"
}

# Checks if constraint rule matches against a current value.
#
# Example of rules:
#   "foo"
#   "foo|bar|baz"
#
# @param $1 current value
# @param $2 constraint string
__private_check_constraint_value() {
  for item in $(printf '%s\n' "$2" | tr '|' ' '); do
    debug_log "constraints: TEST '$1' == '$item'"
    if [ "$item" = "$1" ]; then
      debug_log "constraints: OK '$1' == '$item'"
      return 0
    fi
  done

  return 1
}

# @param $1 target name
# @param $2 absolute file path
# @param $3 is silent
__private_check_target_constraints() {
  target_name="$1"
  script_path="$2"
  is_silent="$3"

  constraints="$(__private_get_target_pragma 'require' "$script_path")"
  if [ -z "$constraints" ]; then
    return 0
  fi

  current_key=''
  current_value=''
  unsatisfied_constraints=''

  for token in $constraints; do
    debug_log "constraints: check token '$token' (at: '$script_path')"
    case "$token" in
    *=*)
      current_key="$(echo "$token" | cut -d= -f1)"
      current_value="$(echo "$token" | cut -d= -f2)"
      debug_log "constraints: check key:'$current_key' value:'$current_value'"
      want_value=''
      case "$current_key" in
      'os')
        want_value="$G_OS"
        ;;
      'arch')
        want_value="$G_ARCH"
        ;;
      'distro')
        want_value="$G_DISTRO"
        ;;
      'version' | 'distro_version')
        want_value="$G_DISTRO_VERSION"
        ;;
      *)
        if [ -z "$is_silent" ]; then
          notify_warn "unknown constraint key '$current_key' in '$script_path'"
        else
          debug_log "constraints: unknown key '$current_key', skip"
        fi
        continue
        ;;
      esac

      if __private_check_constraint_value "$want_value" "$current_value"; then
        debug_log "constraints: satisfied: '$current_key'"
        continue
      fi

      debug_log "constraints: not sasisfied: '$current_key' ('$current_value' != '$want_value')"
      if [ -z "$is_silent" ]; then
        echo "Target '$target_name' has unsatisfied constraints: $constraints"
        echo "Current values: os=$G_OS arch=$G_ARCH distro=$G_DISTRO version=$G_DISTRO_VERSION"
        die "cannot continue due to unsatisfied target constraints"
      fi

      return 1
      ;;
    *) ;;
    esac
  done

  return 0
}

__private_show_target() {
  target_name="$(__private_parse_target_name "$1")"
  target_variant="$(__private_parse_target_name "$1")"
  target_file="$1/$TARGET_FILE"
  availability='True'

  if [ -z "$target_name" ]; then
    echo "Usage: $__BINNAME show <target_name>"
    die 'missing target name'
  fi

  if [ ! -f "$target_file" ]; then
    die "file '$target_file' doesn't exist. Use '$__BINNAME list' to show available targets."
    return
  fi

  if ! __private_check_target_constraints "$target_name" "$target_file" 1; then
    availability='False'
    notify_warn 'this target cannot be executed due to #require constraints!'
  fi

  echo "Target Name:      $target_name"

  description="$(__private_get_target_pragma 'description' "$target_file")"
  if [ -n "$description" ]; then
    echo "Description:      $description"
  fi

  variants="$(__private_get_target_pragma 'variants' "$target_file" | tr '|' ' ')"
  if [ -n "$variants" ]; then
    echo "Variants:         $variants"
  fi

  echo "Runnable:         $availability"
  constraints="$(__private_get_target_pragma 'require' "$target_file")"
  if [ -n "$constraints" ]; then
    echo "Constraints:      $constraints"
  fi

  echo "Directory:        $__DIR/$target_name"

  # Dry run target to collect declarations.
  G_DRY_RUN=1
  __private_eval_target "$target_name" "$target_variant" 1

  if [ -n "$_DOC_EXTENDS" ]; then
    echo "Dependencies:    $_DOC_EXTENDS"
  fi

  if [ -n "$_G_DOC_PARAMS" ]; then
    echo "Params:"

    # Print recipe options
    __private_dump_params
  fi

  if [ -n "$_DOC_FLAGS" ]; then
    echo "Flags:"

    # Print step flags
    for val in $_DOC_FLAGS; do
      flagname="$(printf '%s' "$val" | cut -d':' -f1)"
      func_name="$(printf '%s' "$val" | cut -d':' -f2)"
      flagstr="$(pad_right "$flagname" 15)"
      echo "  --$flagstr - Runs optional '$func_name' step"
    done

    flagstr="$(pad_right 'all' 15)"
    echo "  --$flagstr - Runs flagged optional steps"
  fi
}

__private_dump_params() {
  old_ifs="$IFS"
  IFS=';'
  set -- $_G_DOC_PARAMS
  IFS="$old_ifs"
  for part in "$@"; do
    flagname="$(printf '%s' "$part" | cut -d'=' -f1)"
    descr="$(printf '%s' "$part" | cut -d'=' -f2)"
    flagstr="$(pad_right "$flagname" 15)"
    echo "  --$flagstr - $descr"
  done
}

__private_list_targets() {
  #__private_check_target_constraints
  unavailable_targets=''
  available_targets=''

  for f in "$__DIR"/*/"$TARGET_FILE"; do
    [ -e "$f" ] || continue
    target_name="$(__private_get_target_name "$f")"
    if __private_check_target_constraints "$target_name" "$f" 1; then
      available_targets="$available_targets $target_name"
    else
      unavailable_targets="$unavailable_targets $target_name"
    fi
  done

  echo "Available targets:"
  if [ -z "$available_targets" ]; then
    echo "  No targets available"
  else
    for value in $available_targets; do
      echo "  - $value"
    done
  fi

  if [ -n "$unavailable_targets" ]; then
    printf "\nTargets not available due to #require constraints:\n"
    for value in $unavailable_targets; do
      echo "  - $value"
    done
  fi
}

__get_flag_val() {
  key="$1"
  eval "echo \$G_FLAG_${1}"
}

__is_flag_defined() {
  # In POSIX Sh there is no way to distinguish between undefined and null variables.
  # Flags for steps are defined and have no values.
  key="$(printf '%s' "$1" | tr '-' '_')"
  eval '[ -n "${G_FLAG_'"$1"'+x}" ]'
}

__set_flag_val() {
  key="$(printf '%s' "$1" | tr '-' '_')"
  val="$2"
  eval "G_FLAG_${key}=\"${val}\""
}

__private_parse_flags() {
  while [ $# -gt 0 ]; do
    case "$1" in
    --*=*)
      # Handle --flag=value format
      flag="${1%%=*}"
      value="${1#*=}"
      flag="${flag#--}"
      __set_flag_val "$flag" "$value"
      ;;
    -*=*)
      # Handle -flag=value format
      flag="${1%%=*}"
      value="${1#*=}"
      flag="${flag#-}"
      __set_flag_val "$flag" "$value"
      ;;
    --*)
      # Handle --flag format or --flag value format
      flag="${1#--}"
      if [ $# -gt 1 ] && [ "${2#-}" = "$2" ]; then
        # Next argument doesn't start with -, so it's a value
        __set_flag_val "$flag" "$2"
        shift
      else
        # No value, set to 1
        __set_flag_val "$flag" 1
      fi
      ;;
    -*)
      # Handle -flag format or -flag value format
      flag="${1#-}"
      if [ $# -gt 1 ] && [ "${2#-}" = "$2" ]; then
        # Next argument doesn't start with -, so it's a value
        __set_flag_val "$flag" "$2"
        shift
      else
        # No value, set to 1
        __set_flag_val "$flag" 1
      fi
      ;;
    *)
      # Not a recognized flag or option, store as positional argument
      positional_args="${positional_args:+$positional_args }\"$1\""
      ;;
    esac
    shift
  done

  # Set positional arguments in a variable if there are any
  if [ -n "$positional_args" ]; then
    eval "G_ARGS=$positional_args"
  fi
}

# @param $1 target name
# @param $2 variant
# @param $2 is silent?
__private_eval_target() {
  assert_def "$1" "empty target name (at: $CURRENT_TARGET)"
  if [ -r "$MAIN_TARGET" ]; then
    debug_log "set MAIN_TARGET='$1'"
    MAIN_TARGET="$1"
  fi

  new_target="$1"
  new_variant="$2"
  is_silent="$3"
  script_file="$__DIR/$new_target/$TARGET_FILE"
  if [ ! -f "$script_file" ]; then
    die "Target file '$script_file' doesn't exist"
    return
  fi

  if [ -z "$G_DRY_RUN" ]; then
    if ! __private_check_target_constraints "$new_target" "$script_file"; then
      die 'Aborting due to unsatisfied constraints'
    fi

    # Check variant constraints
    # Fail if no variant given but target is variadic.
    # Fail if variant is not supported.
    target_variants="$(__private_get_target_pragma 'variants' "$script_file")"
    if [ -z "$target_variants" ] && [ -n "$new_variant" ]; then
      die "Target '$target_name' doesn't support variants."
    fi

    if [ -n "$target_variants" ] && [ -z "$new_variant" ]; then
      var_str=$(echo "$target_variants" | tr '|' ',')
      die "Target '$target_name' requires one of variants: $var_str"
    fi

    if ! echo "$new_variant" | grep -qE "^($target_variants)$"; then
      var_str=$(echo "$target_variants" | tr '|' ',')
      die "Invalid variant '$new_variant' for target '$new_target'. Supported variants: $var_str"
    fi
  fi

  PREV_TARGET="$CURRENT_TARGET"
  CURRENT_TARGET="$new_target"
  TARGET_DIR="${__DIR}/${CURRENT_TARGET}"
  stack_push '_G_VARIANT' "$new_variant"
  stack_push '_G_TARGET' "$new_target"
  if [ -z "$is_silent" ]; then
    notify_step "Processing target '$new_target'..."
  fi

  . "$script_file"

  # Run hooks for variants if defined.
  variant_hook_name=''
  new_variant="$(current_variant)" # var can be overwriten by nested calls.
  if [ -n "$new_variant" ]; then
    variant_hook_name="variant_$(current_target)_${new_variant}"
    if [ -n "$G_REVERT" ]; then
      variant_hook_name="${variant_hook_name}_rollback"
    fi
    debug_log "hooks: checking for '$variant_hook_name' hook"
  fi
  if [ -n "$variant_hook_name" ] && command_exists "$variant_hook_name"; then
    notify_step "Running variant hook '$variant_hook_name'..."
    "$variant_hook_name"
  fi

  # Restore env
  stack_pop '_G_TARGET'
  stack_pop '_G_VARIANT'
  CURRENT_TARGET="$(stack_peek '_G_TARGET')"
  TARGET_DIR="${__DIR}/${CURRENT_TARGET}"
}

# Parse target name from query string.
# Format: 'target_name#variant'.
__private_parse_target_name() {
  assert_def "$1" '__private_parse_target_name: missing argument'
  case "$1" in
  *\#*)
    n="${1%%#*}"
    assert_def "$n" 'Missing target name but variant provided'
    echo "$n"
    ;;
  *)
    echo "$1"
    ;;
  esac
}

# Parse target variant from query string.
# Format: 'target_name#variant'.
__private_parse_target_variant() {
  assert_def "$1" '__private_parse_target_variant: missing argument'
  # Check if '#' exists in the string
  case "$1" in
  *\#*)
    # Has variant - extract it
    echo "${1#*#}"
    ;;
  *)
    # No variant - return empty string
    echo ""
    ;;
  esac
}

__private_deploy_cmd() {
  if [ -z "$1" ]; then
    opt='apply'
    if [ -n "$G_REVERT" ]; then
      opt='rollback'
    fi

    echo "Usage: $__BINNAME $opt target_name [flags]"
    die "missing target name."
  fi

  # Input target name can contain variant, like in NixOS.
  # E.g. 'target_name#variant'
  target_name="$(__private_parse_target_name "$1")"
  target_variant="$(__private_parse_target_variant "$1")"
  shift

  __private_parse_flags "$@"
  __private_install_deps

  if [ -n "$G_FLAG_dry_run" ]; then
    G_DRY_RUN=1
    G_DRY_RUN_VERBOSE=1
    notify_warn "Dry run mode is experimental and only partially implemented!"
  fi

  __private_eval_target "$target_name" "$target_variant"
}

__private_main() {
  if [ -z "$1" ]; then
    __private_help
    exit 0
  fi

  __private_init_build_constraints
  cmd="$1"
  shift

  case "$cmd" in
  'apply' | 'a')
    __private_deploy_cmd "$@"
    ;;
  'rollback' | 'u' | 'r')
    export G_REVERT=1
    __private_deploy_cmd "$@"
    ;;
  'list' | 'ls')
    __private_list_targets "$@"
    ;;
  'info' | 'i')
    export G_DRY_RUN=1
    __private_show_target "$@"
    ;;
  'help' | 'h' | '')
    __private_help
    ;;
  *)
    if [ -n "$cmd" ]; then
      notify_err "unknown sub-command '$cmd'"
      echo ''
    fi

    __private_help
    exit 1
    ;;
  esac
}

__private_main "$@"
