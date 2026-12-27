HISTFILE="$HOME/.zsh_history"
HISTSIZE=50000
SAVEHIST=50000

setopt SHARE_HISTORY HIST_IGNORE_ALL_DUPS HIST_IGNORE_SPACE HIST_REDUCE_BLANKS AUTO_CD INTERACTIVE_COMMENTS

autoload -Uz compinit
if (( EUID == 0 )); then compinit -u; else compinit; fi

zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Za-z}'

if (( $+commands[dircolors] )); then
    if [[ -r "$HOME/.dircolors" ]]; then
        eval "$(dircolors -b "$HOME/.dircolors")"
    else
        eval "$(dircolors -b)"
    fi
    zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
fi

export FZF_DEFAULT_OPTS='--color=16'

(( $+commands[sudo] )) && alias sudo='sudo '

if (( $+commands[eza] )); then
    alias ls='eza --icons=auto --group-directories-first'
    alias ll='eza -l --icons=auto --git --group-directories-first'
    alias la='eza -la --icons=auto --git --group-directories-first'

   function lt() {
        local level=1
        local -a args=()
        for arg in "$@"; do
            if [[ "$arg" =~ ^[0-9]+$ ]] && [[ "$level" -eq 1 ]]; then
                level="$arg"
            else
                args+=("$arg")
            fi
        done
        eza --tree --level="$level" --icons=auto "${args[@]}"
    }

    function l.() {
        local -a entries=( .*(N) )
        (( ${#entries} )) || return 0
        eza -d -- "${entries[@]}"
    }
fi

if (( $+commands[bat] )); then
    alias c='bat --style=plain --paging=never'
    alias cata='bat'
fi

if (( $+commands[ug] )); then
    alias uge='ug -E'
    alias ugf='ug -F'
    alias ugz='ug -z'
    alias ugze='ug -zE'
    alias ugzf='ug -zF'
fi

if (( ! $+commands[fd] && $+commands[fdfind] )); then
    alias fd='fdfind'
fi

(( $+commands[rg] )) && alias rgh='rg --smart-case --hidden --glob "!.git"'
(( $+commands[xdg-open] )) && alias open='xdg-open >/dev/null'

apue() {
    if (( $# != 1 )); then
        print -u2 'uso: apue <file.c>'
        return 2
    fi

    local src="$1"
    local out="${src%.c}"

    gcc -ansi \
        -I"$HOME/Progetti/apue.3e/include" \
        -Wall \
        -DLINUX \
        -D_GNU_SOURCE \
        "$src" \
        -o "$out" \
        -L"$HOME/Progetti/apue.3e/lib" \
        -lapue \
        -pthread
}

(( $+commands[zoxide] )) && eval "$(zoxide init zsh)"
(( $+commands[fzf] )) && source <(fzf --zsh)
#(( $+commands[mise] )) && eval "$(mise activate zsh)"

if (( $+commands[starship] )); then
    eval "$(starship init zsh)"
elif [[ -f /run/.containerenv ]]; then
    # legge il nome del container dalla riga name="..."
    _box=${${(M)${(f)"$(</run/.containerenv)"}:#name=*}#name=}
    _box=${_box//\"/}
    PS1="%F{magenta}⬢ ${_box:-container}%f %B%F{blue}%~%f%b %# "
    unset _box
else
    PS1="%F{green}%n@fedora%f %B%F{blue}%~%f%b %# "
fi

_zsh_load_plugin() {
    local plugin="$1" dir
    for dir in /usr/share /run/host/usr/share; do
        if [[ -r "$dir/$plugin/$plugin.zsh" ]]; then
            source "$dir/$plugin/$plugin.zsh"
            return 0
        fi
    done
    return 1
}

_zsh_load_plugin zsh-autosuggestions
_zsh_load_plugin zsh-syntax-highlighting
unset -f _zsh_load_plugin
