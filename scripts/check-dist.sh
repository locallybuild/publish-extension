#!/usr/bin/env bash
# Checks the built archives in the dist directory before any are released.
# Locally reads every archive in the release, so the directory must hold only
# what it expects:
#
#   locally-extension-<name>-<os>-<arch>-v<version>.tar.gz
#   locally-extension-<name>-<os>-<arch>-v<version>.tar.gz.sha256
#
# where os is darwin, linux or windows, arch is amd64 or arm64 and version is
# the tag without its v. Each archive holds one regular file,
# locally-extension-<name> (.exe on windows); its .sha256 holds that binary's
# SHA-256 and file name in sha256sum format ("<hex>  <binary>").
#
# Reads INPUT_EXTENSION, INPUT_TAG, INPUT_DIST and RUNNER_TEMP. On success
# writes $RUNNER_TEMP/publish-extension/targets, one line per archive:
#
#   <os> <arch> <archive> <sidecar> <binary sha256>
#
# (file names relative to the dist directory) and appends a table of targets
# to $GITHUB_STEP_SUMMARY. Otherwise prints an ::error:: for every problem
# found and exits non-zero.
#
# PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES and PUBLISH_EXTENSION_MAX_BINARY_BYTES
# override the size limits. They exist for the tests only.
set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

extension=${INPUT_EXTENSION:?INPUT_EXTENSION is required}
tag=${INPUT_TAG:?INPUT_TAG is required}
dist=${INPUT_DIST:-dist}
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"

# The same limits Locally applies when it reads a release: 200 MiB per
# archive, and 512 MiB for the binary inside, which is the CLI's install cap.
max_archive_bytes=${PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES:-209715200}
max_binary_bytes=${PUBLISH_EXTENSION_MAX_BINARY_BYTES:-536870912}

[[ $tag =~ $semver_tag_re ]] || fail "tag must look like v1.2.3, got '$tag'"
version=${tag#v}

[ -d "$dist" ] || fail "the dist directory '$dist' doesn't exist; build the archives into it before this step"

targets_dir="$RUNNER_TEMP/publish-extension"
targets="$targets_dir/targets"
mkdir -p "$targets_dir"
rm -f "$targets"

prefix="locally-extension-$extension-"
suffix="-v$version.tar.gz"
expected="locally-extension-$extension-<os>-<arch>-v$version.tar.gz"

failed=0
archives=()
strays=()

shopt -s nullglob dotglob
for path in "$dist"/*; do
	f=${path##*/}
	if [ -f "$path" ] && [[ $f == *.tar.gz ]]; then
		archives+=("$f")
	elif [ -f "$path" ] && [[ $f == *.tar.gz.sha256 ]] && [ -f "$dist/${f%.sha256}" ]; then
		: # checked with its archive
	else
		strays+=("$f")
	fi
done
shopt -u nullglob dotglob

if [ ${#strays[@]} -gt 0 ]; then
	list=$(printf '%s, ' "${strays[@]}")
	error "unexpected files in $dist: ${list%, } (it may only hold the $expected archives and a .sha256 for each, because every file is attached to the release)"
	failed=1
fi

if [ ${#archives[@]} -eq 0 ]; then
	error "no archives in $dist: expected at least one $expected"
	exit 1
fi

work=$(mktemp -d "$RUNNER_TEMP/publish-extension/check-dist.XXXXXX")
trap 'rm -rf "$work"' EXIT
lines="$work/targets"
: >"$lines"

# read_binary path binary limit streams the binary out of the archive once,
# stopping one byte past limit, and sets read_size (bytes read, so more than
# limit means too big) and read_sha (SHA-256 of those bytes). Fails if tar
# couldn't read the binary, unless it was stopped early for being too big.
read_binary() {
	local path=$1 binary=$2 limit=$3
	local fifo="$work/size.fifo"
	rm -f "$fifo" "$work/size" "$work/tar.status"
	mkfifo "$fifo"
	wc -c <"$fifo" >"$work/size" &
	local counter=$!
	# tar's status is written to a file because pipefail would otherwise
	# report the SIGPIPE it gets when head stops reading.
	read_sha=$(
		set +o pipefail
		{
			tar -xzOf "$path" "$binary" 2>/dev/null
			echo $? >"$work/tar.status"
		} | head -c "$((limit + 1))" | tee "$fifo" | sha256_hex
	) || read_sha=
	wait "$counter" || true
	read_size=$(tr -d '[:space:]' <"$work/size")
	if [[ $read_size =~ ^[0-9]+$ ]] && [ "$read_size" -gt "$limit" ]; then
		return 0
	fi
	[ "$(cat "$work/tar.status")" = 0 ]
}

# check_archive validates one archive and its sidecar, printing an error for
# each problem and appending a target line when there are none.
check_archive() {
	local archive=$1
	local path="$dist/$archive"

	# The name must be exactly prefix + <os>-<arch> + suffix; because the
	# extension and version are fixed, two archives can't share an os/arch.
	if [[ $archive != "$prefix"*"$suffix" ]]; then
		error "$archive: name must be $expected (this extension, tag $tag)"
		return 1
	fi
	local platform=${archive#"$prefix"}
	platform=${platform%"$suffix"}
	local os=${platform%%-*} arch=${platform#*-}
	case $os in
	darwin | linux | windows) ;;
	*)
		error "$archive: unknown os '$os' (expected darwin, linux or windows)"
		return 1
		;;
	esac
	case $arch in
	amd64 | arm64) ;;
	*)
		error "$archive: unknown arch '$arch' (expected amd64 or arm64)"
		return 1
		;;
	esac

	local binary="locally-extension-$extension"
	[ "$os" = windows ] && binary="$binary.exe"

	local size
	size=$(file_size "$path") || size=
	if ! [[ $size =~ ^[0-9]+$ ]]; then
		error "$archive: couldn't read the size of the archive"
		return 1
	fi
	if [ "$size" -gt "$max_archive_bytes" ]; then
		error "$archive: $size bytes is over the $max_archive_bytes-byte archive limit"
		return 1
	fi

	local listing
	if ! listing=$(tar -tvzf "$path" 2>"$work/tar.err"); then
		local why
		why=$(tr -s '\r\n' '  ' <"$work/tar.err")
		why=${why% }
		error "$archive: isn't a readable gzipped tar archive (${why:-tar failed})"
		return 1
	fi
	local count
	count=$(printf '%s\n' "$listing" | grep -c .) || true
	if [ "$count" -ne 1 ]; then
		error "$archive: must contain exactly one file, $binary, but has $count entries"
		return 1
	fi
	local name
	name=$(tar -tzf "$path")
	name=${name%/}
	if [ "$name" != "$binary" ]; then
		error "$archive: contains '$name', expected $binary at the top level"
		return 1
	fi
	# The first character of a long listing is the entry type in both GNU
	# and BSD tar: '-' for a regular file.
	if [ "${listing:0:1}" != "-" ] || [[ $listing == *" link to "* ]]; then
		error "$archive: $binary must be a regular file, not a directory or link"
		return 1
	fi

	# Stream the binary rather than extract it, and read at most one byte
	# past the limit, so a small archive that expands to gigabytes is neither
	# written to disk nor read to the end.
	local binary_size binary_sha
	if ! read_binary "$path" "$binary" "$max_binary_bytes"; then
		error "$archive: couldn't read $binary"
		return 1
	fi
	binary_size=$read_size binary_sha=$read_sha
	if ! [[ $binary_size =~ ^[0-9]+$ ]]; then
		error "$archive: couldn't read the size of $binary"
		return 1
	fi
	if [ "$binary_size" -gt "$max_binary_bytes" ]; then
		error "$archive: $binary is over the $max_binary_bytes-byte limit"
		return 1
	fi
	if ! [[ $binary_sha =~ ^[0-9a-f]{64}$ ]]; then
		error "$archive: couldn't read the SHA-256 of $binary"
		return 1
	fi

	local sidecar="$archive.sha256"
	if [ ! -f "$dist/$sidecar" ]; then
		error "$archive: missing $sidecar (the SHA-256 of $binary in sha256sum format)"
		return 1
	fi
	local want_sha want_name extra
	read -r want_sha want_name extra <"$dist/$sidecar" || true
	want_name=${want_name%$'\r'}
	want_name=${want_name#\*}
	if ! [[ $want_sha =~ ^[0-9a-fA-F]{64}$ ]] || [ -z "$want_name" ] || [ -n "${extra-}" ] ||
		[ "$(grep -c . "$dist/$sidecar")" -ne 1 ]; then
		error "$sidecar: must be one line, '<sha256 hex>  $binary', as sha256sum writes it"
		return 1
	fi
	if [ "$want_name" != "$binary" ]; then
		error "$sidecar: names '$want_name', expected $binary (the binary inside the archive)"
		return 1
	fi
	want_sha=$(printf '%s' "$want_sha" | tr 'A-F' 'a-f')
	if [ "$want_sha" != "$binary_sha" ]; then
		local archive_sha
		archive_sha=$(sha256_hex <"$path")
		if [ "$want_sha" = "$archive_sha" ]; then
			error "$sidecar: holds the SHA-256 of the archive; it must be the SHA-256 of the binary inside, $binary"
		else
			error "$sidecar: doesn't match the SHA-256 of $binary inside $archive ($binary_sha)"
		fi
		return 1
	fi

	printf '%s %s %s %s %s\n' "$os" "$arch" "$archive" "$sidecar" "$binary_sha" >>"$lines"
}

for archive in "${archives[@]}"; do
	check_archive "$archive" || failed=1
done

if [ "$failed" -ne 0 ]; then
	exit 1
fi

mv "$lines" "$targets"

if [ -n "${GITHUB_STEP_SUMMARY-}" ]; then
	{
		printf '### Extension %s %s\n\n' "$extension" "$tag"
		printf '| OS | Arch | Archive | Binary SHA-256 |\n'
		printf '|---|---|---|---|\n'
		while read -r os arch archive _ sha; do
			# shellcheck disable=SC2016 # the backticks are markdown
			printf '| %s | %s | `%s` | `%s` |\n' "$os" "$arch" "$archive" "$sha"
		done <"$targets"
		printf '\n'
	} >>"$GITHUB_STEP_SUMMARY"
fi

notice "${#archives[@]} archive(s) for $extension $tag are ready to release"
