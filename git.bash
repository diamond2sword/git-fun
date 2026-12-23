#!/usr/bin/env bash
set -euo pipefail

usage() {
	cat <<'EOF'
Usage:
  git-bash install [bin_dir] [cmd_name]
  git-bash push [commit_message]
  git-bash rebase
  git-bash sync-gh [owner]
  git-bash web
  git-bash repos-push
  git-bash git <git-args...>
EOF
}

on_sigint() {
	printf '\nInterrupted.\n' >&2
	exit 130
}

repo_root() {
	local dir="${REPO_PATH:-$PWD}"
	git -C "$dir" rev-parse --show-toplevel 2>/dev/null || {
		printf 'Error: %s is not inside a git repository.\n' "$dir" >&2
		return 1
	}
}

current_branch() {
	local root="$1"
	git -C "$root" symbolic-ref --short HEAD 2>/dev/null || git -C "$root" rev-parse --abbrev-ref HEAD
}

origin_owner() {
	local root="$1"
	local url
	url="$(git -C "$root" remote get-url origin 2>/dev/null || true)"
	[[ "$url" =~ ^https://github\.com/([^/]+)/ ]] && printf '%s\n' "${BASH_REMATCH[1]}" && return 0
	[[ "$url" =~ ^git@github\.com:([^/]+)/ ]] && printf '%s\n' "${BASH_REMATCH[1]}" && return 0
}

install_wrapper() {
	local bin_dir="${1:-${PREFIX:+$PREFIX/bin}}"
	local cmd_name="${2:-git-bash}"
	local script_path target_path

	bin_dir="${bin_dir:-$HOME/.local/bin}"
	script_path="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/$(basename -- "${BASH_SOURCE[0]}")"
	target_path="$bin_dir/$cmd_name"

	mkdir -p -- "$bin_dir"
	cat >"$target_path" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REPO_PATH="\$PWD" exec "$script_path" "\$@"
EOF
	chmod 0755 "$target_path"
	printf 'Installed %s -> %s\n' "$cmd_name" "$target_path"
}

ensure_github_known_hosts() {
	local known_hosts="${SSH_KNOWN_HOSTS:-$HOME/.ssh/known_hosts}"
	local tmp_keys

	mkdir -p -- "$(dirname -- "$known_hosts")"
	chmod 700 -- "$(dirname -- "$known_hosts")"

	if [[ -f "$known_hosts" ]]; then
		ssh-keygen -f "$known_hosts" -R "github.com" >/dev/null 2>&1 || true
	fi

	tmp_keys="$(mktemp)"
	if ! ssh-keyscan -t ed25519,rsa github.com >"$tmp_keys" 2>/dev/null || [[ ! -s "$tmp_keys" ]]; then
		rm -f -- "$tmp_keys"
		printf 'Error: failed to fetch github.com host keys via ssh-keyscan.\n' >&2
		return 1
	fi

	cat -- "$tmp_keys" >>"$known_hosts"
	rm -f -- "$tmp_keys"
	chmod 600 -- "$known_hosts"
}

unlock_ssh_once() {
	local key_path="${1:-$HOME/.ssh/id_ed25519}"
	local sock_path="${SSH_AUTH_SOCK:-$HOME/.ssh/agent.sock}"
	local passphrase=""
	local fp=""
	local rc=0

	command -v expect >/dev/null 2>&1 || {
		printf 'Error: expect is not installed.\n' >&2
		return 1
	}

	mkdir -p -- "$(dirname -- "$sock_path")"
	chmod 700 -- "$(dirname -- "$sock_path")"
	export SSH_AUTH_SOCK="$sock_path"

	if ! ssh-add -l >/dev/null 2>&1; then
		rm -f -- "$sock_path"
		eval "$(ssh-agent -a "$sock_path" -s)" >/dev/null
	fi

	fp="$(ssh-keygen -lf "$key_path" 2>/dev/null | awk '{print $2}' || true)"
	if [[ -n "$fp" ]] && ssh-add -l 2>/dev/null | grep -qF "$fp"; then
		return 0
	fi

	IFS= read -rs -p "Enter passphrase for $key_path: " passphrase
	printf '\n'

	if [[ -z "$passphrase" ]]; then
		if ssh-add "$key_path" >/dev/null 2>&1; then
			return 0
		fi
		printf 'Error: %s requires a non-empty passphrase.\n' "$key_path" >&2
		return 1
	fi

	SSH_PASS="$passphrase" expect -c '
		log_user 0
		set timeout 30
		set key [lindex $argv 0]
		set pass $env(SSH_PASS)
		spawn ssh-add $key
		expect {
			-re "Enter passphrase for .*: " {
				send -- "$pass\r"
				exp_continue
			}
			-re "Bad passphrase" {
				exit 1
			}
			eof
		}
		catch wait result
		exit [lindex $result 3]
	' -- "$key_path"
	rc=$?

	unset passphrase
	return "$rc"
}

ensure_gh_ssh_key() {
	local target="$1"
	local key_path="$HOME/.ssh/id_ed25519_${target}"
	local title="${2:-termux-${target}}"
	local out=""

	if [[ ! -f "$key_path" ]]; then
		ssh-keygen -t ed25519 -f "$key_path" -C "$target"
	fi

	ssh-add "$key_path" 2>/dev/null || true

	if out="$(gh ssh-key add "${key_path}.pub" -t "$title" 2>&1)"; then
		printf 'Added SSH key %s to %s.\n' "$key_path.pub" "$target"
		return 0
	fi

	if [[ "$out" == *"key is already in use"* ]]; then
		printf 'Info: %s is already registered on GitHub (skipping upload).\n' "${key_path}.pub" >&2
		return 0
	fi

	printf 'Error adding SSH key: %s\n' "$out" >&2
	return 1
}

prepare_ssh_auth() {
	local root="$1"
	local owner="${2:-$(origin_owner "$root" || true)}"
	local key_path="$HOME/.ssh/id_ed25519"

	[[ -n "$owner" ]] && key_path="$HOME/.ssh/id_ed25519_${owner}"
	[[ -f "$key_path" ]] || key_path="$HOME/.ssh/id_ed25519"

	ensure_github_known_hosts
	unlock_ssh_once "$key_path"
}

sync_gh() {
	local root="$1"
	local target="${2:-$(origin_owner "$root" || true)}"
	local attempt=0
	local active=""

	command -v gh >/dev/null 2>&1 || return 0
	[[ -n "$target" ]] || return 0

	trap 'on_sigint' INT
	trap 'trap - INT' RETURN

	while true; do
		active="$(gh api user --jq .login 2>/dev/null || true)"
		if [[ "$active" == "$target" ]]; then
			ensure_gh_ssh_key "$target"
			return 0
		fi

		attempt=$((attempt + 1))
		printf 'gh active user is "%s", expected "%s". Relogin #%d (Ctrl+C to stop)...\n' \
			"${active:-none}" "$target" "$attempt" >&2

		if [[ -n "$active" ]]; then
			gh auth logout --hostname github.com --user "$active" 2>/dev/null || true
		fi

		gh auth login -p ssh -w -h github.com || true
		sleep 1
	done
}

cmd_push() {
	local root branch msg="${1:-update project}"
	root="$(repo_root)"
	branch="$(current_branch "$root")"

	prepare_ssh_auth "$root"

	git -C "$root" add -A
	if git -C "$root" diff --cached --quiet; then
		printf 'No staged changes to commit.\n'
		return 0
	fi

	git -C "$root" commit -m "$msg"
	git -C "$root" push -u origin "$branch"
}

cmd_rebase() {
	local root branch
	root="$(repo_root)"
	branch="$(current_branch "$root")"

	prepare_ssh_auth "$root"

	git -C "$root" fetch origin "$branch"
	git -C "$root" pull --rebase --autostash origin "$branch"
}

cmd_repos_push() {
	local -a gitdirs=()
	local gitdir repo

	mapfile -d '' -t gitdirs < <(find "$HOME" -maxdepth 3 -name .git -type d -print0 2>/dev/null)
	for gitdir in "${gitdirs[@]}"; do
		repo="$(dirname -- "$gitdir")"
		printf '==> %s\n' "$repo"
		REPO_PATH="$repo" sync_gh "$repo"
		REPO_PATH="$repo" prepare_ssh_auth "$repo"
		REPO_PATH="$repo" cmd_push "auto-sync" || true
	done
}

main() {
	local subcmd="${1:-}"
	local root=""
	shift || true

	trap 'on_sigint' INT

	case "$subcmd" in
		install)
			install_wrapper "${1:-}" "${2:-}"
			;;
		push)
			root="$(repo_root)"
			sync_gh "$root"
			cmd_push "${1:-update project}"
			;;
		rebase)
			root="$(repo_root)"
			cmd_rebase
			;;
		sync-gh)
			root="$(repo_root)"
			sync_gh "$root" "${1:-}"
			;;
		web)
			root="$(repo_root)"
			(cd -- "$root" && gh repo view --web)
			;;
		repos-push)
			cmd_repos_push
			;;
		git)
			root="$(repo_root)"
			if [[ "${1:-}" =~ ^(push|pull|fetch|clone|ls-remote)$ ]]; then
				prepare_ssh_auth "$root"
			fi
			git -C "$root" "$@"
			;;
		""|-h|--help)
			usage
			;;
		*)
			printf 'Unknown command: %s\n' "$subcmd" >&2
			usage >&2
			return 2
			;;
	esac
}

main "$@"

