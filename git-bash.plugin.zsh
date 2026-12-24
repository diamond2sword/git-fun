# Minimal Zsh plugin for git-bash

typeset -g _GIT_BASH_PLUGIN_DIR="${${(%):-%N}:A:h}"
typeset -g _GIT_BASH_SCRIPT="${_GIT_BASH_PLUGIN_DIR}/git.bash"
typeset -g _GIT_BASH_INSTALLED_PLUGIN="${PREFIX:-$HOME/.local}/share/zsh/plugins/git-bash/git-bash.plugin.zsh"

if [[ ! -f "$_GIT_BASH_SCRIPT" && -f "$_GIT_BASH_INSTALLED_PLUGIN" ]]; then
	_GIT_BASH_PLUGIN_DIR="${_GIT_BASH_INSTALLED_PLUGIN:h}"
	_GIT_BASH_SCRIPT="${_GIT_BASH_PLUGIN_DIR}/git.bash"
fi

if [[ -d "${_GIT_BASH_PLUGIN_DIR}/functions" ]]; then
	fpath=("${_GIT_BASH_PLUGIN_DIR}/functions" $fpath)
	autoload -Uz _git-bash 2>/dev/null || true
fi

if [[ -x "$_GIT_BASH_SCRIPT" ]]; then
	alias gb="REPO_PATH=\"\$PWD\" \"$_GIT_BASH_SCRIPT\""
fi

