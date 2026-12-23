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


sync_gh() {
	local root="$1"
	local target="${2:-$(origin_owner "$root" || true)}"
	local attempt=0
	local active=""

	command -v gh >/dev/null 2>&1 || return 0
	[[ -n "$target" ]] || return 0

	while true; do
		active="$(gh api user --jq .login 2>/dev/null || true)"
		if [[ "$active" == "$target" ]]; then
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

	ensure_gh_ssh_key "$target"
}


cmd_push() {
	local root branch msg="${1:-update project}"
	root="$(repo_root)"
	branch="$(current_branch "$root")"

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

	git -C "$root" fetch origin "$branch"
	git -C "$root" pull --rebase --autostash origin "$branch"
}

cmd_repos_push() {
	local -a repos=()
	local repo

	mapfile -d '' -t repos < <(find "$HOME" -maxdepth 3 -name .git -type d -print0 2>/dev/null)
	for gitdir in "${repos[@]}"; do
		repo="$(dirname -- "$gitdir")"
		printf '==> %s\n' "$repo"
		REPO_PATH="$repo" cmd_push "auto-sync" || true
	done
}

main() {
	local subcmd="${1:-}"
	shift || true

	case "$subcmd" in
		install)
			install_wrapper "${1:-}" "${2:-}"
			;;
		push)
			sync_gh "$(repo_root)"
			cmd_push "${1:-update project}"
			;;
		rebase)
			cmd_rebase
			;;
		sync-gh)
			sync_gh "$(repo_root)" "${1:-}"
			;;
		web)
			gh repo view --web -R "$(repo_root)"
			;;
		repos-push)
			cmd_repos_push
			;;
		git)
			git -C "$(repo_root)" "$@"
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

