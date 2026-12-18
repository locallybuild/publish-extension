# Shared bats helpers: a fresh dist directory per test and fixture archives
# built the way extension repos build them (see locally-extension-resend's
# Dockerfile): a single binary per archive, and a .sha256 beside the archive
# over that binary in sha256sum format.

SCRIPTS="$BATS_TEST_DIRNAME/../scripts"

# Stop macOS tar adding AppleDouble (._*) entries to fixture archives.
export COPYFILE_DISABLE=1

common_setup() {
	export INPUT_EXTENSION=grafana
	export INPUT_NAMESPACE=locallybuild
	export INPUT_TAG=v1.2.3
	export INPUT_API_URL=https://api.locally.build INPUT_SUBMIT=true
	export GITHUB_REF=refs/tags/v1.2.3
	export INPUT_DIST="$BATS_TEST_TMPDIR/dist"
	export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
	export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md"
	mkdir -p "$INPUT_DIST" "$RUNNER_TEMP"
	: >"$GITHUB_STEP_SUMMARY"
	export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
	: >"$GITHUB_OUTPUT"
	unset PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES PUBLISH_EXTENSION_MAX_BINARY_BYTES PUBLISH_EXTENSION_TEST_REF
}

# fake_tools puts stand-ins for gh and curl first on PATH. Each records its
# arguments (one per line, a blank line between calls) in $FAKE/<tool>.log
# and behaves as the FAKE_* variables say; see tests/fakes/.
fake_tools() {
	export FAKE="$BATS_TEST_TMPDIR/fake"
	mkdir -p "$FAKE/bin"
	cp "$BATS_TEST_DIRNAME"/fakes/* "$FAKE/bin/"
	chmod +x "$FAKE/bin"/*
	export PATH="$FAKE/bin:$PATH"
	: >"$FAKE/gh.log"
	: >"$FAKE/curl.log"
}

# output_value name prints a step output written to $GITHUB_OUTPUT.
output_value() {
	sed -n "s/^$1=//p" "$GITHUB_OUTPUT"
}

sha256_hex() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum | cut -d' ' -f1
	else
		shasum -a 256 | cut -d' ' -f1
	fi
}

binary_name() { # os
	if [ "$1" = windows ]; then
		echo "locally-extension-$INPUT_EXTENSION.exe"
	else
		echo "locally-extension-$INPUT_EXTENSION"
	fi
}

archive_name() { # os arch [version]
	echo "locally-extension-$INPUT_EXTENSION-$1-$2-v${3:-${INPUT_TAG#v}}.tar.gz"
}

# make_target os arch [archive name] [binary name]: builds one archive holding
# a single binary, plus a correct sidecar.
make_target() {
	local os=$1 arch=$2
	local archive=${3:-$(archive_name "$os" "$arch")}
	local bin=${4:-$(binary_name "$os")}
	local work
	work=$(mktemp -d "$BATS_TEST_TMPDIR/work.XXXXXX")
	printf 'binary for %s/%s\n' "$os" "$arch" >"$work/$bin"
	chmod +x "$work/$bin"
	tar -czf "$INPUT_DIST/$archive" -C "$work" "$bin"
	printf '%s  %s\n' "$(sha256_hex <"$work/$bin")" "$bin" >"$INPUT_DIST/$archive.sha256"
	rm -rf "$work"
}

make_all_targets() {
	local os arch
	for os in darwin linux windows; do
		for arch in amd64 arm64; do
			make_target "$os" "$arch"
		done
	done
}

# make_archive_from archive dir entry...: replaces an archive with one built
# from the given entries of dir (used for the malformed-archive cases).
make_archive_from() {
	local archive=$1 dir=$2
	shift 2
	tar -czf "$INPUT_DIST/$archive" -C "$dir" "$@"
}

# make_runnable_target os arch script: builds an archive whose binary is a
# shell script with the given body, standing in for an extension that
# answers `metadata`.
make_runnable_target() {
	local os=$1 arch=$2 body=$3
	local bin work
	bin=$(binary_name "$os")
	work=$(mktemp -d "$BATS_TEST_TMPDIR/work.XXXXXX")
	printf '#!/usr/bin/env bash\n%s\n' "$body" >"$work/$bin"
	chmod +x "$work/$bin"
	tar -czf "$INPUT_DIST/$(archive_name "$os" "$arch")" -C "$work" "$bin"
	printf '%s  %s\n' "$(sha256_hex <"$work/$bin")" "$bin" >"$INPUT_DIST/$(archive_name "$os" "$arch").sha256"
	rm -rf "$work"
}

# metadata_answering json: the body of a fixture binary that prints json for
# `metadata`.
metadata_answering() {
	printf '[ "$1" = metadata ] || exit 2\ncat <<'"'"'JSON'"'"'\n%s\nJSON' "$1"
}
