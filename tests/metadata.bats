#!/usr/bin/env bats

load helpers

setup() {
	common_setup
	export PUBLISH_EXTENSION_PLATFORM=linux/amd64
}

good='{"version":"1.2.3","name":"grafana","requires":[{"extension":"locallybuild/jaeger"}],"licenceAgreements":[{"id":"agpl","name":"Grafana: AGPL 3.0","url":"https://grafana.com/licensing/"}]}'

prepare() { # json
	make_runnable_target linux amd64 "$(metadata_answering "$1")"
	make_target darwin arm64
	"$SCRIPTS/check-dist.sh" >/dev/null
}

@test "writes the metadata, sorted and compact, and summarises it" {
	prepare "$good"
	run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 0 ]
	[[ $output == *"read the metadata of grafana 1.2.3 from its linux-amd64 binary"* ]]
	[ "$(cat "$INPUT_DIST/metadata.json")" = "$(printf '%s' "$good" | jq -cS .)" ]
	grep -q 'Requires: locallybuild/jaeger' "$GITHUB_STEP_SUMMARY"
	grep -q 'Licence agreements: Grafana: AGPL 3.0' "$GITHUB_STEP_SUMMARY"
}

@test "refuses metadata for another extension or version" {
	prepare '{"name":"loki","version":"1.2.4"}'
	run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 1 ]
	[[ $output == *"names extension 'loki', not grafana"* ]]
	[[ $output == *"version is '1.2.4', not 1.2.3"* ]]
	[ ! -e "$INPUT_DIST/metadata.json" ]
}

@test "refuses output that isn't a JSON object" {
	prepare 'not json'
	run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 1 ]
	[[ $output == *"didn't print a JSON object"* ]]
}

@test "reports a binary that fails" {
	make_runnable_target linux amd64 'echo "no such command" >&2; exit 3'
	"$SCRIPTS/check-dist.sh" >/dev/null
	run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 1 ]
	[[ $output == *'`locally-extension-grafana metadata` failed: no such command'* ]]
}

@test "needs an archive for the runner's platform" {
	make_target darwin arm64
	"$SCRIPTS/check-dist.sh" >/dev/null
	run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 1 ]
	[[ $output == *"there's no linux-amd64 archive"* ]]
}

@test "reads the runner's platform" {
	prepare "$good"
	unset PUBLISH_EXTENSION_PLATFORM
	RUNNER_OS=Windows RUNNER_ARCH=X64 run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 1 ]
	[[ $output == *"Linux and macOS runners"* ]]
	RUNNER_OS=Linux RUNNER_ARCH=X64 run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 0 ]
}

@test "runs the binary without the job's environment, from an empty directory" {
	make_runnable_target linux amd64 '[ "$1" = metadata ] || exit 2
[ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN-}${ACTIONS_ID_TOKEN_REQUEST_URL-}${ACTIONS_RUNTIME_TOKEN-}${GH_TOKEN-}" ] || { echo "leaked: $(env)" >&2; exit 3; }
[ -n "$PATH" ] && [ -d "$HOME" ] && [ -d "$TMPDIR" ] || { echo "no PATH, HOME or TMPDIR" >&2; exit 4; }
[ -z "$(ls -A)" ] || { echo "cwd not empty: $PWD" >&2; exit 5; }
echo '"'"'{"name":"grafana","version":"1.2.3"}'"'"
	"$SCRIPTS/check-dist.sh" >/dev/null
	ACTIONS_ID_TOKEN_REQUEST_URL=https://token.example ACTIONS_ID_TOKEN_REQUEST_TOKEN=secret \
		ACTIONS_RUNTIME_TOKEN=secret GH_TOKEN=secret run "$SCRIPTS/metadata.sh"
	[ "$status" -eq 0 ]
}
