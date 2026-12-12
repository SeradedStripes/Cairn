#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
	echo "Usage: $0 v<version>" >&2
	exit 2
fi

tag=$1
remote=main
case "$tag" in
	v*) ;;
	*)
		echo 'release tag must start with v' >&2
		exit 2
		;;
esac

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
	echo 'release tag script must run inside a Git worktree' >&2
	exit 1
}

git check-ref-format "refs/tags/${tag}" || {
	echo "invalid Git tag: ${tag}" >&2
	exit 2
}

if git rev-parse --quiet --verify "refs/tags/${tag}" >/dev/null; then
	echo "tag already exists: ${tag}" >&2
	exit 1
fi

if [ -n "$(git status --porcelain)" ]; then
	echo 'refusing to tag with uncommitted changes' >&2
	exit 1
fi

git tag --annotate "$tag" --message "Release ${tag}"
echo "Created local tag ${tag} at $(git rev-parse --short HEAD)."
git push "$remote" "refs/tags/${tag}"
echo "Pushed tag ${tag} to ${remote}."
