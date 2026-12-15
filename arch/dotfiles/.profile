# Flatpak env vars
export XDG_DATA_DIRS="/usr/local/share:/usr/share:/var/lib/flatpak/exports/share:$HOME/.local/share/flatpak/exports/share"

# User bin dirs. Must be set here (not only in environment.d): niri-session runs
# `systemctl --user import-environment` from the login shell, which overwrites
# the PATH from environment.d.
export PATH="$HOME/.local/bin:$HOME/.config/shell/bin:$PATH"
