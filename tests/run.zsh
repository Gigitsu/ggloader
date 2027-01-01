#!/usr/bin/env zsh
#
# GGLoader tests. Usage: zsh tests/run.zsh [<path_to_ggloader.zsh>]
#
# Every test runs in its own folder with its own $HOME, and github is replaced by local repositories.

emulate -L zsh

typeset -r LOADER=${${1:-${0:A:h:h}/ggloader.zsh}:A}
typeset -r ROOT=$(mktemp -d)
[[ -d "$ROOT" ]] || exit 1
trap 'rm -rf -- "${ROOT:?}"' EXIT

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GGL_HOME GGL_LOG
export GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0

typeset -i failures=0 checks=0 tests=0
typeset out rc T REMOTE CLONE

# Run some code in a new shell with ggloader loaded, sets $out and $rc
run() {
  out=$(cd $HOME && zsh -fc 'source $1; eval "$2"' zsh $LOADER "$1" 2>&1)
  rc=$?
}

check() {
  local description=$1
  shift
  checks+=1
  if "$@"; then
    print -r -- "  ok: $description"
  else
    failures+=1
    print -r -- "  FAILED: $description"
    print -r -- "  rc=$rc, output:"
    print -r -- "$out"
  fi
}

has() { [[ "$out" == *"$1"* ]] }
hasnt() { [[ "$out" != *"$1"* ]] }
ok() { (( rc == 0 )) }
ko() { (( rc != 0 )) }
same() { [[ "$1" == "$2" ]] }

commit() { git -C $1 add -A && git -C $1 commit -qm "$2" }

add_plugin() {
  mkdir -p $1/$2
  print -r -- "echo loaded-$2-$3" > $1/$2/$2.plugin.zsh
}

# Start a test with an empty home and a new user/repo repository
setup() {
  print -r -- "$1"
  tests+=1
  T=$ROOT/$tests
  REMOTE=$T/remote/user/repo
  CLONE=$T/home/.cache/ggl/user/repo
  mkdir -p $T/home
  export HOME=$T/home GIT_CONFIG_GLOBAL=$T/gitconfig

  git config --global user.name test
  git config --global user.email test@example.com
  git config --global init.defaultBranch main
  git config --global url."file://$T/remote/".insteadOf https://github.com/

  git init -q $REMOTE
  add_plugin $REMOTE a v1
  commit $REMOTE first
}

setup 'bundle: clone and load'
run 'ggl bundle user/repo/a'
check 'succeeds' ok
check 'loads the plugin' has loaded-a-v1

setup 'clone failure'
for cmd in bundle theme config; do
  run "ggl $cmd user/nope"
  check "$cmd: fails" ko
  check "$cmd: reports the repo" has 'Unable to clone [user/nope]'
  check "$cmd: shows the git error" has 'fatal:'
  check "$cmd: doesn't say done" hasnt 'done.'
  check "$cmd: doesn't try to source" hasnt 'no such file or directory:'
done
check 'config: no symlink created' test ! -L $HOME/.nope.conf
run 'ggl bundle user/nope; ggl bundle user/repo/a'
check 'following bundles are loaded' has loaded-a-v1

setup 'path missing from an existing clone'
run 'ggl bundle user/repo/a'
add_plugin $REMOTE b v1
commit $REMOTE second
run 'ggl bundle user/repo/b'
check 'fails' ko
check 'reports the path' has '[user/repo/b] not found in repo [user/repo]'
check "doesn't clone again" hasnt Cloning
run 'ggl bundle user/repo/b; ggl update && ggl bundle user/repo/b'
check 'is available after an update' has loaded-b-v1

setup 'update: cloned repo'
run 'ggl bundle user/repo/a; ggl update'
check 'succeeds' ok
check 'already up to date' has 'already up to date'
add_plugin $REMOTE a v2
commit $REMOTE second
run 'ggl bundle user/repo/a; ggl update && ggl bundle user/repo/a'
check 'loads the new version' has loaded-a-v2

setup 'update: failures'
git clone -q $REMOTE $T/remote/user/other
run 'ggl bundle user/repo/a; ggl bundle user/other/a'
add_plugin $T/remote/user/other a v2
commit $T/remote/user/other second
mv $REMOTE $REMOTE.off
run 'ggl bundle user/repo/a; ggl bundle user/other/a; ggl update'
check 'fails' ko
check 'reports the repo' has 'Unable to update [user/repo]'
check "doesn't say up to date" hasnt 'already up to date'
check 'other repos are updated' has 'updated to ['
mv $REMOTE.off $REMOTE
git -C $CLONE checkout -q --detach
run 'ggl bundle user/repo/a; ggl update'
check 'detached head: fails' ko
check 'detached head: is reported' has 'no branch checked out'

setup 'update: install-local is never touched'
git clone -q $REMOTE $T/dev
print '*.ign' > $T/dev/.gitignore
commit $T/dev unpushed
print '# edited' >> $T/dev/a/a.plugin.zsh
touch $T/dev/untracked $T/dev/secret.ign
head=$(git -C $T/dev rev-parse HEAD)
state=$(git -C $T/dev status --porcelain --ignored)
run "ggl install-local $T/dev user/repo; ggl bundle user/repo/a; ggl update"
check 'succeeds' ok
check 'loads the plugin' has loaded-a-v1
check 'is reported as skipped' has 'Skipping repo [user/repo]'
check 'commits are kept' same "$(git -C $T/dev rev-parse HEAD)" "$head"
check 'changes are kept' same "$(git -C $T/dev status --porcelain --ignored)" "$state"

setup 'update: symlinked owner folder is never touched'
git clone -q $REMOTE $T/dev/repo
print '# edited' >> $T/dev/repo/a/a.plugin.zsh
mkdir -p $HOME/.cache/ggl
ln -s $T/dev $HOME/.cache/ggl/user
run 'ggl bundle user/repo/a; ggl update'
check 'changes are kept' grep -q '# edited' $T/dev/repo/a/a.plugin.zsh

setup 'update: local path inside a cloned repo'
run 'ggl bundle user/repo/a'
add_plugin $T/dev local v1
run "ggl install-local $T/dev/local user/repo/local; ggl bundle user/repo/local; ggl update"
check 'the source is kept' test -f $T/dev/local/local.plugin.zsh

setup 'update: a parent repository is never touched'
git clone -q $REMOTE $HOME
print '# edited' >> $HOME/a/a.plugin.zsh
add_plugin $T/dev a local
run "ggl install-local $T/dev/a user/repo/a; ggl bundle user/repo/a; ggl update"
check 'is reported as skipped' has 'Skipping repo [user/repo]'
check 'changes are kept' grep -q '# edited' $HOME/a/a.plugin.zsh

setup 'update: $GIT_DIR is ignored'
git clone -q $REMOTE $T/dev
head=$(git -C $T/dev rev-parse HEAD)
run 'ggl bundle user/repo/a'
add_plugin $REMOTE a v2
commit $REMOTE second
run "ggl bundle user/repo/a; export GIT_DIR=$T/dev/.git; ggl update; ggl bundle user/repo/a"
check 'the cloned repo is updated' has loaded-a-v2
check 'the other repo is not' same "$(git -C $T/dev rev-parse HEAD)" "$head"

setup 'update: GGL_HOME behind a symlink'
ln -s $HOME $T/link
run "GGL_HOME=$T/link/ggl; ggl bundle user/repo/a; ggl update"
check 'cloned repos are still updated' has 'already up to date'

print
print -r -- "$checks checks, $failures failed"
(( failures == 0 ))
