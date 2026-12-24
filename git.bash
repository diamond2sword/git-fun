#!/usr/bin/env bash
set -euo pipefail

GIT_BASH_RAW_URL="${GIT_BASH_RAW_URL:-https://raw.githubusercontent.com/diamond2sword/git-fun/HEAD/git.bash}"

usage() {
	cat <<'EOF'
Usage:
  git-bash login [owner]
  git-bash push [-b|--branch <branch>] [-m|--message <msg>] [git push flags...]
  git-bash web
  git-bash install [bin_dir] [cmd_name]
  git-bash update
EOF
}

self_path() {
	cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && printf '%s/%s\n' "$PWD" "$(basename -- "${BASH_SOURCE[0]}")"
}

repo_root() {
	local dir="${REPO_PATH:-$PWD}"
	if git -C "$dir" rev-parse --show-toplevel 2>/dev/null; then
		return 0
	fi
	git -C "$(dirname -- "$(self_path)")" rev-parse --show-toplevel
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
	local root="$1" owner key fp sock
	owner="${2:-$(origin_owner "$root" || true)}"
	key="$(ssh_key_for_owner "$owner")"
	sock="${SSH_AUTH_SOCK:-$HOME/.ssh/agent.sock}"
	export SSH_AUTH_SOCK="$sock"

	mkdir -p -- "$(dirname -- "$sock")" "$HOME/.ssh" && chmod 700 "$HOME/.ssh"

	if [[ -S "$sock" ]] && ! ssh-add -l >/dev/null 2>&1; then
		rm -f -- "$sock"
	fi
	if ! ssh-add -l >/dev/null 2>&1; then
		eval "$(ssh-agent -a "$sock" -s)" >/dev/null
	fi

	fp="$(ssh-keygen -lf "$key" 2>/dev/null | awk '{print $2}' || true)"
	if [[ -z "$fp" ]] || ! ssh-add -l 2>/dev/null | grep -qF "$fp"; then
		ssh-add "$key"
	fi

	grep -q github.com "$HOME/.ssh/known_hosts" 2>/dev/null || ssh-keyscan -t ed25519 github.com >>"$HOME/.ssh/known_hosts" 2>/dev/null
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
	if [[ "$out" == *"key is already in use"* ]]; then
		printf 'Warning: %s is already registered on another GitHub account.\n' "$pub" >&2
		return 1
	fi
	printf '%s\n' "$out" >&2
	return 1
}

sync_git_config() {
	local root="$1" owner="${2:-}" key login name email uid
	[[ -n "$owner" ]] || owner="$(origin_owner "$root" || true)"
	key="$(ssh_key_for_owner "$owner")"

	login="$(gh api user --jq .login 2>/dev/null || true)"
	name="$(gh api user --jq '.name // .login' 2>/dev/null || true)"
	email="$(gh api user/emails --jq '.[] | select(.primary == true) | .email' 2>/dev/null | head -n1 || true)"
	[[ -n "$email" ]] || email="$(gh api user --jq .email 2>/dev/null || true)"
	if [[ -z "$email" && -n "$login" ]]; then
		uid="$(gh api user --jq .id 2>/dev/null || true)"
		email="${uid:+${uid}+}${login}@users.noreply.github.com"
	fi

	[[ -n "${name:-$login}" ]] && git -C "$root" config user.name "${name:-$login}"
	[[ -n "$email" ]] && git -C "$root" config user.email "$email"
	[[ -f "$key" ]] && git -C "$root" config core.sshCommand "ssh -i $key -o IdentitiesOnly=yes"
}

sync_gh() {
	local root="$1" target="${2:-$(origin_owner "$root" || true)}" active rc
	command -v gh >/dev/null 2>&1 && [[ -n "$target" ]] || return 0
	while true; do
		active="$(gh api user --jq .login 2>/dev/null || true)"
		if [[ "$active" == "$target" ]]; then
			ensure_gh_key "$target"
			return 0
		fi
		[[ -n "$active" ]] && gh auth logout --hostname github.com --user "$active" 2>/dev/null || true
		set +e
		gh auth login -p ssh -w -h github.com -s admin:public_key
		rc=$?
		set -e
		if [[ "$rc" -eq 130 || "$rc" -eq 137 ]]; then
			return "$rc"
		fi
		sleep 1
	done
}

notify_update() {
	command -v curl >/dev/null 2>&1 || return 0
	local src tmp
	src="$(self_path)"
	tmp="$(mktemp)"
	trap 'rm -f -- "${tmp:-}"' RETURN
	if curl -fsSL --max-time 4 "$GIT_BASH_RAW_URL" -o "$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
		if ! cmp -s -- "$src" "$tmp"; then
			printf 'Update available from %s — run "git-bash update".\n' "$GIT_BASH_RAW_URL" >&2
		fi
	fi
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
		gh auth login -p ssh -w -h github.com -s admin:public_key
		active="$(gh api user --jq .login 2>/dev/null || true)"
		[[ -n "$active" ]] && ensure_gh_key "$active"
	fi
	if [[ -n "$root" ]]; then
		ensure_ssh "$root" "${target:-$active}"
		sync_git_config "$root" "${target:-$active}"
	fi
}

do_push() {
	local root branch target_branch="" msg="update project"
	local -a git_push_args=()
	root="$(repo_root)"

	while (( $# > 0 )); do
		case "$1" in
			-b|--branch)
				[[ $# -ge 2 ]] || { echo "Missing argument for $1" >&2; exit 2; }
				target_branch="$2"
				shift 2
				;;
			-b=*|--branch=*)
				target_branch="${1#*=}"
				shift
				;;
			-m|--message)
				[[ $# -ge 2 ]] || { echo "Missing argument for $1" >&2; exit 2; }
				msg="$2"
				shift 2
				;;
			-m=*|--message=*)
				msg="${1#*=}"
				shift
				;;
			-h|--help)
				usage
				return 0
				;;
			--)
				shift
				git_push_args+=("$@")
				break
				;;
			*)
				git_push_args+=("$1")
				shift
				;;
		esac
	done

	sync_gh "$root"
	ensure_ssh "$root"
	sync_git_config "$root"

	if [[ -n "$target_branch" ]]; then
		if git -C "$root" show-ref --verify --quiet "refs/heads/$target_branch"; then
			git -C "$root" checkout "$target_branch"
		else
			git -C "$root" checkout -b "$target_branch" --track "origin/$target_branch" 2>/dev/null || \
				git -C "$root" checkout -b "$target_branch"
		fi
	fi

	branch="$(git -C "$root" symbolic-ref --short HEAD)"
	git -C "$root" add -A
	git -C "$root" diff --cached --quiet && { echo "No changes."; return 0; }
	git -C "$root" commit -m "$msg"

	if (( ${#git_push_args[@]} > 0 )); then
		git -C "$root" push "${git_push_args[@]}"
	else
		git -C "$root" push -u origin "$branch"
	fi
	notify_update
}

do_web() {
	local root
	root="$(repo_root)"
	(cd -- "$root" && gh repo view --web)
}

do_install() {
	local bin="${1:-${PREFIX:+$PREFIX/bin}}"
	local name="${2:-git-bash}"
	local data_base src_dir src dst comp_src comp_dst plug_src plug_dst comp_installed=0
	bin="${bin:-$HOME/.local/bin}"
	data_base="${PREFIX:-$HOME/.local}"
	src="$(self_path)"
	src_dir="$(dirname -- "$src")"
	dst="$bin/$name"

	mkdir -p -- "$bin"
	cat >"$dst" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REPO_PATH="\$PWD" exec "$src" "\$@"
EOF
	chmod 0755 "$dst"

	comp_src="$src_dir/functions/_git-bash"
	comp_dst="$data_base/share/zsh/site-functions/_git-bash"
	if [[ -f "$comp_src" ]]; then
		mkdir -p -- "$(dirname -- "$comp_dst")"
		cp -f -- "$comp_src" "$comp_dst"
		rm -f -- "${ZDOTDIR:-$HOME}/.zcompdump"* 2>/dev/null || true
		comp_installed=1
	fi

	plug_src="$src_dir/git-bash.plugin.zsh"
	plug_dst="$data_base/share/zsh/plugins/git-bash/git-bash.plugin.zsh"
	if [[ -f "$plug_src" ]]; then
		mkdir -p -- "$(dirname -- "$plug_dst")"
		cp -f -- "$plug_src" "$plug_dst"
	fi

	printf 'Installed %s -> %s\n' "$dst" "$src"
	if (( comp_installed )); then
		printf 'Restart zsh (run "exec zsh") to load zsh completion.\n'
	fi
}

do_update() {
	local src tmp ans changes
	src="$(self_path)"
	tmp="$(mktemp)"
	trap 'rm -f -- "${tmp:-}"' RETURN
	curl -fsSL "$GIT_BASH_RAW_URL" -o "$tmp"
	cmp -s -- "$src" "$tmp" && { echo "Already up to date."; return 0; }
	changes="$(diff -u -- "$src" "$tmp" | grep -E '^[+-]' | grep -vE '^(\+\+\+|---)' || true)"
	if [[ -t 2 && "${TERM:-}" != "dumb" ]]; then
		printf '%s\n' "$changes" | awk '
			/^\+/ { printf "\033[32m%s\033[0m\n", $0; next }
			/^-/  { printf "\033[31m%s\033[0m\n", $0; next }
		' >&2
	else
		printf '%s\n' "$changes" >&2
	fi
	printf 'Apply update from %s? [y/N] ' "$GIT_BASH_RAW_URL" >&2
	IFS= read -r ans </dev/tty || ans=""
	if [[ "$ans" =~ ^[yY](es)?$ ]]; then
		cp -f -- "$tmp" "$src"
		chmod 0755 "$src"
		printf 'Updated %s\n' "$src"
	fi
}

cmd="${1:-}"; shift || true
case "$cmd" in
	""|-h|--help) usage ;;
	login) do_login "${1:-}" ;;
	push) do_push "$@" ;;
	web) do_web ;;
	install) do_install "${1:-}" "${2:-}" ;;
	update) do_update ;;
	*) echo "Unknown: $cmd" >&2; usage >&2; exit 2 ;;
esac

