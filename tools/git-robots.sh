# Installed as git-robots in the home development container.
set -euo pipefail

die() { echo "git robots: $*" >&2; exit 1; }
if (( $# > 1 )) || [[ ${1:-} == -* ]]; then
  die 'usage: git robots [topic]'
fi

top=$(git rev-parse --show-toplevel)
# Linked worktrees share a remote with the original clone.
common=$(git rev-parse --path-format=absolute --git-common-dir)
if [[ $common == */.git ]]; then top=${common%/.git}; fi
repo=$(git config --get robots.repo || basename "$top")
[[ $repo =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || die 'set robots.repo to the clone directory name on robots'
url="robot@robots:/home/robot/dev/$repo"
if ! git remote get-url robots >/dev/null 2>&1; then
  git remote add -t 'robot/*' robots "$url"
  git remote set-url --push robots file:///dev/null
fi
[[ $(git remote get-url robots) == "$url" ]] || die "existing robots remote does not match $url"

git fetch --no-tags --no-recurse-submodules --prune --refmap= robots \
  '+refs/heads/robot/*:refs/remotes/robots/robot/*'
if (( $# == 0 )); then
  git for-each-ref --sort=-committerdate \
    --format='%(refname:strip=3)  %(objectname:short)  %(subject)' refs/remotes/robots/robot/
  exit 0
fi

branch="robot/${1#robot/}"
git check-ref-format "refs/heads/$branch" || die 'invalid topic'
ref="refs/remotes/robots/$branch"
git show-ref --verify --quiet "$ref" || die "no handoff named $branch"
[[ -z $(git status --porcelain) ]] || die 'commit or stash local work before switching'
if git show-ref --verify --quiet "refs/heads/$branch"; then
  git merge-base --is-ancestor "refs/heads/$branch" "$ref" || die "local $branch has independent commits; compare with $ref"
  git switch --no-guess "$branch"
  git merge --ff-only "$ref"
else
  git switch --no-track -c "$branch" "$ref"
fi
