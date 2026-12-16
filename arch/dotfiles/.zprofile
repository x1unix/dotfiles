# zsh does not read ~/.profile; load it so login sessions (greetd -> niri-session)
# get the same environment.
emulate sh -c '[ -r "$HOME/.profile" ] && . "$HOME/.profile"'
