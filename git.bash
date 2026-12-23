#!/usr/bin/env bash
set -euo pipefail

GIT_BASH_RAW_URL="${GIT_BASH_RAW_URL:-}"

usage() {
	cat <<'EOF'
Usage:
  git-bash install [bin_dir] [cmd_name]
  git-bash update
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

script_self_path() {
	cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && printf '%s/%s\n' "$PWD" "$(basename -- "${BASH_SOURCE[0]}")"
}

repo_root() {
	local dir="${REPO_PATH:-$PWD}"
	git -C "$dir" rev-parse --show-toplevel 2>/dev/null || {
		printf 'Error: %s is not inside a git repository.\n' "$dir" >&2
		return 1
	}
}

repo_dir_for_script() {
	local self_path dir
	self_path="$(script_self_path)"
	dir="$(dirname -- "$self_path")"
	git -C "$dir" rev-parse --show-toplevel 2>/dev/null || true
}

resolve_git_bash_raw_url() {
	if [[ -n "${GIT_BASH_RAW_URL:-}" ]]; then
		printf '%s\n' "$GIT_BASH_RAW_URL"
		return 0
	fi

	local root url owner repo branch self_path rel_path
	root="$(repo_dir_for_script)"
	[[ -n "$root" ]] || return 1

	url="$(git -C "$root" remote get-url origin 2>/dev/null || true)"
	[[ -n "$url" ]] || return 1

	url="${url%.git}"
	if [[ "$url" =~ ^https://github\.com/([^/]+)/([^/]+)$ ]]; then
		owner="${BASH_REMATCH[1]}"
		repo="${BASH_REMATCH[2]}"
	elif [[ "$url" =~ ^git@github\.com:([^/]+)/([^/]+)$ ]]; then
		owner="${BASH_REMATCH[1]}"
		repo="${BASH_REMATCH[2]}"
	else
		return 1
	fi

	branch="$(git -C "$root" symbolic-ref --short HEAD 2>/dev/null || true)"
	if [[ -z "$branch" ]]; then
		branch="$(git -C "$root" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's#^origin/##' || true)"
	fi
	branch="${branch:-main}"

	self_path="$(script_self_path)"
	rel_path="${self_path#"$root"/}"
	[[ "$rel_path" != "$self_path" && -n "$rel_path" ]] || rel_path="git.bash"

	printf 'https://raw.githubusercontent.com/%s/%s/%s/%s\n' "$owner" "$repo" "$branch" "$rel_path"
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

resolve_repo_completion_path() {
	local repo_dir="$1"
	local p1="$repo_dir/functions/_git-bash"
	local p2="$repo_dir/.zsh/completions/_git-bash"

	if [[ -f "$p1" ]]; then
		printf '%s\n' "$p1"
		return 0
	fi
	if [[ -f "$p2" ]]; then
		printf '%s\n' "$p2"
		return 0
	fi
	return 1
}

install_wrapper() {
	local bin_dir="${1:-${PREFIX:+$PREFIX/bin}}"
	local cmd_name="${2:-git-bash}"
	local src_path script_dir target_path comp_src comp_dst stale_git_comp

	bin_dir="${bin_dir:-$HOME/.local/bin}"
	src_path="$(script_self_path)"
	script_dir="$(dirname -- "$src_path")"
	target_path="$bin_dir/$cmd_name"

	mkdir -p -- "$bin_dir"
	cat >"$target_path" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REPO_PATH="\$PWD" exec "$src_path" "\$@"
EOF
	chmod 0755 "$target_path"
	printf 'Installed shim %s -> %s\n' "$target_path" "$src_path"

	stale_git_comp="${PREFIX:-$HOME/.local}/share/zsh/site-functions/_git"
	if [[ -f "$stale_git_comp" ]] && head -n 1 -- "$stale_git_comp" | grep -q '^#compdef git$'; then
		rm -f -- "$stale_git_comp"
		printf 'Removed shim %s (delegating to git plugin).\n' "$stale_git_comp"
	fi

	comp_src="$(resolve_repo_completion_path "$script_dir" || true)"
	comp_dst="${PREFIX:-$HOME/.local}/share/zsh/site-functions/_git-bash"

	if [[ -n "$comp_src" ]]; then
		mkdir -p -- "$(dirname -- "$comp_dst")"
		cp -f -- "$comp_src" "$comp_dst"
		chmod 0644 "$comp_dst"
		rm -f -- "${ZDOTDIR:-$HOME}/.zcompdump"* 2>/dev/null || true
		printf 'Installed zsh completion -> %s\n' "$comp_dst"
		printf 'Restart your Zsh session (e.g. exec zsh) to activate completion.\n'
	else
		printf 'Info: no completion file found (skipping).\n' >&2
	fi
}

colorize_diff() {
	if [[ -t 2 && "${TERM:-}" != "dumb" ]]; then
		awk '
			/^@@/           { printf "\033[36m%s\033[0m\n", $0; next }
			/^\+[^+]/       { printf "\033[32m%s\033[0m\n", $0; next }
			/^-[^-]/        { printf "\033[31m%s\033[0m\n", $0; next }
			/^(---|\+\+\+)/ { printf "\033[1m%s\033[0m\n", $0; next }
			{ print }
		'
	else
		cat
	fi
}

completion_raw_urls() {
	local raw_url="${1:-}"
	local base_url

	if [[ -n "${GIT_BASH_COMP_RAW_URL:-}" ]]; then
		printf '%s\n' "$GIT_BASH_COMP_RAW_URL"
		return 0
	fi

	[[ -n "$raw_url" ]] || return 1

	if [[ "$raw_url" == */git.bash ]]; then
		base_url="${raw_url%/git.bash}"
	else
		base_url="${raw_url%/*}"
	fi

	printf '%s/functions/_git-bash\n' "$base_url"
	printf '%s/.zsh/completions/_git-bash\n' "$base_url"
}

fetch_completion_remote() {
	local raw_url="$1"
	local out_file="$2"
	local url

	while IFS= read -r url; do
		[[ -n "$url" ]] || continue
		if curl -fsSL --max-time 5 "$url" -o "$out_file" 2>/dev/null && [[ -s "$out_file" ]]; then
			printf '%s\n' "$url"
			return 0
		fi
		: >"$out_file"
	done < <(completion_raw_urls "$raw_url" || true)

	return 1
}

sync_completion_from_remote() {
	local force_prompt="${1:-0}"
	local raw_url="${2:-}"
	local comp_url comp_dst repo_dir repo_comp diff_out answer updated=0
	local tmp_comp=""

	comp_dst="${PREFIX:-$HOME/.local}/share/zsh/site-functions/_git-bash"
	tmp_comp="$(mktemp)"
	trap 'rm -f -- "${tmp_comp:-}"' RETURN

	if ! comp_url="$(fetch_completion_remote "$raw_url" "$tmp_comp")"; then
		[[ "$force_prompt" -eq 1 ]] && printf 'Info: could not fetch completion from functions/_git-bash or .zsh/completions/_git-bash\n' >&2
		return 0
	fi

	if [[ -f "$comp_dst" ]] && cmp -s -- "$comp_dst" "$tmp_comp"; then
		[[ "$force_prompt" -eq 1 ]] && printf 'zsh completion is already up to date.\n'
		return 0
	fi

	printf '\033[33mCompletion update available (%s):\033[0m\n' "$comp_url" >&2
	if [[ -f "$comp_dst" ]]; then
		diff_out="$(diff -u --label "local: $comp_dst" --label "remote: $comp_url" "$comp_dst" "$tmp_comp" || true)"
	else
		diff_out="$(diff -u --label "local: (missing)" --label "remote: $comp_url" /dev/null "$tmp_comp" || true)"
	fi

	if [[ "$force_prompt" -eq 1 ]]; then
		printf '%s\n' "$diff_out" | colorize_diff >&2
	else
		printf '%s\n' "$diff_out" | sed -n '1,60p' | colorize_diff >&2
		printf 'Run "git-bash update" to apply.\n' >&2
		return 0
	fi

	if [[ ! -t 0 || ! -t 2 ]]; then
		return 0
	fi

	printf 'Apply zsh completion update via curl? [y/N] ' >&2
	IFS= read -r answer </dev/tty || answer=""
	case "${answer:-N}" in
		y|Y|yes|YES)
			mkdir -p -- "$(dirname -- "$comp_dst")"
			cp -f -- "$tmp_comp" "$comp_dst"
			chmod 0644 "$comp_dst"
			printf 'Updated %s\n' "$comp_dst"
			updated=1

			repo_dir="$(dirname -- "$(script_self_path)")"
			if repo_comp="$(resolve_repo_completion_path "$repo_dir")" && ! cmp -s -- "$repo_comp" "$tmp_comp"; then
				cp -f -- "$tmp_comp" "$repo_comp"
				chmod 0644 "$repo_comp"
				printf 'Synced repo completion -> %s\n' "$repo_comp"
			fi

			rm -f -- "${ZDOTDIR:-$HOME}/.zcompdump"* 2>/dev/null || true
			printf 'Restart your Zsh session (e.g. exec zsh) to reload completion.\n'
			;;
		*)
			printf 'Skipped completion update.\n' >&2
			;;
	esac
	return "$updated"
}

update_from_remote() {
	local force_prompt="${1:-0}"
	local raw_url="" self_path diff_out answer script_applied=0
	local tmp_remote=""

	command -v curl >/dev/null 2>&1 || {
		[[ "$force_prompt" -eq 1 ]] && printf 'Error: curl not found.\n' >&2
		return 0
	}

	raw_url="$(resolve_git_bash_raw_url || true)"
	if [[ -z "$raw_url" ]]; then
		[[ "$force_prompt" -eq 1 ]] && printf 'Info: cannot derive remote URL from git origin (set GIT_BASH_RAW_URL).\n' >&2
		return 0
	fi

	self_path="$(script_self_path)"
	tmp_remote="$(mktemp)"
	trap 'rm -f -- "${tmp_remote:-}"' RETURN

	if ! curl -fsSL --max-time 5 "$raw_url" -o "$tmp_remote" 2>/dev/null || [[ ! -s "$tmp_remote" ]]; then
		[[ "$force_prompt" -eq 1 ]] && printf 'Info: could not fetch %s\n' "$raw_url" >&2
		return 0
	fi

	if cmp -s -- "$self_path" "$tmp_remote"; then
		[[ "$force_prompt" -eq 1 ]] && printf 'git-bash is already up to date.\n'
	else
		printf '\033[33mUpdate available for git-bash (%s):\033[0m\n' "$raw_url" >&2
		diff_out="$(diff -u --label "local: $self_path" --label "remote: $raw_url" "$self_path" "$tmp_remote" || true)"

		if [[ "$force_prompt" -eq 1 ]]; then
			printf '%s\n' "$diff_out" | colorize_diff >&2
		else
			printf '%s\n' "$diff_out" | sed -n '1,60p' | colorize_diff >&2
			printf 'Run "git-bash update" to apply.\n' >&2
			sync_completion_from_remote 0 "$raw_url" || true
			return 0
		fi

		if [[ ! -t 0 || ! -t 2 ]]; then
			return 0
		fi

		printf 'Apply update via curl? [y/N] ' >&2
		IFS= read -r answer </dev/tty || answer=""
		case "${answer:-N}" in
			y|Y|yes|YES)
				cp -f -- "$tmp_remote" "$self_path"
				chmod 0755 "$self_path"
				printf 'Updated %s\n' "$self_path"
				script_applied=1
				;;
			*)
				printf 'Skipped update.\n' >&2
				;;
		esac
	fi

	if [[ "$force_prompt" -eq 1 || "$script_applied" -eq 1 ]]; then
		sync_completion_from_remote "$force_prompt" "$raw_url" || true
	fi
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
	export REPO_PATH="${REPO_PATH:-$PWD}"

	case "$subcmd" in
		install)
			install_wrapper "${1:-}" "${2:-}"
			return 0
			;;
		update)
			update_from_remote 1
			return 0
			;;
		""|-h|--help)
			usage
			return 0
			;;
	esac

	if [[ "${GIT_BASH_NO_UPDATE_CHECK:-0}" != "1" ]]; then
		update_from_remote 0 || true
	fi

	case "$subcmd" in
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
		*)
			printf 'Unknown command: %s\n' "$subcmd" >&2
			usage >&2
			return 2
			;;
	esac
}

main "$@"

