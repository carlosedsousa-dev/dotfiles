# Meus Aliases Personalizados
# Localização original: ~/dotfiles/zsh/.aliases

# Alias de atualização dotfiles
alias dotup="cd ~/.local/share/chezmoi && git pull --ff-only && chezmoi apply && source ~/.zshrc"

# Status e Adição
alias gst='git status'
alias ga='git add'
alias gaa='git add --all'

# Commit e Push/Pull
alias gc='git commit -m'
alias gp='git push'
alias gl='git pull'

# Branch e Navegação
alias gb='git branch'
alias gch='git checkout'
alias gchb='git checkout -b'

# Logs e Diff
alias gd='git diff'
alias glog="git log --graph --pretty=format:'%Cred%h%Creset -%C(yellow)%d%Creset %s %Cgreen(%cr) %C(bold blue)<%an>%Creset' --abbrev-commit"

# Gestão de Dotfiles
alias dot='cd ~/.local/share/chezmoi'
alias edot='$EDITOR ~/.local/share/chezmoi/dot_zshrc'
alias szsh='source ~/.zshrc'

# Substitudo do ls moderno
alias ls="eza"

# Terminal Kitty
# Funcao em vez de alias: o alias `ssh` nao e expandido em contexto nao
# interativo (scp, sftp, git, scripts), onde abrir um terminal grafico
# quebraria o fluxo. A funcao so age no shell interativo.
ssh() {
    if [[ -o interactive ]]; then
        command kitty +kitten ssh "$@"
    else
        command ssh "$@"
    fi
}   
