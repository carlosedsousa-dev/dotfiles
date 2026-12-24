#!/bin/bash

CHEZMOI_SOURCE_DIR="${CHEZMOI_SOURCE_DIR:-$HOME/.local/share/chezmoi}"
ZSH_COMPLETIONS_DIR="$HOME/.zsh/completions"

# Configuração de Listas (Modularidade)
# Pacotes universais
PACKAGES=(
    zsh
    curl
    git

    # Adição de compatibilidades com tipos de chaves SSH usadas pelo Mise
    openssl
    ca-certificates

    # Substituto moderno para o ls
    eza
)

# Pacotes específico do APT
APT_SPECIFIC=(
    libssl-dev

    # Backend GTK do portal (seletor de arquivo em Wayland/niri)
    xdg-desktop-portal-gtk
)

# Pacotes específico do DNF
DNF_SPECIFIC=(
    openssl-devel

    # Backend GTK do portal (seletor de arquivo em Wayland/niri)
    xdg-desktop-portal-gtk
)

# Pacotes específico do Zypper
ZYPPER_SPECIFIC=(
    libopenssl-devel

    # Backend GTK do portal (seletor de arquivo em Wayland/niri)
    xdg-desktop-portal-gtk
)

# Chezmoi gerencia os dotfiles automaticamente com `chezmoi apply`

echo "Detectando sistema..."

if [ -n "$TERMUX_VERSION" ] || command -v pkg &> /dev/null; then
    PM="pkg"
    FINAL_PACKAGES=("${PACKAGES[@]}")
elif command -v apt-get &> /dev/null; then
    PM="apt"
    FINAL_PACKAGES=("${PACKAGES[@]}" "${APT_SPECIFIC[@]}")
elif command -v dnf &> /dev/null; then
    PM="dnf"
    FINAL_PACKAGES=("${PACKAGES[@]}" "${DNF_SPECIFIC[@]}")
elif command -v zypper &> /dev/null; then
    PM="zypper"
    FINAL_PACKAGES=("${PACKAGES[@]}" "${ZYPPER_SPECIFIC[@]}")
fi

# Função de verificação de existência do pacote
is_installed() {
    local pkg=$1
    case "$PM" in
        pkg) pkg list-installed "$pkg" &>/dev/null ;;
        apt) dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "ok installed" ;;
        dnf|zypper) rpm -q "$pkg" &>/dev/null ;;
    esac
}

echo "Verificando pacotes necessários via $PM..."
MISSING_PACKAGES=()
for pkg in "${FINAL_PACKAGES[@]}"; do
    if ! is_installed "$pkg"; then
        MISSING_PACKAGES+=("$pkg")
    fi
done

if [ ${#MISSING_PACKAGES[@]} -gt 0 ]; then
    echo "Instalando pacotes ausentes: ${MISSING_PACKAGES[*]}"
    if [ "$PM" == "pkg" ]; then
        pkg update && pkg install -y "${MISSING_PACKAGES[@]}"
    elif [ "$PM" == "apt" ]; then
        sudo apt-get update -y && sudo apt-get install -y "${MISSING_PACKAGES[@]}"
        sudo update-ca-certificates
    elif [ "$PM" == "dnf" ]; then
        sudo dnf install -y "${MISSING_PACKAGES[@]}"
        sudo update-ca-trust
    elif [ "$PM" == "zypper" ]; then
        sudo zypper install -y "${MISSING_PACKAGES[@]}"
    fi
else
    echo "Todos os pacotes base já estão instalados."
fi

# Instalação do Mise (Gerenciador de Runtime)
if ! command -v mise &> /dev/null; then
    echo "Instalando Mise..."
    curl https://mise.run | sh
    export PATH="$HOME/.local/share/mise/bin:$HOME/.local/bin:$PATH"
fi

# Autocomplete
mkdir -p "$ZSH_COMPLETIONS_DIR"
if command -v mise &> /dev/null; then
    mise completion zsh > "$ZSH_COMPLETIONS_DIR/_mise"
fi

# Antidote substituido pelo Sheldon (gerenciador de plugins zsh).
# O Sheldon e instalado via mise (ver mise.toml.tmpl), nao aqui.

# Fonte monospace com glifos Nerd (usada pelo kitty e pelo prompt do starship).
OPENMONO_NERD_VERSION="1.002"
OPENMONO_NERD_URL="https://github.com/anomalyco/openmono/releases/download/v${OPENMONO_NERD_VERSION}/OpenMonoNerd-${OPENMONO_NERD_VERSION}.zip"
FONTS_DIR="$HOME/.local/share/fonts/OpenMonoNerd"

if [ ! -d "$FONTS_DIR" ]; then
    echo "Instalando OpenMono Nerd (fonte monospace)..."
    tmpdir=$(mktemp -d)
    if curl -fsSL "$OPENMONO_NERD_URL" -o "$tmpdir/font.zip"; then
        unzip -qo "$tmpdir/font.zip" -d "$tmpdir"
        mkdir -p "$FONTS_DIR"
        cp "$tmpdir"/OpenMonoNerd-*/ttf/*.ttf "$FONTS_DIR"/ 2>/dev/null
        fc-cache -f "$HOME/.local/share/fonts" >/dev/null 2>&1
        echo "OpenMono Nerd instalada."
    else
        echo "Falha ao baixar OpenMono Nerd (continuando sem ela)."
    fi
    rm -rf "$tmpdir"
else
    echo "OpenMono Nerd ja instalada."
fi

# Instalação de Ferramentas via Mise (conforme mise.toml)
# Precisa vir antes do `chezmoi apply`: o starship e o sheldon sao binarios
# do mise, e o .zshrc depende deles para carregar prompt e plugins.
echo "Provisionando ferramentas globais via Mise..."
if ! mise install -y; then
    echo "Erro de verificação detectado. Tentando self-update..."
    mise self-update && mise install -y
fi

echo "Aplicando dotfiles via Chezmoi..."
chezmoi apply

# Gera o lockfile do Sheldon com os commits fixados no plugins.toml, para que
# os plugins sejam baixados na versao exata.
if command -v sheldon &> /dev/null; then
    echo "Fixando plugins do Sheldon..."
    sheldon lock >/dev/null 2>&1 || echo "Aviso: sheldon lock falhou (revendo depois)."
fi

# Configuração do GNOME Keyring SSH
echo "Configurando GNOME Keyring SSH..."
if command -v systemctl &>/dev/null; then
    systemctl --user daemon-reload 2>/dev/null && echo "daemon-reload executado"
    if systemctl --user is-enabled gnome-keyring-daemon.service &>/dev/null; then
        systemctl --user start gnome-keyring-daemon.service 2>/dev/null && echo "gnome-keyring-daemon iniciado"
    fi
fi

# Troca de Shell para Zsh
if [ "$(basename "$SHELL")" != "zsh" ]; then
    echo "Alterando shell padrão para zsh..."
    if [ "$PM" == "pkg" ]; then
        chsh -s zsh
    else
        sudo chsh -s "$(which zsh)" "$USER"
    fi
fi

# Configuração de Variáveis Zypp no Sudo
if [ "$PM" == "zypper" ]; then
    echo "Configurando sudoers para variáveis Zypp..."
    ZYPP_SUDOERS_LINE='Defaults env_keep += "ZYPP_PCK_PRELOAD ZYPP_SINGLE_RPMTRANS"'
    if [ ! -f /etc/sudoers.d/zypper-vars ] || ! sudo grep -qxF "$ZYPP_SUDOERS_LINE" /etc/sudoers.d/zypper-vars 2>/dev/null; then
        echo "$ZYPP_SUDOERS_LINE" | sudo tee /etc/sudoers.d/zypper-vars > /dev/null
        sudo chmod 440 /etc/sudoers.d/zypper-vars
        sudo visudo -cf /etc/sudoers.d/zypper-vars
    else
        echo "sudoers Zypp já configurado."
    fi
fi

echo "Setup concluído com sucesso!"
