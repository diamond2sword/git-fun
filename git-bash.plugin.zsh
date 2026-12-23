0="${${ZERO:-${0:#$ZSH_ARGZERO}}:-${(%):-%N}}"
0="${${(M)0:#/*}:-$PWD/$0}"

typeset -g _git_bash_plugin_dir="${0:h}"
fpath=("${_git_bash_plugin_dir}/functions" $fpath)

if (( $+functions[compdef] )); then
  autoload -Uz _git-bash
  compdef _git-bash git-bash
fi

