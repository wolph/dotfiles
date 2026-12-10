# Dotfiles

## tmux startup

`_tmux.conf` is shared by macOS and Linux. Run Zsh directly as the
default command. Use `safe-reattach-to-user-namespace` only on macOS and
only when it is on `PATH`. If tmux cannot run the startup command, the
new window closes immediately.

After changing the startup command, start tmux on a separate socket on
Linux and macOS. Open a new window without supplying a command and
confirm that Zsh stays open and runs a command.
