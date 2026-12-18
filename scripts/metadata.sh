#!/usr/bin/env bash
# Reads the extension's metadata by running the binary built for this
# runner with `metadata`, as Locally does when it installs the extension,
# and writes it to <dist>/metadata.json, which create-release.sh attaches to
# the release. Locally reads it from there to show what the extension
# requires and the licence agreements it asks for before anyone downloads
# it. The binary is the publisher's own, run in the publisher's own job:
# Locally never runs it.
#
# The metadata must name this extension and the tag's version. It's written
# sorted and compact, so the same binary always writes the same bytes and a
# re-run can compare it with the release's.
#
# Reads INPUT_EXTENSION, INPUT_TAG, INPUT_DIST, RUNNER_TEMP (for
# check-dist.sh's targets file), RUNNER_OS and RUNNER_ARCH.
# PUBLISH_EXTENSION_PLATFORM ("<os>/<arch>") overrides the runner's
# platform, for the tests only.
set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

extension=${INPUT_EXTENSION:?INPUT_EXTENSION is required}
tag=${INPUT_TAG:?INPUT_TAG is required}
dist=${INPUT_DIST:-dist}
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"

[[ $tag =~ $semver_tag_re ]] || fail "tag must look like v1.2.3, got '$tag'"
version=${tag#v}

targets="$RUNNER_TEMP/publish-extension/targets"
[ -f "$targets" ] || fail "no list of targets: run check-dist.sh before metadata.sh"

# The most metadata the action reads: far more than any extension declares.
max_metadata_bytes=1048576

platform=${PUBLISH_EXTENSION_PLATFORM-}
if [ -z "$platform" ]; then
	case ${RUNNER_OS-} in
	Linux) os=linux ;;
	macOS) os=darwin ;;
	*) fail "the action runs on Linux and macOS runners, not '${RUNNER_OS-}'" ;;
	esac
	case ${RUNNER_ARCH-} in
	X64) arch=amd64 ;;
	ARM64) arch=arm64 ;;
	*) fail "the action runs on X64 and ARM64 runners, not '${RUNNER_ARCH-}'" ;;
	esac
	platform="$os/$arch"
fi
os=${platform%/*} arch=${platform#*/}

archive=
while read -r t_os t_arch t_archive _ _; do
	if [ "$t_os" = "$os" ] && [ "$t_arch" = "$arch" ]; then
		archive=$t_archive
	fi
done <"$targets"
[ -n "$archive" ] || fail "there's no $os-$arch archive to read the extension's metadata from: build one, or run the job on a runner for one of the archives built"

work=$(mktemp -d "$RUNNER_TEMP/publish-extension/metadata.XXXXXX")
trap 'rm -rf "$work"' EXIT

binary="locally-extension-$extension"
tar -xzf "$dist/$archive" -C "$work" "$binary" || fail "$archive: couldn't extract $binary"
chmod +x "$work/$binary"

# Run it from an empty directory with only PATH, a fresh HOME and TMPDIR, so
# it doesn't get the job's environment: with id-token: write that includes
# ACTIONS_ID_TOKEN_REQUEST_URL / _TOKEN, which could mint a token to submit
# to Locally, and the job's ACTIONS_RUNTIME_TOKEN. This matters when the
# archives were built in another, less privileged job. It isn't a sandbox:
# the binary can still read the runner's files.
mkdir "$work/home" "$work/tmp" "$work/cwd"
run=(env -i PATH="$PATH" HOME="$work/home" TMPDIR="$work/tmp" "$work/$binary" metadata)
if command -v timeout >/dev/null 2>&1; then
	run=(timeout 60 "${run[@]}")
fi
if ! (cd "$work/cwd" && "${run[@]}") 2>"$work/stderr" | head -c "$((max_metadata_bytes + 1))" >"$work/raw"; then
	why=$(head -c 2000 "$work/stderr" | tr -s '\r\n' '  ')
	fail "\`$binary metadata\` failed: ${why:-it exited non-zero}"
fi
if [ "$(file_size "$work/raw")" -gt "$max_metadata_bytes" ]; then
	fail "\`$binary metadata\` printed more than $max_metadata_bytes bytes"
fi
if ! jq -e 'type == "object"' "$work/raw" >/dev/null 2>&1; then
	fail "\`$binary metadata\` didn't print a JSON object"
fi

got_name=$(jq -r '.name // ""' "$work/raw")
got_version=$(jq -r '.version // ""' "$work/raw")
failed=0
if [ "$got_name" != "$extension" ]; then
	error "the metadata names extension '$got_name', not $extension"
	failed=1
fi
if [ "$got_version" != "$version" ]; then
	error "the metadata's version is '$got_version', not $version (the tag's): build with the version stamped from the tag"
	failed=1
fi
[ "$failed" -eq 0 ] || exit 1

[ ! -e "$dist/metadata.json" ] || fail "$dist/metadata.json already exists: the action writes it"
jq -cS . "$work/raw" >"$dist/metadata.json"

agreements=$(jq -r '[.licenceAgreements[]?.name] | join(", ")' "$dist/metadata.json")
requires=$(jq -r '[.requires[]? | .extension + (if .optional then " (optional)" else "" end)] | join(", ")' "$dist/metadata.json")
if [ -n "${GITHUB_STEP_SUMMARY-}" ]; then
	{
		printf '### Metadata\n\n'
		printf 'Read from the %s-%s binary.\n\n' "$os" "$arch"
		printf -- '- Requires: %s\n' "${requires:-nothing}"
		printf -- '- Licence agreements: %s\n\n' "${agreements:-none}"
	} >>"$GITHUB_STEP_SUMMARY"
fi
notice "read the metadata of $extension $version from its $os-$arch binary"
