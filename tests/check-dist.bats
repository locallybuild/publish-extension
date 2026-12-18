#!/usr/bin/env bats

load helpers

setup() {
	common_setup
	TARGETS="$RUNNER_TEMP/publish-extension/targets"
}

@test "six valid archives pass and each becomes a target line" {
	make_all_targets
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$TARGETS" | tr -d ' ')" -eq 6 ]

	local archive=locally-extension-grafana-windows-arm64-v1.2.3.tar.gz
	local bin_sha
	bin_sha=$(cut -d' ' -f1 <"$INPUT_DIST/$archive.sha256")
	grep -qxF "windows arm64 $archive $archive.sha256 $bin_sha" "$TARGETS"
	grep -q '^linux amd64 locally-extension-grafana-linux-amd64-v1.2.3.tar.gz ' "$TARGETS"
}

@test "the job summary gets a table of targets" {
	make_all_targets
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
	grep -q '^| OS | Arch | Archive | Binary SHA-256 |$' "$GITHUB_STEP_SUMMARY"
	[ "$(grep -c '^| darwin\|^| linux\|^| windows' "$GITHUB_STEP_SUMMARY")" -eq 6 ]
}

@test "a single target is enough" {
	make_target linux amd64
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
	[ "$(wc -l <"$TARGETS" | tr -d ' ')" -eq 1 ]
}

@test "a sidecar with a binary-mode '*' before the file name passes" {
	make_target linux amd64
	local sidecar="$INPUT_DIST/$(archive_name linux amd64).sha256"
	printf '%s *%s\n' "$(cut -d' ' -f1 <"$sidecar")" locally-extension-grafana >"$sidecar"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
}

@test "a pre-release version in the tag matches the archive names" {
	export INPUT_TAG=v1.2.3-rc.1 GITHUB_REF=refs/tags/v1.2.3-rc.1
	make_target linux amd64
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
	grep -q 'locally-extension-grafana-linux-amd64-v1.2.3-rc.1.tar.gz' "$TARGETS"
}

@test "an empty dist fails" {
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::no archives"* ]]
}

@test "a missing dist directory fails" {
	export INPUT_DIST="$BATS_TEST_TMPDIR/nope"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"nope"* ]]
}

@test "an archive for another version fails, naming the file" {
	make_target linux amd64
	make_target linux arm64 "$(archive_name linux arm64 1.2.2)"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-arm64-v1.2.2.tar.gz"* ]]
	[[ "$output" == *"v1.2.3"* ]]
}

@test "an archive for another extension fails, naming the file" {
	make_target linux amd64 locally-extension-grafana-labs-linux-amd64-v1.2.3.tar.gz
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-labs-linux-amd64-v1.2.3.tar.gz"* ]]
}

@test "an unknown arch fails, naming the file" {
	make_target linux amd64
	make_target linux 386 "$(archive_name linux 386)"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-386-v1.2.3.tar.gz"* ]]
	[[ "$output" == *"arch"* ]]
}

@test "an unknown os fails, naming the file" {
	make_target freebsd amd64 "$(archive_name freebsd amd64)"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-freebsd-amd64-v1.2.3.tar.gz"* ]]
	[[ "$output" == *"os"* ]]
}

@test "an archive with two files fails, naming the file" {
	make_target linux amd64
	local work="$BATS_TEST_TMPDIR/two"
	mkdir -p "$work"
	echo bin >"$work/locally-extension-grafana"
	echo readme >"$work/README.md"
	make_archive_from "$(archive_name linux amd64)" "$work" locally-extension-grafana README.md
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"exactly one"* ]]
}

@test "an archive whose only entry is a directory fails, naming the file" {
	make_target linux amd64
	local work="$BATS_TEST_TMPDIR/dir"
	mkdir -p "$work/locally-extension-grafana"
	make_archive_from "$(archive_name linux amd64)" "$work" locally-extension-grafana
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"regular file"* ]]
}

@test "an archive holding a directory beside the binary fails, naming the file" {
	make_target linux amd64
	local work="$BATS_TEST_TMPDIR/dir"
	mkdir -p "$work/docs"
	echo bin >"$work/locally-extension-grafana"
	make_archive_from "$(archive_name linux amd64)" "$work" docs locally-extension-grafana
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"exactly one"* ]]
}

@test "an archive whose only entry is a symlink fails, naming the file" {
	make_target linux amd64
	local work="$BATS_TEST_TMPDIR/link"
	mkdir -p "$work"
	ln -s /bin/sh "$work/locally-extension-grafana"
	make_archive_from "$(archive_name linux amd64)" "$work" locally-extension-grafana
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"regular file"* ]]
}

@test "a wrongly named binary fails, naming the file" {
	make_target linux amd64 "" locally-extension-other
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"locally-extension-other"* ]]
}

@test "a windows binary without .exe fails" {
	make_target windows amd64 "" locally-extension-grafana
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-windows-amd64-v1.2.3.tar.gz"*"locally-extension-grafana.exe"* ]]
}

@test "a binary under a directory in the archive fails" {
	make_target linux amd64
	local work="$BATS_TEST_TMPDIR/nested"
	mkdir -p "$work/bin"
	echo bin >"$work/bin/locally-extension-grafana"
	make_archive_from "$(archive_name linux amd64)" "$work" bin/locally-extension-grafana
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"* ]]
}

@test "a file that isn't a gzipped tar fails, naming the file" {
	echo "not an archive" >"$INPUT_DIST/$(archive_name linux amd64)"
	printf '%s  locally-extension-grafana\n' "$(printf x | sha256_hex)" >"$INPUT_DIST/$(archive_name linux amd64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"* ]]
}

@test "a missing sidecar fails, naming the file" {
	make_all_targets
	rm "$INPUT_DIST/$(archive_name darwin arm64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-darwin-arm64-v1.2.3.tar.gz"*".sha256"* ]]
}

@test "a sidecar over the archive instead of the binary fails, naming the file" {
	make_target linux amd64
	local archive
	archive=$(archive_name linux amd64)
	printf '%s  locally-extension-grafana\n' "$(sha256_hex <"$INPUT_DIST/$archive")" >"$INPUT_DIST/$archive.sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::$archive.sha256"* ]]
	[[ "$output" == *"binary"* ]]
}

@test "a sidecar naming another file fails, naming the file" {
	make_target linux amd64
	local sidecar="$INPUT_DIST/$(archive_name linux amd64).sha256"
	printf '%s  %s\n' "$(cut -d' ' -f1 <"$sidecar")" "$(archive_name linux amd64)" >"$sidecar"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::$(archive_name linux amd64).sha256"*"locally-extension-grafana"* ]]
}

@test "a sidecar that isn't in sha256sum format fails, naming the file" {
	make_target linux amd64
	echo "sha256:abc" >"$INPUT_DIST/$(archive_name linux amd64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::$(archive_name linux amd64).sha256"* ]]
}

@test "stray files fail and are all listed" {
	make_all_targets
	echo x >"$INPUT_DIST/checksums.txt"
	echo x >"$INPUT_DIST/.DS_Store"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"checksums.txt"* ]]
	[[ "$output" == *".DS_Store"* ]]
}

@test "a subdirectory in dist fails" {
	make_all_targets
	mkdir "$INPUT_DIST/extra"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"extra"* ]]
}

@test "a sidecar with no archive fails" {
	make_target linux amd64
	cp "$INPUT_DIST/$(archive_name linux amd64).sha256" "$INPUT_DIST/$(archive_name linux arm64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"$(archive_name linux arm64).sha256"* ]]
}

@test "every bad archive is reported, not just the first" {
	make_target linux amd64
	make_target linux arm64
	rm "$INPUT_DIST/$(archive_name linux amd64).sha256" "$INPUT_DIST/$(archive_name linux arm64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"$(archive_name linux amd64)"* ]]
	[[ "$output" == *"$(archive_name linux arm64)"* ]]
}

@test "no targets file is left behind when the check fails" {
	make_target linux amd64
	rm "$INPUT_DIST/$(archive_name linux amd64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[ ! -e "$TARGETS" ]
}

@test "an archive over the size limit fails, naming the file" {
	make_target linux amd64
	export PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES=10
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"limit"* ]]
}

@test "a binary over the size limit fails, naming the file" {
	make_target linux amd64
	export PUBLISH_EXTENSION_MAX_BINARY_BYTES=10
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"limit"* ]]
}

@test "sizes at the limits pass" {
	make_target linux amd64
	local archive bin_size
	archive="$INPUT_DIST/$(archive_name linux amd64)"
	bin_size=$(printf 'binary for %s/%s\n' linux amd64 | wc -c | tr -d ' ')
	export PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES
	PUBLISH_EXTENSION_MAX_ARCHIVE_BYTES=$(wc -c <"$archive" | tr -d ' ')
	export PUBLISH_EXTENSION_MAX_BINARY_BYTES=$bin_size
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
}

@test "a sidecar with Windows line endings passes" {
	make_target windows amd64
	local sidecar="$INPUT_DIST/$(archive_name windows amd64).sha256"
	printf '%s  %s\r\n' "$(cut -d' ' -f1 <"$sidecar")" locally-extension-grafana.exe >"$sidecar"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -eq 0 ]
}

@test "an archive whose only entry is a hard link fails, naming the file" {
	make_target linux amd64
	# Neither tar can write a lone hard link entry from the file system, so
	# build the archive with Python's tarfile.
	python3 -I - "$INPUT_DIST/$(archive_name linux amd64)" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as t:
    info = tarfile.TarInfo("locally-extension-grafana")
    info.type = tarfile.LNKTYPE
    info.linkname = "elsewhere"
    t.addfile(info)
PY
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz"*"regular file"* ]]
}

@test "a binary stored as ./locally-extension-<name> fails, naming the file" {
	make_target linux amd64
	local work="$BATS_TEST_TMPDIR/dot"
	mkdir -p "$work"
	echo bin >"$work/locally-extension-grafana"
	make_archive_from "$(archive_name linux amd64)" "$work" ./locally-extension-grafana
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz: contains './locally-extension-grafana'"* ]]
}

@test "an unreadable archive's error includes what tar said" {
	echo "not an archive" >"$INPUT_DIST/$(archive_name linux amd64)"
	printf '%s  locally-extension-grafana\n' "$(printf x | sha256_hex)" >"$INPUT_DIST/$(archive_name linux amd64).sha256"
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"isn't a readable gzipped tar archive ("*"tar"*")"* ]]
}

@test "a binary far over the size limit fails without reading all of it" {
	local work="$BATS_TEST_TMPDIR/big" archive
	archive=$(archive_name linux amd64)
	mkdir -p "$work"
	# 64 MiB of zeros compresses to a few tens of KB.
	dd if=/dev/zero of="$work/locally-extension-grafana" bs=1048576 count=64 2>/dev/null
	make_archive_from "$archive" "$work" locally-extension-grafana
	printf '%s  locally-extension-grafana\n' "$(sha256_hex <"$work/locally-extension-grafana")" >"$INPUT_DIST/$archive.sha256"
	export PUBLISH_EXTENSION_MAX_BINARY_BYTES=1024
	run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::$archive: locally-extension-grafana is over the 1024-byte limit"* ]]
}

@test "a size that can't be read fails the archive rather than skipping the check" {
	make_target linux amd64
	# A wc that prints nothing, as a broken pipe or missing tool might.
	mkdir -p "$BATS_TEST_TMPDIR/bin"
	printf '#!/bin/sh\ncat >/dev/null\n' >"$BATS_TEST_TMPDIR/bin/wc"
	chmod +x "$BATS_TEST_TMPDIR/bin/wc"
	PATH="$BATS_TEST_TMPDIR/bin:$PATH" run "$SCRIPTS/check-dist.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::locally-extension-grafana-linux-amd64-v1.2.3.tar.gz: couldn't read the size of"* ]]
	[ ! -e "$RUNNER_TEMP/publish-extension/targets" ]
}
