#!/bin/bash
# Setup único de sistema: flatpak overrides + xdg-terminal-exec + Cinnamon terminal.
# Executado uma vez pelo chezmoi (run_once).
set -euo pipefail

# --- Flatpak: overrides globais (GPU, áudio, Wayland) ---
if command -v flatpak &>/dev/null; then
    if [ ! -f "$HOME/.local/share/flatpak/overrides/global" ]; then
        echo "Aplicando overrides globais do Flatpak..."
        flatpak override --user \
            --device=dri \
            --socket=pulseaudio \
            --socket=wayland \
            --socket=fallback-x11
        echo "Overrides do Flatpak aplicados."
    else
        echo "Overrides globais do Flatpak já existem, ignorando."
    fi
else
    echo "Flatpak não encontrado, ignorando overrides."
fi

# --- xdg-terminal-exec: utilitario oficial da spec XDG ---
# Substitui o wrapper proprio: o script antigo tratava o 1o argumento como
# diretorio de trabalho, quebrando `xdg-terminal-exec -- <comando> <args>`.
# O pacote oficial le ~/.config/xdg-terminals.list e os desktop entries
# (kitty.desktop ja traz X-TerminalArgExec=--), escolhendo o terminal sozinho.
if ! command -v xdg-terminal-exec &>/dev/null; then
    echo "Instalando xdg-terminal-exec..."
    if command -v zypper &>/dev/null; then
        sudo zypper --non-interactive install xdg-terminal-exec
    elif command -v dnf &>/dev/null; then
        sudo dnf install -y xdg-terminal-exec
    elif command -v apt-get &>/dev/null; then
        sudo apt-get install -y xdg-terminal-exec
    fi
fi

# Remove o wrapper antigo em /usr/local/bin: ele tem precedencia sobre o
# /usr/bin do pacote oficial e trata o 1o argumento como diretorio, quebrando
# `xdg-terminal-exec -- <comando> <args>`.
if [ -f "/usr/local/bin/xdg-terminal-exec" ]; then
    echo "Removendo wrapper antigo de xdg-terminal-exec..."
    sudo rm -f "/usr/local/bin/xdg-terminal-exec"
fi

# O kitty e o terminal preferido: a lista de terminais e lida em ordem de
# preferencia pelo xdg-terminal-exec.
XDG_TERMINALS_LIST="$HOME/.config/xdg-terminals.list"
if [ ! -f "$XDG_TERMINALS_LIST" ]; then
    echo "Definindo kitty como terminal padrao..."
    mkdir -p "$(dirname "$XDG_TERMINALS_LIST")"
    printf 'kitty.desktop\n' > "$XDG_TERMINALS_LIST"
    echo "Terminal padrao definido."
fi

# --- Cinnamon: aponta terminal para xdg-terminal-exec ---
# So executa se o schema do Cinnamon existir (em niri/sway/etc. o gsettings
# nao tem esse schema e o comando falharia com mensagem enganosa).
if command -v gsettings &>/dev/null \
    && gsettings list-schemas 2>/dev/null | grep -Fx 'org.cinnamon.desktop.default-applications.terminal' >/dev/null; then
    CINNAMON_EXEC=$(gsettings get org.cinnamon.desktop.default-applications.terminal exec 2>/dev/null || true)
    if [ "$CINNAMON_EXEC" = "'gnome-terminal'" ] || [ "$CINNAMON_EXEC" = "'cinnamon-terminal'" ]; then
        echo "Configurando terminal do Cinnamon para xdg-terminal-exec..."
        gsettings set org.cinnamon.desktop.default-applications.terminal exec 'xdg-terminal-exec'
        gsettings set org.cinnamon.desktop.default-applications.terminal exec-arg '--'
        echo "Terminal do Cinnamon configurado."
    else
        echo "Terminal do Cinnamon já configurado: ${CINNAMON_EXEC:-<vazio>}"
    fi
fi
