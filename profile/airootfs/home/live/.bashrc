# KyroOS — interactive shell defaults
#
# Aliases deliberately shadow the boring names (up, install) because that is
# what people type. fast-update is the single entry point for updates so the
# mirror-ranking step can never be forgotten.

[[ $- == *i* ]] || return 0

# History: large, shared between windows, no duplicates.
HISTSIZE=50000
HISTFILESIZE=100000
HISTCONTROL=ignoreboth:erasedups
shopt -s histappend checkwinsize

# Colours for ls/grep.
alias ls='ls --color=auto'
alias ll='ls -lah --color=auto'
alias grep='grep --color=auto'
alias ..='cd ..'
alias ...='cd ../..'

# KyroOS helpers
alias up='sudo fast-update'
alias update='sudo fast-update'
alias install='paru -S --noconfirm'
alias remove='paru -Rns --noconfirm'
alias search='paru -Ss'
alias orphans='paru -Qdtq'
alias hw='cat /run/kyroos/hw.env 2>/dev/null'
alias tune='sudo post-install-native'
alias settings='kyroos-settings'
alias welcome='kyroos-welcome'
alias power='kyroos-power-menu'
alias doctor='kyroos-doctor'

# Modern CLI replacements (installed: eza, bat, fd, ripgrep, fzf).
if command -v eza >/dev/null 2>&1; then
    alias l='eza --icons --group-directories-first'
    alias la='eza -lah --icons --group-directories-first'
    alias tree='eza --tree --level=2 --icons'
fi
if command -v bat >/dev/null 2>&1; then
    alias cat='bat --paging=never'
fi

# Greet the user once per shell, not once per subshell.
if [[ -z "${KYROOS_WELCOMED:-}" ]]; then
    export KYROOS_WELCOMED=1
    command -v kyroos-welcome >/dev/null 2>&1 && kyroos-welcome
fi

PS1='\[\e[38;5;204m\]\u\[\e[0m\]@\[\e[38;5;111m\]\h\[\e[0m\] \w \[\e[38;5;204m\]❯\[\e[0m\] '
