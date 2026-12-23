#!/bin/bash

main () (
	input_paraphrase
	declare_strings "$@"
	sync_gh_account || exit 1
	declare_ssh_auth_eval
	add_ssh_key_to_ssh_agent
	exec_git_command "$@"
)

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

sync_gh_account () {
	local repo_dir="${REPO_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
	local remote_url=""
	local repo_owner=""
	local active_user=""

	if ! git -C "$repo_dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
		echo "Error: '$repo_dir' (containing git.bash) is not a git repository." >&2
		return 1
	fi

	remote_url="$(git -C "$repo_dir" remote get-url origin 2>/dev/null || true)"
	repo_owner="$(printf '%s' "$remote_url" | sed -E 's#^(https://github\.com/|git@github\.com:)([^/]+)/.*#\2#')"
	active_user="$(gh api user --jq .login 2>/dev/null || true)"

	if [[ -n "$repo_owner" && "$active_user" != "$repo_owner" ]]; then
		echo "Info: gh is '$active_user', repo needs '$repo_owner'. Switching..."
		if ! gh auth switch --hostname github.com --user "$repo_owner" >/dev/null 2>&1; then
			GH_NAME="$repo_owner"
			login
			active_user="$(gh api user --jq .login 2>/dev/null || printf '%s' "$repo_owner")"
		fi
	fi

	[[ -n "$active_user" ]] && GH_NAME="$active_user"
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
