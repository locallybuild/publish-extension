#!/usr/bin/env bats

load helpers

setup() {
	common_setup
}

@test "a v<semver> tag pushed as that tag passes" {
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -eq 0 ]
	[[ "$output" != *"::error::"* ]]
}

@test "pre-release and build metadata tags pass" {
	export INPUT_TAG=v1.2.3-rc.1+build.5 GITHUB_REF=refs/tags/v1.2.3-rc.1+build.5
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -eq 0 ]
}

@test "tags that aren't v<semver> fail" {
	local tag
	for tag in v1.2 1.2.3 latest v01.2.3 v1.2.3-; do
		export INPUT_TAG=$tag GITHUB_REF=refs/tags/$tag
		run "$SCRIPTS/check-inputs.sh"
		[ "$status" -ne 0 ]
		[[ "$output" == *"::error::tag must look like v1.2.3"* ]]
		[[ "$output" == *"$tag"* ]]
	done
}

@test "a run that isn't from the tag push fails" {
	export GITHUB_REF=refs/heads/main
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::run this from a tag push"* ]]
	[[ "$output" == *"refs/heads/main"* ]]
}

@test "a tag push of a different tag fails" {
	export GITHUB_REF=refs/tags/v1.2.4
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::run this from a tag push"* ]]
}

@test "extension names that aren't bare lower-case names fail" {
	local name
	for name in Grafana foo/bar locallybuild/grafana -grafana grafana- g ""; do
		export INPUT_EXTENSION=$name
		run "$SCRIPTS/check-inputs.sh"
		[ "$status" -ne 0 ]
		[[ "$output" == *"::error::extension must be"* ]]
	done
}

@test "invalid namespaces fail" {
	local ns
	for ns in LocallyBuild -locally "locally build" foo/bar ""; do
		export INPUT_NAMESPACE=$ns
		run "$SCRIPTS/check-inputs.sh"
		[ "$status" -ne 0 ]
		[[ "$output" == *"::error::namespace must be"* ]]
	done
}

@test "a namespace other than locallybuild passes" {
	export INPUT_NAMESPACE=acme-corp
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -eq 0 ]
}

@test "every problem is reported, not just the first" {
	export INPUT_EXTENSION=Grafana INPUT_TAG=latest GITHUB_REF=refs/heads/main
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -ne 0 ]
	[[ "$output" == *"extension must be"* ]]
	[[ "$output" == *"tag must look like v1.2.3"* ]]
	[[ "$output" == *"run this from a tag push"* ]]
}

@test "newlines in an input can't inject workflow commands" {
	export INPUT_TAG=$'v1\n::warning::injected'
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -ne 0 ]
	! grep -q '^::warning::' <<<"$output"
}

@test "PUBLISH_EXTENSION_TEST_REF stands in for GITHUB_REF when submit is false, with a warning" {
	export GITHUB_REF=refs/heads/main PUBLISH_EXTENSION_TEST_REF=refs/tags/v1.2.3 INPUT_SUBMIT=false
	run "$SCRIPTS/check-inputs.sh"
	[ "$status" -eq 0 ]
	[[ "$output" == *"::warning::"*"PUBLISH_EXTENSION_TEST_REF"* ]]
}

@test "PUBLISH_EXTENSION_TEST_REF fails unless submit is false" {
	local submit
	for submit in true ""; do
		export GITHUB_REF=refs/tags/v1.2.3 PUBLISH_EXTENSION_TEST_REF=refs/tags/v1.2.3 INPUT_SUBMIT=$submit
		run "$SCRIPTS/check-inputs.sh"
		[ "$status" -ne 0 ]
		[[ "$output" == *"::error::PUBLISH_EXTENSION_TEST_REF is only for this action's own tests and requires submit: false"* ]]
	done
}

@test "valid api-urls pass" {
	local url
	for url in https://api.locally.build https://api.locally.build/ https://api.example.test:8443/base// \
		http://localhost:8080 http://127.0.0.1/ http://localhost; do
		export INPUT_API_URL=$url
		run "$SCRIPTS/check-inputs.sh"
		[ "$status" -eq 0 ]
	done
}

@test "invalid api-urls fail" {
	local url
	for url in "" http://api.example.test http://localhost.evil.test ftp://api.example.test \
		https:// https://user@api.example.test https://user:pw@api.example.test/ \
		'https://api.example.test?x=1' 'https://api.example.test/#frag' \
		-https://api.example.test --config 'https://api.example.test /x' api.locally.build; do
		export INPUT_API_URL=$url
		run "$SCRIPTS/check-inputs.sh"
		[ "$status" -ne 0 ]
		[[ "$output" == *"::error::api-url must be"* ]]
	done
}
