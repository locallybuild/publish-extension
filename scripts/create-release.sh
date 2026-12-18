#!/usr/bin/env bash
# Creates the GitHub release for the tag with every archive and .sha256 file
# that check-dist.sh accepted, and the metadata.json metadata.sh wrote.
#
# If the release already exists (a re-run), it must already hold exactly
# those files with the same bytes, compared by the SHA-256 GitHub records for
# each asset or, without one, by downloading it. Then nothing is uploaded and
# the step passes. Anything missing, extra or different fails the step; the
# release is never changed, and no asset is ever replaced or deleted.
#
# Reads INPUT_TAG, INPUT_DIST, INPUT_RELEASE_NOTES (a notes file; empty means
# GitHub's generated notes), GH_REPO and GH_TOKEN (for gh), RUNNER_TEMP (for
# check-dist.sh's targets file) and GITHUB_OUTPUT. Writes the release-url
# output.
set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

tag=${INPUT_TAG:?INPUT_TAG is required}
dist=${INPUT_DIST:-dist}
notes=${INPUT_RELEASE_NOTES-}
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GH_REPO:?GH_REPO is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

[[ $tag =~ $semver_tag_re ]] || fail "tag must look like v1.2.3, got '$tag'"

targets="$RUNNER_TEMP/publish-extension/targets"
[ -f "$targets" ] || fail "no list of targets: run check-dist.sh before create-release.sh"

if [ -n "$notes" ] && [ ! -f "$notes" ]; then
	fail "release-notes file '$notes' doesn't exist"
fi

work=$(mktemp -d "$RUNNER_TEMP/publish-extension/release.XXXXXX")
trap 'rm -rf "$work"' EXIT

# The files to release, one name per line.
expected="$work/expected"
while read -r _ _ archive sidecar _; do
	printf '%s\n%s\n' "$archive" "$sidecar"
done <"$targets" >"$expected"
[ ! -f "$dist/metadata.json" ] || printf 'metadata.json\n' >>"$expected"

set_release_url() {
	printf 'release-url=%s\n' "$1" >>"$GITHUB_OUTPUT"
	if [ -n "${GITHUB_STEP_SUMMARY-}" ]; then
		printf 'Release: %s\n\n' "$1" >>"$GITHUB_STEP_SUMMARY"
	fi
}

# remote_sha256 id digest prints the SHA-256 of a release asset: from its
# digest when GitHub recorded one, otherwise by downloading it.
remote_sha256() {
	local id=$1 digest=$2
	digest=$(printf '%s' "$digest" | tr 'A-F' 'a-f')
	if [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]]; then
		printf '%s\n' "${digest#sha256:}"
		return
	fi
	gh api -H 'Accept: application/octet-stream' "repos/$GH_REPO/releases/assets/$id" >"$work/asset" || return 1
	sha256_hex <"$work/asset"
}

# compare_release checks an existing release holds exactly the expected
# files, printing an error for each difference.
compare_release() {
	local release=$1 failed=0 id name digest want got
	jq -r '.assets[] | [.id, .name, (.digest // "")] | @tsv' <"$release" >"$work/assets"

	while IFS=$'\t' read -r id name digest; do
		if ! grep -qxF -- "$name" "$expected"; then
			error "$name is on the existing release $tag but isn't in $dist"
			failed=1
		fi
	done <"$work/assets"

	while read -r name; do
		if ! IFS=$'\t' read -r id _ digest < <(awk -F'\t' -v n="$name" '$2 == n' "$work/assets") || [ -z "$id" ]; then
			error "$name is missing from the existing release $tag"
			failed=1
			continue
		fi
		want=$(sha256_hex <"$dist/$name")
		if ! got=$(remote_sha256 "$id" "$digest"); then
			error "couldn't download $name from the existing release $tag to compare it"
			failed=1
		elif [ "$got" != "$want" ]; then
			error "$name on the existing release $tag differs from $dist/$name"
			failed=1
		fi
	done <"$expected"

	return "$failed"
}

encoded_tag=$(jq -rn --arg t "$tag" '$t | @uri')
if gh api "repos/$GH_REPO/releases/tags/$encoded_tag" >"$work/release.json" 2>"$work/lookup.err"; then
	if ! compare_release "$work/release.json"; then
		fail "release $tag already exists with different assets. The action never replaces or deletes release assets: if this version hasn't been submitted to Locally, delete the release and re-run; otherwise release a new version"
	fi
	url=$(jq -r .html_url <"$work/release.json")
	notice "release $tag already has these $(wc -l <"$expected" | tr -d ' ') files, so nothing was uploaded: $url"
	set_release_url "$url"
	exit 0
fi

if ! grep -qF '(HTTP 404)' "$work/lookup.err"; then
	fail "couldn't look up release $tag: $(tr -s '\r\n' '  ' <"$work/lookup.err")"
fi

args=(release create "$tag" --verify-tag --title "$tag")
# A pre-release version (v1.2.3-rc.1) makes a pre-release; build metadata
# (v1.2.3+build.1) on its own doesn't.
if [[ ${tag%%+*} == *-* ]]; then
	args+=(--prerelease)
fi
if [ -n "$notes" ]; then
	args+=(--notes-file "$notes")
else
	args+=(--generate-notes)
fi
while read -r name; do
	args+=("$dist/$name")
done <"$expected"

if ! gh "${args[@]}"; then
	fail "couldn't create release $tag"
fi
# Ask GitHub for the URL rather than trusting what gh printed.
if ! url=$(gh api "repos/$GH_REPO/releases/tags/$encoded_tag" --jq .html_url) || [ -z "$url" ]; then
	fail "created release $tag but couldn't read its URL from GitHub"
fi
notice "created release $tag: $url"
set_release_url "$url"
