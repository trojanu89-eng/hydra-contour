#!/data/data/com.termux/files/usr/bin/bash
# Termux:Boot hook: start HydraGuard loop in tmux.
export PREFIX=/data/data/com.termux/files/usr
export HOME=/data/data/com.termux/files/home
export PATH=$PREFIX/bin:$HOME/bin:$PATH
termux-wake-lock >/dev/null 2>&1 || true
sleep 60
if ! tmux has-session -t hydra-guard 2>/dev/null; then
  tmux new-session -d -s hydra-guard "while true; do bash $HOME/bin/hydra-guard-phone.sh; sleep 60; done"
fi
