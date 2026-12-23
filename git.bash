#!/usr/bin/env bash
set -euo pipefail

usage() {
	cat <<'EOF'
Usage:
  git-bash login [owner]
  git-bash push [commit_message]
  git-bash web
  git-bash install [bin_dir] [cmd_name]
EOF
}

self_path() {
	cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && printf '%s/%s\n' "$PWD" "$(basename -- "${BASH_SOURCE[0]}")"
}

repo_root() {
	git -C "${REPO_PATH:-$PWD}" rev-parse --show-toplevel
}

origin_owner() {
	local url
	url="$(git -C "$1" remote get-url origin 2>/dev/null || true)"
	[[ "$url" =~ github\.com[:/]([^/]+)/ ]] && printf '%s\n' "${BASH_REMATCH[1]}"
}

ssh_key_for_owner() {
	local owner="${1:-}"
	local key="$HOME/.ssh/id_ed25519${owner:+_${owner}}"
	[[ -f "$key" ]] && { printf '%s\n' "$key"; return 0; }
	printf '%s\n' "$HOME/.ssh/id_ed25519"
}

ensure_ssh() {
	local root="$1" owner key fp
	owner="${2:-$(origin_owner "$root" || true)}"
	key="$(ssh_key_for_owner "$owner")"
	export SSH_AUTH_SOCK="${SSH_AUTH_SOCK:-$HOME/.ssh/agent.sock}"
	mkdir -p -- "$(dirname -- "$SSH_AUTH_SOCK")" ~/.ssh && chmod 700 ~/.ssh
	ssh-add -l >/dev/null 2>&1 || eval "$(ssh-agent -a "$SSH_AUTH_SOCK" -s)" >/dev/null
	fp="$(ssh-keygen -lf "$key" 2>/dev/null | awk '{print $2}' || true)"
	ssh-add -l 2>/dev/null | grep -qF "$fp" || {
		if command -v expect >/dev/null 2>&1; then
			local pass
			IFS= read -rs -p "Passphrase for $key: " pass; printf '\n'
			SSH_PASS="$pass" expect -c '
				log_user 0; set timeout 30
				spawn ssh-add [lindex $argv 0]
				expect { "Enter passphrase*" { send -- "$env(SSH_PASS)\r"; exp_continue } eof }
			' -- "$key"
			unset pass
		else
			ssh-add "$key"
		fi
	}
	grep -q github.com ~/.ssh/known_hosts 2>/dev/null || ssh-keyscan -t ed25519 github.com >>~/.ssh/known_hosts 2>/dev/null
}

ensure_gh_key() {
	local owner="$1" key pub remote_keys pub_body out
	key="$HOME/.ssh/id_ed25519_${owner}"
	pub="${key}.pub"
	[[ -f "$key" ]] || ssh-keygen -t ed25519 -f "$key" -C "$owner"

	pub_body="$(awk '{print $1, $2}' "$pub" 2>/dev/null || true)"
	remote_keys="$(gh api user/keys --jq '.[].key' 2>/dev/null || true)"
	if [[ -n "$remote_keys" && -n "$pub_body" ]] && grep -qF -- "$pub_body" <<<"$remote_keys"; then
		return 0
	fi

	out="$(gh ssh-key add "$pub" -t "termux-${owner}" 2>&1)" && return 0
	[[ "$out" == *"key is already in use"* ]] && return 0
	printf '%s\n' "$out" >&2
	return 1
}

sync_git_config() {
	local root="$1" owner="${2:-}" key login name email
	[[ -n "$owner" ]] || owner="$(origin_owner "$root" || true)"
	key="$(ssh_key_for_owner "$owner")"

	login="$(gh api user --jq .login 2>/dev/null || true)"
	name="$(gh api user --jq '.name // .login' 2>/dev/null || true)"
	email="$(gh api user/emails --jq '.[] | select(.primary == true) | .email' 2>/dev/null | head -n1 || true)"
	[[ -n "$email" ]] || email="$(gh api user --jq .email 2>/dev/null || true)"
	if [[ -z "$email" && -n "$login" ]]; then
		local uid
		uid="$(gh api user --jq .id 2>/dev/null || true)"
		email="${uid:+${uid}+}${login}@users.noreply.github.com"
	fi

	[[ -n "${name:-$login}" ]] && git -C "$root" config user.name "${name:-$login}"
	[[ -n "$email" ]] && git -C "$root" config user.email "$email"
	if [[ -f "$key" ]]; then
		git -C "$root" config core.sshCommand "ssh -i $key -o IdentitiesOnly=yes"
	fi
}

sync_gh() {
	local root="$1" target="${2:-$(origin_owner "$root" || true)}" active
	command -v gh >/dev/null 2>&1 && [[ -n "$target" ]] || return 0
	while true; do
		active="$(gh api user --jq .login 2>/dev/null || true)"
		[[ "$active" == "$target" ]] && { ensure_gh_key "$target"; return 0; }
		[[ -n "$active" ]] && gh auth logout --hostname github.com --user "$active" 2>/dev/null || true
		gh auth login -p ssh -w -h github.com || true
		sleep 1
	done
}

do_login() {
	local target="${1:-}" root active
	root="$(repo_root 2>/dev/null || true)"
	[[ -z "$target" && -n "$root" ]] && target="$(origin_owner "$root" || true)"
	active="$(gh api user --jq .login 2>/dev/null || true)"
	[[ -n "$active" ]] && gh auth logout --hostname github.com --user "$active" 2>/dev/null || true
	if [[ -n "$target" ]]; then
		sync_gh "${root:-$PWD}" "$target"
	else
		gh auth login -p ssh -w -h github.com
		active="$(gh api user --jq .login 2>/dev/null || true)"
		[[ -n "$active" ]] && ensure_gh_key "$active"
	fi
	if [[ -n "$root" ]]; then
		ensure_ssh "$root" "${target:-$active}"
		sync_git_config "$root" "${target:-$active}"
	fi
}

do_push() {
	local root branch
	root="$(repo_root)"
	branch="$(git -C "$root" symbolic-ref --short HEAD)"
	sync_gh "$root"
	ensure_ssh "$root"
	sync_git_config "$root"
	git -C "$root" add -A
	git -C "$root" diff --cached --quiet && { echo "No changes."; return 0; }
	git -C "$root" commit -m "${1:-update project}"
	git -C "$root" push -u origin "$branch"
}

do_web() {
	local root
	root="$(repo_root)"
	(cd -- "$root" && gh repo view --web)
}

do_install() {
	local bin="${1:-${PREFIX:+$PREFIX/bin}}"
	local name="${2:-git-bash}"
	local src dst comp_src comp_dst
	bin="${bin:-$HOME/.local/bin}"
	src="$(self_path)"
	dst="$bin/$name"

	mkdir -p -- "$bin"
	cat >"$dst" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REPO_PATH="\$PWD" exec "$src" "\$@"
EOF
	chmod 0755 "$dst"

	comp_src="$(dirname -- "$src")/functions/_git-bash"
	comp_dst="${PREFIX:-$HOME/.local}/share/zsh/site-functions/_git-bash"
	if [[ -f "$comp_src" ]]; then
		mkdir -p -- "$(dirname -- "$comp_dst")"
		cp -f -- "$comp_src" "$comp_dst"
		rm -f -- "${ZDOTDIR:-$HOME}/.zcompdump"* 2>/dev/null || true
	fi
	printf 'Installed %s -> %s\n' "$dst" "$src"
}

cmd="${1:-}"; shift || true
case "$cmd" in
	""|-h|--help) usage ;;
	login) do_login "${1:-}" ;;
	push) do_push "${1:-update project}" ;;
	web) do_web ;;
	install) do_install "${1:-}" "${2:-}" ;;
	*) echo "Unknown: $cmd" >&2; usage >&2; exit 2 ;;
esac

