###################################
##           GG Loader           ##
###################################

# Useful links
# - ZSH manual (https://zsh.sourceforge.io/Doc/Release/index.html#Top)
# - Variable modifiers (https://zsh.sourceforge.io/Doc/Release/Expansion.html#Modifiers)
# - Git shallow clone and update (https://stackoverflow.com/questions/41075972/how-to-update-a-git-shallow-clone)

# Do not load anything if git is not available.
if (( ! $+commands[git] )); then
    echo 'GGLoader: Please install git to use GGLoader.' >&2
    return 1
fi

typeset -A GGL_REPOS

# Helper function: Same as `$1=$2`, but will only happen if the name
# specified by `$1` is not already set.
_ggl_set_default () {
  local arg_name="$1"
  local arg_value="$2"
  eval "test -z \"\$$arg_name\" && typeset -g $arg_name='$arg_value'"
}

_ggl_set_default GGL_LOG /dev/null

_ggl_set_default GGL_HOME "$HOME/.cache/ggl"

# Usage:
#   _ggl_ensure_repo output_assoc_arr <args...>
# Returns 1, after printing an error, if the repository or the requested path is not available.
# TODO:
# - try to download only the minimum instead of the whole repository
_ggl_ensure_repo() {
  local repo_name full_local_path plugin_name args
  local start took clone_output

  local var=$1
  shift

  plugin_name=${1:l}
  repo_name=${plugin_name:h2}
  full_local_path="$GGL_HOME/$plugin_name"

  # A repository that is already there doesn't need to be cloned, even if the requested path is missing.
  if [[ ! -d "$full_local_path" && ! -e "$GGL_HOME/$repo_name/.git" ]]; then
    start=$(date +'%s')
    printf "Cloning repo [%s]..." ${repo_name}

    if ! clone_output=$(git clone --single-branch --depth 1 "https://github.com/$repo_name" "$GGL_HOME/$repo_name" 2>&1); then
      print -r -- "$clone_output" >>! $GGL_LOG
      printf "failed.\n"
      print -r -- "GGLoader: Unable to clone [$repo_name]:" >&2
      print -r -- "$clone_output" >&2
      return 1
    fi
    print -r -- "$clone_output" >>! $GGL_LOG

    took=$(( $(date +'%s') - $start ))
    printf "done. Took %ds.\n" $took
  fi

  # Register the repository before checking the path, so that `ggl update` can fetch a path added later.
  GGL_REPOS[$repo_name]="$GGL_HOME/$repo_name"

  if [[ ! -d "$full_local_path" ]]; then
    print -r -- "GGLoader: [$plugin_name] not found in repo [$repo_name], if it was added recently run \`ggl update\`." >&2
    return 1
  fi

  builtin typeset -A args
  args[name]=$plugin_name
  args[path]=$full_local_path

  eval "${var}=(${(kv)args})"
}

# Download and sources a zsh plugin
# Usage:
#   ggl bundle <github_user>/<repository>[/<path>] [<script_file_name>]
ggl-bundle() {
  builtin typeset -A bundle; _ggl_ensure_repo  'bundle' ${=@} || return 1

  bundle_file=${2:-${bundle[name]:t}.plugin.zsh}

  set --
  source "${bundle[path]}/$bundle_file"
}

# Download and sources a zsh theme
# Usage:
#   ggl theme <github_user>/<repository>[/<path>] [<script_file_name>]
ggl-theme() {
  builtin typeset -A theme; _ggl_ensure_repo  'theme' ${=@} || return 1

  theme_file=${2:-${theme[path]:t}.zsh-theme}

  set --
  source "${theme[path]}/$theme_file"
}

# Download a configuration repository and makes a symlink to home directory, if not exists.
# A `.` prefix is automatically added to the symlink created if the original file doesn't have any.
#
# Usage:
#   ggl config <github_user>/<repository>[/<path>] [<config_file_name>]
ggl-config() {
  local ln_source_file ln_target_file
  builtin typeset -A config; _ggl_ensure_repo  'config' ${=@} || return 1

  conf_file=${2:-${config[path]:t}.conf}

  ln_source_file=${config[path]}/$conf_file

  [[ $conf_file == .* ]] && ln_target_file=$HOME/$conf_file || ln_target_file=$HOME/.$conf_file

  if [[ ! -e "$ln_target_file" ]]; then
    ln -s $ln_source_file $ln_target_file
  fi
}

# Updates every plugin. Local changes to the repositories cloned by ggloader are discarded, while
# everything else (i.e. bundles installed with `install-local`) is never touched.
# Returns 1 if at least one repository can't be updated.
# Usage:
#   ggl update
# TODO:
# - try to update itself
# - accept argument in order to update single repositories
ggl-update() {
  local now update_log from_commit_id to_commit_id current_branch
  local repo_name repo_path git_output
  local -a repo_git
  local -i exit_code=0

  update_log="$GGL_HOME/update.log"
  touch $update_log

  now=$(date)

  printf "############ Updated on %s ############\n" ${now} >> $update_log
  for repo_name repo_path in "${(@kv)GGL_REPOS}"; do
    # Never touch a repository reached through a symlink, it's someone's working copy.
    if [[ "${repo_path:A}" != "${GGL_HOME:A}/$repo_name" ]]; then
      printf "Skipping repo [%s], it is a local install.\n" ${repo_name}
      continue
    fi

    if [[ ! -d "$repo_path/.git" ]]; then
      printf "Skipping repo [%s], it is not a git clone.\n" ${repo_name}
      continue
    fi

    # Without an explicit git dir, git could pick a parent repository or the one in $GIT_DIR.
    repo_git=(git -C "${repo_path:A}" --git-dir="${repo_path:A}/.git" --work-tree="${repo_path:A}")

    current_branch=$("${repo_git[@]}" symbolic-ref --quiet --short HEAD 2>>! $GGL_LOG)

    printf "Checking repo [%s:%s]... " ${repo_name} "${current_branch}"

    if [[ -z "$current_branch" ]]; then
      printf "failed.\n"
      print -r -- "GGLoader: Unable to update [$repo_name]: no branch checked out" >&2
      printf "Repo [%s] update failed\n" ${repo_name} >> $update_log
      exit_code=1
      continue
    fi

    from_commit_id=$("${repo_git[@]}" log --format="%H" -n 1 2>>! $GGL_LOG)

    if ! git_output=$({
      "${repo_git[@]}" fetch --depth 1 &&
      "${repo_git[@]}" reset --hard "origin/$current_branch" &&
      "${repo_git[@]}" clean -dfx
    } 2>&1); then
      print -r -- "$git_output" >>! $GGL_LOG
      printf "failed.\n"
      print -r -- "GGLoader: Unable to update [$repo_name]:" >&2
      print -r -- "$git_output" >&2
      printf "Repo [%s] update failed\n" ${repo_name} >> $update_log
      exit_code=1
      continue
    fi
    print -r -- "$git_output" >>! $GGL_LOG

    to_commit_id=$("${repo_git[@]}" log --format="%H" -n 1)

    if [[ ${from_commit_id} != ${to_commit_id} ]]; then
      printf "Repo [%s] updated: %s -> %s\n" ${repo_name} ${from_commit_id} ${to_commit_id} >> $update_log
      printf "updated to [%s].\n" ${to_commit_id}
    else
      printf "Repo [%s] already up to date\n" ${repo_name} >> $update_log
      printf "already up to date.\n"
    fi
  done

  printf "##################################################################\n\n" >> $update_log

  return $exit_code
}

# Install a local bundle
# Usage:
#   ggl install-local <absolute_source_path> <github_user>/<repository>[/<path>]
ggl-install-local() {
  local ln_source_file ln_target_file plugin_name 

  ln_source_file=$1
  plugin_name=${2:l}
  ln_target_file="$GGL_HOME/$plugin_name"

  if [[ ! -d "$ln_source_file" ]]; then
    ln_source_file=$(dirname $ln_source_file)
  fi

  if [[ ! -d "$ln_target_file" ]]; then
    mkdir -p "$(dirname $ln_target_file)"
    ln -s $ln_source_file $ln_target_file

    printf "Installed bundle [%s] from [%s]\n" $plugin_name $ln_source_file
  else
    printf "Bundle [%s] already installed from [%s]\n" $plugin_name $(readlink -f $ln_target_file)
  fi
}

ggl-completion () {

  cat <<EOF
#compdef ggl

local -a _ggl_cmds

_ggl_cmds=(
  'bundle:Install and load a plugin'
  'completion:Generate and print completion script'
  'help:Print this help'
  'theme:Install and load a theme'
  'update:Check installed bundle for updates'
)

_describe 'command' _ggl_cmds
EOF
}

ggl-help () {

  cat <<EOF

GGLoader is a very simple plugin management system for zsh. It makes it easy to
grab awesome shell scripts from GitHub and install it.

Usage: ggl <command> [args]

Commands:
  bundle       Install and load a plugin
  completion   Generate and print completion script
  help         Print this help
  theme        Install and load a theme
  update       Check installed bundle for updates
EOF
}

# A syntax sugar to avoid the `-` when calling ggloader commands. With this
# function, you can write `ggl-bundle` as `ggl bundle` and so on.
ggl () {
  local cmd="$1"
  if [[ -z "$cmd" ]]; then
    ggl-help >&2
    return 1
  fi
  shift

  if (( $+functions[ggl-$cmd] )); then
      "ggl-$cmd" "$@"
      return $?
  else
      echo "GGLoader: Unknown command: $cmd" >&2
      return 1
  fi
}
