#!/bin/bash

main () (
	bootstrap_bin "$@"
	input_paraphrase
	declare_strings "$@"
	declare_git_commands
	sync_gh_account || exit 1
	declare_ssh_auth_eval
	add_ssh_key_to_ssh_agent
	exec_git_command "$@"
)

bootstrap_bin () {
	local bin_dir="${INSTALL_BIN_DIR:-}"
	local cmd_name="${INSTALL_CMD_NAME:-git-bash}"
	local script_path
	local target_path=""

	script_path="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${THIS_FILE_NAME:-git.bash}"

	if [[ -z "$bin_dir" ]]; then
		if [[ -n "${PREFIX:-}" && -d "$PREFIX/bin" ]]; then
			bin_dir="$PREFIX/bin"
		else
			bin_dir="$HOME/.local/bin"
		fi
	fi

	target_path="$bin_dir/$cmd_name"

	if [[ "${1:-}" != "install" && -x "$target_path" ]]; then
		return 0
	fi

	mkdir -p "$bin_dir"
	cat > "$target_path" <<EOF
#!/bin/bash
REPO_PATH="\$PWD" exec "$script_path" "\$@"
EOF
	chmod +x "$target_path"

	echo "Info: Installed '$cmd_name' at '$target_path' (targets \$PWD)."

	if [[ "${1:-}" == "install" ]]; then
		exit 0
	fi
}



input_paraphrase () {
	pass_file="$HOME/.ssh-key-passphrase.txt"

	if [ -r "$pass_file" ] && [ -s "$pass_file" ]; then
		SSH_KEY_PASSPHRASE="$(cat "$pass_file")"
		echo "Loaded SSH passphrase from $pass_file."
	else
		read -rp "Enter SSH key passphrase: " SSH_KEY_PASSPHRASE
		printf '\n'
		printf '%s\n' "$SSH_KEY_PASSPHRASE" > "$pass_file"
		chmod 600 "$pass_file"
	fi

}

declare_strings () {
	REPO_NAME="git-fun"
	BRANCH_NAME="master"
	GH_EMAIL="diamond2sword@gmail.com"
	GH_NAME="diamond2sword"
	DEFAULT_GIT_COMMAND_NAME="push"
	THIS_FILE_NAME="git.bash"
	PROJECT_NAME="project"
	SSH_DIR_NAME=".ssh"
	SSH_KEY_FILE_NAME="id_ed25519"
	ROOT_PATH="$HOME"
	REPO_PATH="$(cd $(dirname ${BASH_SOURCE[0]}); pwd)"
	SSH_TRUE_DIR="$ROOT_PATH/$SSH_DIR_NAME"
	SSH_SYSTEM="ed25519"
	COMMIT_NAME="update project"
	SSH_KEY_PASSPHRASE="$(cat "$HOME/.ssh-key-passphrase.txt")"
	REPO_URL="https://github.com/$GH_NAME/$REPO_NAME"
	SSH_REPO_URL="git@github.com:$GH_NAME/$REPO_NAME"
}

recover_git_context () {
	local repo_dir="${REPO_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
	local remote_url=""
	local gh_login=""

	if [[ ! -d "$repo_dir/.git" && ! -f "$repo_dir/.git" ]]; then
		echo "Error: '$repo_dir' is not a git repository root (missing .git)." >&2
		return 1
	fi

	REPO_PATH="$repo_dir"
	BRANCH_NAME="${GIT_BRANCH:-$(git -C "$repo_dir" symbolic-ref --short HEAD 2>/dev/null || git -C "$repo_dir" rev-parse --abbrev-ref HEAD 2>/dev/null)}"

	remote_url="${GIT_REMOTE_URL:-$(git -C "$repo_dir" remote get-url origin 2>/dev/null || true)}"
	if [[ -n "$remote_url" ]]; then
		REPO_NAME="${GIT_REPO_NAME:-$(printf '%s' "$remote_url" | sed -E 's#\.git$##; s#.*/##')}"
		REPO_OWNER="${GIT_REPO_OWNER:-$(printf '%s' "$remote_url" | sed -E 's#^(https://github\.com/|git@github\.com:)([^/]+)/.*#\2#')}"
	else
		REPO_NAME="${GIT_REPO_NAME:-$(basename "$repo_dir")}"
		REPO_OWNER=""
	fi

	gh_login="$(gh api user --jq .login 2>/dev/null || true)"
	GH_NAME="${GH_USER:-$(git -C "$repo_dir" config --get user.name 2>/dev/null || git config --global --get user.name 2>/dev/null || printf '%s' "$gh_login")}"
	GH_EMAIL="${GH_EMAIL:-$(git -C "$repo_dir" config --get user.email 2>/dev/null || git config --global --get user.email 2>/dev/null || true)}"

	if [[ -n "$REPO_OWNER" && -n "$REPO_NAME" ]]; then
		REPO_URL="https://github.com/$REPO_OWNER/$REPO_NAME"
		SSH_REPO_URL="git@github.com:$REPO_OWNER/$REPO_NAME"
	elif [[ -n "$remote_url" ]]; then
		REPO_URL="$remote_url"
		SSH_REPO_URL="$remote_url"
	fi
}

sync_gh_account () {
	local active_user=""
	local cfg_name=""
	local cfg_email=""
	local target_user=""

	recover_git_context || return 1

	active_user="$(gh api user --jq .login 2>/dev/null || true)"
	target_user="${REPO_OWNER:-$GH_NAME}"

	# Specific account already logged in -> skip login
	if [[ -n "$target_user" && "$active_user" == "$target_user" ]]; then
		return 0
	fi

	# Otherwise (logged out or wrong account) -> login from scratch
	if [[ -n "$REPO_PATH" && -n "$REPO_NAME" && -e "$REPO_PATH/$REPO_NAME" ]]; then
		cfg_name="$(git -C "$REPO_PATH" config --get user.name 2>/dev/null || true)"
		cfg_email="$(git -C "$REPO_PATH" config --get user.email 2>/dev/null || true)"
		echo "Info: gh='${active_user:-none}', expected='$target_user'; marker '$REPO_PATH/$REPO_NAME' exists (user.name='$cfg_name', user.email='$cfg_email')."
		[[ -n "$cfg_name" ]] && GH_NAME="$cfg_name"
		[[ -n "$cfg_email" ]] && GH_EMAIL="$cfg_email"
	fi

	echo "Info: target gh account '$target_user' not active (current: '${active_user:-none}'). Logging in from scratch..."
	[[ -n "$target_user" ]] && GH_NAME="$target_user"
	login

	active_user="$(gh api user --jq .login 2>/dev/null || printf '%s' "$target_user")"
	GH_NAME="${GH_USER:-$(git -C "$REPO_PATH" config --get user.name 2>/dev/null || printf '%s' "$active_user")}"
	GH_EMAIL="${GH_EMAIL:-$(git -C "$REPO_PATH" config --get user.email 2>/dev/null || true)}"
}


exec_git_command () {
	main () (
		local git_command="$1"; shift
		local args="$*"

		declare_git_commands
		reset_credentials
		if [[ "$git_command" == "git" ]]; then
			ssh_auth_eval "git $args"
			return
		fi	
		echo "cmd: '$git_command $args'"
		eval "$git_command" "$args"
	)

	is_var_set () {
		local git_command="$1"
		! [[ "$git_command" ]] && {
			return
		}
		return 0
	}

	main "$@"
}

declare_git_commands () {
	view () {
		gh repo view --web
	}

	update_repos () {
		for_each_repo install_git_bash_to_repo
	}

	save_repos () (
		cmd() {
			repo_path="$HOME/$1"
			goto "$repo_path"
			echo -e "\nInfo: In $repo_path"
			./git.bash push
		}
		for_each_repo cmd
	)

	for_each_repo () {
		local cmd=$1
		local list
		list=($(find "$HOME"/**/git.bash | rev | cut -d '/' -f2 | rev))
		for repo_name in "${list[@]}"; do
			$cmd "$repo_name"
		done
	}

	# install_git_bash_to_repo () {
	# 	local repo_name="$1"
	# 	local repo_path="$HOME/$repo_name"
	# 	goto "$repo_path"
	# 	# get branch name
	# 	local branch_name
	# 	branch_name="$(git rev-parse --abbrev-ref HEAD)"
	# 	# copy files
	# 	cp -rf "$REPO_PATH/git.bash" "$repo_path"
	# 	rm -rf "$REPO_PATH/.ssh"
	# 	# change git.bash content
	# 	echo "$(cat "$repo_path/git.bash" | sed "s/REPO_NAME=\".*\"/REPO_NAME=\"$repo_name\"/" | sed "s/BRANCH_NAME=\".*\"/BRANCH_NAME=\"$branch_name\"/")" > "$repo_path/git.bash"
	# }

	login () {
		local passphrase="$SSH_KEY_PASSPHRASE"
		local system="$SSH_SYSTEM"
		local ssh_key_title="termux"

		reset_credentials

		gh auth logout --hostname github.com --user $GH_NAME --no-revoke

		gh auth login -p ssh --skip-ssh-key -w -s read:gpg_key,admin:public_key,admin:ssh_signing_key,delete_repo

		rm -rf $HOME/.ssh

		expect << EOF
			spawn ssh-keygen -t "$system" -C "$GH_EMAIL"
			expect {
				-re {Enter file in which to save the key} {
					send "\r"
					exp_continue
				}
				-re {empty for no passphrase} {
					send "$passphrase\r"
					exp_continue
				}
				-re {Enter same passphrase again} {
					send "$passphrase\r"
					exp_continue
				}
				eof
			}
EOF

		local key_path="$HOME/.ssh/id_$system"
		chmod 600 "$key_path"
		eval "$(ssh-agent -s)"

		expect << EOF
			spawn ssh-add "$key_path"
			expect {
				-re {Enter passphrase for} {
					send "$passphrase\r"
					exp_continue
				}
				eof
			}
EOF

		cat "$key_path.pub"

		gh ssh-key add "$key_path.pub" -t "termux"

		delete_ssh_keys_except_last
	}

	delete_ssh_keys_except_last()
	{
		local list
		list=$(gh ssh-key list)
		echo "$list" |
		grep -v "$(echo "$list" | awk '{print $4}' | sort | tail -n 1)" |
		awk '{print $5}' | xargs -I {} gh ssh-key delete {} --yes
	}

	fix_ahead_commits () {
		mkdir -p "$REPO_PATH.bak"
		cp -r "$REPO_PATH/"* "$REPO_PATH.bak"
		git checkout "$BRANCH_NAME"
		git pull -s recursive -X theirs
		git reset --hard origin/$BRANCH_NAME
	}

	rebase () {
		goto "$REPO_PATH"
		ssh_auth_eval "git pull origin $BRANCH_NAME --rebase --autostash"
		ssh_auth_eval "git rebase --continue"
	}

	clone () {
		local repo_name="$1"
		goto "$HOME"
		gh repo clone "$repo_name"
	}

	reset_credentials () {
		goto "$REPO_PATH"
		git config --global --unset credential.helper
		git config --system --unset credential.helper
		git config --global user.name "$GH_NAME"
		git config --global user.email "$GH_EMAIL"
	}

	push () {
		[[ $1 ]] && COMMIT_NAME="$1"
		goto "$REPO_PATH"
		git add .
		git commit -m "$COMMIT_NAME"
		git remote set-url origin "$SSH_REPO_URL"
		ssh_auth_eval "git push -u origin $BRANCH_NAME"
	}

	goto () {
		cd "$1" || {
			echo "Info: Cannot CD to $1"
			exit 1
		}
		echo "Info: In $1"
	}

	reclone () {
		local repo_name="$1"
		rm -rf "$HOME/$repo_name"
		clone "$repo_name"
	}
}

add_ssh_key_to_ssh_agent () {
	mkdir -p "$HOME/.ssh/agent" && chmod 700 "$HOME/.ssh/agent"
	unset SSH_AUTH_SOCK SSH_AGENT_PID
	eval "$(ssh-agent -s)"
	ssh_auth_eval ssh-add "$SSH_TRUE_DIR/$SSH_KEY_FILE_NAME"
}


declare_ssh_auth_eval () {
eval "$(cat <<- "EOF"
	ssh_auth_eval () {
		command="$@"
		ssh_key_passphrase="$SSH_KEY_PASSPHRASE"
		expect << EOF2
			spawn $command
			expect {
				-re {Enter passphrase for} {
					send "$ssh_key_passphrase\r"
					exp_continue
				}
				-re {Are you sure you want to continue connecting} {
					send "yes\r"
					exp_continue
				}
				eof
			}
		EOF2
	}
EOF
)"
}

main "$@"
