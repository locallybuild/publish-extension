#!/usr/bin/env bats

load helpers

setup() {
	common_setup
	fake_tools
	export INPUT_SUBMIT=true
	export INPUT_API_URL=https://api.locally.build
	export GITHUB_REPOSITORY=locallybuild/locally-extension-grafana
	export GH_REPO=$GITHUB_REPOSITORY GH_TOKEN=fake-github-token
	export ACTIONS_ID_TOKEN_REQUEST_URL='https://token.actions.example/abc?api-version=2.0'
	export ACTIONS_ID_TOKEN_REQUEST_TOKEN=fake-request-token
	export FAKE_ID_TOKEN=eyJhbGciOiJSUzI1NiJ9.fake-oidc-claims.fake-signature
	unset FAKE_PUBLISH_RESPONSE FAKE_PUBLISH_STATUS FAKE_CURL_EXIT FAKE_TOKEN_FAIL
}

# token_only_in_mask checks the OIDC token is printed only in the
# ::add-mask:: command that hides it.
token_only_in_mask() {
	local lines
	lines=$(printf '%s\n' "$output" | grep -F "$FAKE_ID_TOKEN" || true)
	[ "$lines" = "::add-mask::$FAKE_ID_TOKEN" ]
}

# --- check: whether to submit, and whether the run can ---

@test "check: true submits" {
	run "$SCRIPTS/submit.sh" check
	[ "$status" -eq 0 ]
	[ "$(output_value enabled)" = true ]
}

@test "check: an empty submit defaults to true" {
	export INPUT_SUBMIT=
	run "$SCRIPTS/submit.sh" check
	[ "$status" -eq 0 ]
	[ "$(output_value enabled)" = true ]
}

@test "check: false never submits" {
	export INPUT_SUBMIT=false
	unset ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN
	run "$SCRIPTS/submit.sh" check
	[ "$status" -eq 0 ]
	[ "$(output_value enabled)" = false ]
}

@test "check: true without id-token permission fails, saying what to add" {
	unset ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN
	run "$SCRIPTS/submit.sh" check
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*'add `id-token: write` to the workflow'"'"'s permissions'* ]]
	[ -z "$(output_value enabled)" ]
}

@test "check: an unknown submit value fails" {
	export INPUT_SUBMIT=yes
	run "$SCRIPTS/submit.sh" check
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::submit must be true or false (got 'yes')"* ]]
}

# --- send: the submission ---

# call_args n prints the arguments of the nth curl call, one per line.
call_args() {
	awk -v n="$1" 'BEGIN { c = 1 } /^$/ { c++; next } c == n' "$FAKE/curl.log"
}

# assert_https_only n url: the nth curl call allows only https, and ends
# its options with -- before the URL.
assert_https_only() {
	local args
	args=$(call_args "$1")
	grep -A1 -xF -- --proto <<<"$args" | grep -qxF '=https'
	grep -A1 -xF -- --proto-redir <<<"$args" | grep -qxF '=https'
	[ "$(tail -n2 <<<"$args" | head -n1)" = -- ]
	[ "$(tail -n1 <<<"$args")" = "$2" ]
}

@test "send: both requests are https only, with -- before the URL" {
	export FAKE_PUBLISH_RESPONSE='{"submissionUUID":"0b6c5a8e-1111-4222-8333-444455556666"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -eq 0 ]
	assert_https_only 1 "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=https%3A%2F%2Fapi.locally.build%2Fextensions%2Fpublish"
	assert_https_only 2 https://api.locally.build/v1/extensions/publish
}

@test "send: a localhost api-url may use http" {
	export INPUT_API_URL=http://localhost:8080 FAKE_PUBLISH_RESPONSE='{"submissionUUID":"0b6c5a8e-1111-4222-8333-444455556666"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -eq 0 ]
	local args
	args=$(call_args 2)
	grep -A1 -xF -- --proto <<<"$args" | grep -qxF '=http,https'
	[ "$(tail -n1 <<<"$args")" = http://localhost:8080/v1/extensions/publish ]
}

@test "send: an invalid api-url fails before asking for a token" {
	export INPUT_API_URL=https://user@api.example.test
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::api-url must be"* ]]
	[ ! -s "$FAKE/curl.log" ]
}

@test "send: its work directory is under RUNNER_TEMP and is removed" {
	export FAKE_PUBLISH_RESPONSE='{"submissionUUID":"0b6c5a8e-1111-4222-8333-444455556666"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -eq 0 ]
	grep -q "^$RUNNER_TEMP/publish-extension/submit\\." "$FAKE/curl.log"
	[ -z "$(find "$RUNNER_TEMP/publish-extension" -name 'submit.*')" ]
}

@test "send: a 202 sets submission-uuid and the token is only ever masked" {
	export FAKE_PUBLISH_RESPONSE='{"submissionUUID":"0b6c5a8e-1111-4222-8333-444455556666","status":"awaiting_review"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -eq 0 ]
	[ "$(output_value submission-uuid)" = 0b6c5a8e-1111-4222-8333-444455556666 ]
	[[ "$output" == *"::notice::"*"0b6c5a8e-1111-4222-8333-444455556666"* ]]

	# The mask comes before anything else is printed.
	[ "$(printf '%s\n' "$output" | head -n1)" = "::add-mask::$FAKE_ID_TOKEN" ]
	token_only_in_mask

	# The token was requested for the publish audience, with the request
	# token in curl's config on stdin rather than its arguments.
	grep -qxF "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=https%3A%2F%2Fapi.locally.build%2Fextensions%2Fpublish" "$FAKE/curl.log"
	grep -qF "Authorization: bearer $ACTIONS_ID_TOKEN_REQUEST_TOKEN" "$FAKE/token-request.config"
	! grep -qF "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" "$FAKE/curl.log"

	# The OIDC token went in the body, never on a command line.
	grep -qxF https://api.locally.build/v1/extensions/publish "$FAKE/curl.log"
	! grep -qF "$FAKE_ID_TOKEN" "$FAKE/curl.log"
	[ "$(jq -r .token "$FAKE/publish-body.json")" = "$FAKE_ID_TOKEN" ]
	[ "$(jq -r .extension "$FAKE/publish-body.json")" = locallybuild/grafana ]
	[ "$(jq -r .tag "$FAKE/publish-body.json")" = v1.2.3 ]
	[ "$(jq -r 'keys | join(",")' "$FAKE/publish-body.json")" = extension,tag,token ]
}

@test "send: the namespace and a trailing slash on api-url are handled" {
	export INPUT_NAMESPACE=acme INPUT_API_URL=https://api.example.test/
	export FAKE_PUBLISH_RESPONSE='{"submissionUUID":"0b6c5a8e-1111-4222-8333-444455556666","status":"awaiting_review"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -eq 0 ]
	grep -qF "&audience=https%3A%2F%2Fapi.example.test%2Fextensions%2Fpublish" "$FAKE/curl.log"
	grep -qxF https://api.example.test/v1/extensions/publish "$FAKE/curl.log"
	[ "$(jq -r .extension "$FAKE/publish-body.json")" = acme/grafana ]
}

@test "send: every API error code fails with its explanation" {
	# shellcheck source=../scripts/errors.sh
	source "$SCRIPTS/errors.sh"
	local code status explanation
	while read -r status code; do
		export FAKE_PUBLISH_STATUS=$status
		export FAKE_PUBLISH_RESPONSE="{\"error\":\"$code\",\"message\":\"server says $code\"}"
		: >"$GITHUB_OUTPUT"
		run "$SCRIPTS/submit.sh" send
		[ "$status" -ne 0 ]
		explanation=$(explain_error "$code")
		[ -n "$explanation" ]
		[ "$explanation" != "$(explain_error not_a_real_code)" ]
		[[ "$output" == *"::error::Locally refused the submission: $code (HTTP $FAKE_PUBLISH_STATUS): server says $code. $explanation"* ]]
		[ -z "$(output_value submission-uuid)" ]
		token_only_in_mask
	done <<'CODES'
400 invalid_request_body
400 missing_required_fields
400 invalid_extension
400 invalid_tag
400 invalid_token
401 invalid_token_signature
401 token_expired
401 invalid_audience
403 no_publisher_trust
403 workflow_not_allowed
403 extension_not_allowed
403 tag_mismatch
409 version_exists
409 submission_in_progress
422 release_not_found
422 release_is_draft
422 no_assets
422 duplicate_target
422 bad_asset_url
500 internal_error
502 upstream_error
503 publishing_unavailable
CODES
}

@test "send: an error with no message still explains the code" {
	export FAKE_PUBLISH_STATUS=401 FAKE_PUBLISH_RESPONSE='{"error":"token_expired"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::Locally refused the submission: token_expired (HTTP 401). "* ]]
}

@test "send: an unknown error code is reported with the server's message" {
	export FAKE_PUBLISH_STATUS=418 FAKE_PUBLISH_RESPONSE='{"error":"teapot","message":"short and stout"}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::Locally refused the submission: teapot (HTTP 418): short and stout."* ]]
}

@test "send: rate limiting says to wait" {
	export FAKE_PUBLISH_STATUS=429 FAKE_PUBLISH_RESPONSE=''
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"HTTP 429"*"minute"* ]]
}

@test "send: a response that isn't JSON fails with the status" {
	export FAKE_PUBLISH_STATUS=502 FAKE_PUBLISH_RESPONSE='<html>Bad Gateway</html>'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::Locally returned HTTP 502"* ]]
}

@test "send: a 202 whose submission UUID isn't a UUID fails without writing it" {
	local uuid
	for uuid in 'not-a-uuid' '0b6c5a8e-1111-4222-8333-444455556666\nenabled=false' '`0b6c5a8e-1111-4222-8333-444455556666`'; do
		export FAKE_PUBLISH_RESPONSE="{\"submissionUUID\":\"$uuid\"}"
		: >"$GITHUB_OUTPUT"
		: >"$GITHUB_STEP_SUMMARY"
		run "$SCRIPTS/submit.sh" send
		[ "$status" -ne 0 ]
		[[ "$output" == *"::error::"*"isn't a UUID"* ]]
		[ ! -s "$GITHUB_OUTPUT" ]
		[ ! -s "$GITHUB_STEP_SUMMARY" ]
	done
}

@test "send: a 202 without a submission UUID fails" {
	export FAKE_PUBLISH_RESPONSE='{}'
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::"*"submission UUID"* ]]
}

@test "send: an unreachable API fails" {
	export FAKE_CURL_EXIT=7
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::couldn't reach https://api.locally.build"* ]]
	token_only_in_mask
}

@test "send: a failed token request fails before anything is sent" {
	export FAKE_TOKEN_FAIL=1
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *"::error::couldn't get an OIDC token from GitHub"* ]]
	[ ! -e "$FAKE/publish-body.json" ]
}

@test "send: without id-token permission fails before asking for a token" {
	unset ACTIONS_ID_TOKEN_REQUEST_URL
	run "$SCRIPTS/submit.sh" send
	[ "$status" -ne 0 ]
	[[ "$output" == *'add `id-token: write`'* ]]
	[ ! -s "$FAKE/curl.log" ]
}

@test "an unknown subcommand fails" {
	run "$SCRIPTS/submit.sh" frobnicate
	[ "$status" -ne 0 ]
}
