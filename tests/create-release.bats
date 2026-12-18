#!/usr/bin/env bats

load helpers

setup() {
	common_setup
	fake_tools
	export GH_REPO=locallybuild/locally-extension-grafana GH_TOKEN=fake-github-token
	unset INPUT_RELEASE_NOTES
	make_target linux amd64
	make_target windows arm64
	"$SCRIPTS/check-dist.sh" >/dev/null
}

# dist_files prints the files in dist, one per line, sorted.
dist_files() {
	(cd "$INPUT_DIST" && ls -1) | sort
}

# existing_release [digest|nodigest]: writes a release for the tag whose
# assets are exactly the files in dist, with each asset's bytes in
# $FAKE/assets/<id>. Tests then change it to set up a mismatch.
existing_release() {
	local mode=${1:-digest} id=100 f entries=()
	mkdir -p "$FAKE/assets"
	while read -r f; do
		id=$((id + 1))
		cp "$INPUT_DIST/$f" "$FAKE/assets/$id"
		local digest=null
		[ "$mode" = digest ] && digest="\"sha256:$(sha256_hex <"$INPUT_DIST/$f")\""
		entries+=("{\"id\":$id,\"name\":\"$f\",\"digest\":$digest}")
	done < <(dist_files)
	local IFS=,
	printf '{"html_url":"https://github.com/%s/releases/tag/%s","draft":false,"assets":[%s]}\n' \
		"$GH_REPO" "$INPUT_TAG" "${entries[*]}" >"$FAKE/release.json"
}

# asset_id name prints the fake asset id of a release asset.
asset_id() {
	jq -r --arg n "$1" '.assets[] | select(.name == $n) | .id' "$FAKE/release.json"
}

assert_release_untouched() {
	! grep -Eq '^release (create|upload|delete|edit)' "$FAKE/gh.calls"
}

@test "with no release, creates one from the tag with every archive and sidecar" {
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	grep -q '^release create v1.2.3 ' "$FAKE/gh.calls"
	grep -qxF -- --verify-tag "$FAKE/gh.log"
	grep -qxF -- --generate-notes "$FAKE/gh.log"
	! grep -qxF -- --prerelease "$FAKE/gh.log"
	! grep -qxF -- --draft "$FAKE/gh.log"
	! grep -qxF -- --notes-file "$FAKE/gh.log"
	local f
	while read -r f; do
		grep -qxF "$INPUT_DIST/$f" "$FAKE/gh.log"
	done < <(dist_files)
	[ "$(grep -c "^$INPUT_DIST/" "$FAKE/gh.log")" -eq 4 ]
	[ "$(output_value release-url)" = "https://github.com/locallybuild/locally-extension-grafana/releases/tag/v1.2.3" ]
}

@test "release-url is read back from GitHub, not from gh's output" {
	export FAKE_CREATE_STDOUT=https://example.invalid/not-the-release
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	[ "$(output_value release-url)" = "https://github.com/locallybuild/locally-extension-grafana/releases/tag/v1.2.3" ]
	[ "$(grep -c '^api repos/locallybuild/locally-extension-grafana/releases/tags/v1.2.3' "$FAKE/gh.calls")" -eq 2 ]
}

@test "a release that can't be read back after creating it fails" {
	export FAKE_CREATE_NO_RELEASE=1
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::created release v1.2.3 but couldn't read its URL"* ]]
	[ -z "$(output_value release-url)" ]
}

@test "a pre-release tag creates a pre-release" {
	rm -f "$INPUT_DIST"/*
	export INPUT_TAG=v1.2.3-rc.1 GITHUB_REF=refs/tags/v1.2.3-rc.1
	make_target linux amd64
	"$SCRIPTS/check-dist.sh" >/dev/null
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	grep -q '^release create v1.2.3-rc.1 ' "$FAKE/gh.calls"
	grep -qxF -- --prerelease "$FAKE/gh.log"
}

@test "build metadata alone doesn't make a pre-release" {
	rm -f "$INPUT_DIST"/*
	export INPUT_TAG=v1.2.3+build-7 GITHUB_REF=refs/tags/v1.2.3+build-7
	make_target linux amd64
	"$SCRIPTS/check-dist.sh" >/dev/null
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	! grep -qxF -- --prerelease "$FAKE/gh.log"
}

@test "a release notes file is used instead of generated notes" {
	export INPUT_RELEASE_NOTES="$BATS_TEST_TMPDIR/NOTES.md"
	echo "Fixes things." >"$INPUT_RELEASE_NOTES"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	grep -A1 -xF -- --notes-file "$FAKE/gh.log" | grep -qxF "$INPUT_RELEASE_NOTES"
	! grep -qxF -- --generate-notes "$FAKE/gh.log"
}

@test "a missing release notes file fails before anything is created" {
	export INPUT_RELEASE_NOTES="$BATS_TEST_TMPDIR/missing.md"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::release-notes file '$INPUT_RELEASE_NOTES' doesn't exist"* ]]
	assert_release_untouched
}

@test "without check-dist's targets file it fails" {
	rm -f "$RUNNER_TEMP/publish-extension/targets"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"check-dist"* ]]
	assert_release_untouched
}

@test "a failed gh release create fails the step" {
	export FAKE_CREATE_FAIL="HTTP 422: Validation Failed"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::couldn't create release v1.2.3"* ]]
	[ -z "$(output_value release-url)" ]
}

@test "a release that already has identical assets (by digest) is left alone" {
	existing_release digest
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	assert_release_untouched
	! grep -q 'releases/assets/' "$FAKE/gh.calls"
	[[ "$output" == *"::notice::"*"already has these"* ]]
	[ "$(output_value release-url)" = "https://github.com/locallybuild/locally-extension-grafana/releases/tag/v1.2.3" ]
}

@test "without digests, existing assets are downloaded and compared" {
	existing_release nodigest
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	assert_release_untouched
	[ "$(grep -c 'releases/assets/' "$FAKE/gh.calls")" -eq 4 ]
	grep -qxF 'Accept: application/octet-stream' "$FAKE/gh.log"
}

@test "an existing release missing an asset fails, naming it, and isn't touched" {
	existing_release digest
	local missing=locally-extension-grafana-windows-arm64-v1.2.3.tar.gz.sha256
	jq --arg n "$missing" '.assets |= map(select(.name != $n))' "$FAKE/release.json" >"$FAKE/r" && mv "$FAKE/r" "$FAKE/release.json"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"$missing"*"missing"* ]]
	assert_release_untouched
	[ -z "$(output_value release-url)" ]
}

@test "an existing release with an extra asset fails, naming it, and isn't touched" {
	existing_release digest
	jq '.assets += [{"id":999,"name":"checksums.txt","digest":"sha256:00"}]' "$FAKE/release.json" >"$FAKE/r" && mv "$FAKE/r" "$FAKE/release.json"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"checksums.txt"*"isn't in"* ]]
	assert_release_untouched
}

@test "an existing asset with a different digest fails, naming it, and isn't touched" {
	existing_release digest
	local changed=locally-extension-grafana-linux-amd64-v1.2.3.tar.gz
	jq --arg n "$changed" '(.assets[] | select(.name == $n) | .digest) = "sha256:\("0" * 64)"' "$FAKE/release.json" >"$FAKE/r" && mv "$FAKE/r" "$FAKE/release.json"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"$changed"*"differs"* ]]
	assert_release_untouched
}

@test "an existing asset with different bytes (no digest) fails, naming it, and isn't touched" {
	existing_release nodigest
	local changed=locally-extension-grafana-linux-amd64-v1.2.3.tar.gz.sha256
	echo "something else" >"$FAKE/assets/$(asset_id "$changed")"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"$changed"*"differs"* ]]
	assert_release_untouched
}

@test "every difference in an existing release is reported" {
	existing_release digest
	jq '.assets |= (map(select(.name | endswith("windows-arm64-v1.2.3.tar.gz") | not)) + [{"id":999,"name":"extra.txt","digest":null}])' \
		"$FAKE/release.json" >"$FAKE/r" && mv "$FAKE/r" "$FAKE/release.json"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"locally-extension-grafana-windows-arm64-v1.2.3.tar.gz"*"missing"* ]]
	[[ "$output" == *"extra.txt"* ]]
	assert_release_untouched
}

@test "a GitHub error looking up the release fails without creating one" {
	export FAKE_API_FAIL="gh: Server Error (HTTP 500)"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::couldn't look up release v1.2.3"*"HTTP 500"* ]]
	assert_release_untouched
}

@test "attaches the metadata.json metadata.sh wrote" {
	printf '{"name":"grafana"}\n' >"$INPUT_DIST/metadata.json"
	run "$SCRIPTS/create-release.sh"
	[ "$status" -eq 0 ]
	grep -qx "$INPUT_DIST/metadata.json" "$FAKE/gh.log"
}
