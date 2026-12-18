#!/usr/bin/env bash
# Submits the release to Locally for review.
#
#   submit.sh check   decides whether to submit, and fails if the run can't
#                     (no id-token permission). Runs before the release is
#                     created, so a run that can't submit fails before it
#                     changes anything. Writes the enabled output.
#   submit.sh send    gets the run's OIDC token for <api-url>/extensions/publish,
#                     masks it and posts {token, extension, tag} to
#                     <api-url>/v1/extensions/publish. Writes submission-uuid.
#
# Reads INPUT_SUBMIT (true or false), INPUT_EXTENSION, INPUT_NAMESPACE,
# INPUT_TAG, INPUT_API_URL, GITHUB_OUTPUT and
# ACTIONS_ID_TOKEN_REQUEST_URL / ACTIONS_ID_TOKEN_REQUEST_TOKEN (set by GitHub
# only when the job has id-token: write).
#
# The OIDC token is never written to the log (other than to ::add-mask::) or
# put on a command line: it reaches curl in the request body on stdin.
set -euo pipefail

here=$(dirname "$0")
# shellcheck source=scripts/lib.sh
source "$here/lib.sh"
# shellcheck source=scripts/errors.sh
source "$here/errors.sh"

: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

require_id_token() {
	if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL-}" ] || [ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN-}" ]; then
		fail "submitting to Locally needs GitHub's OIDC token: add \`id-token: write\` to the workflow's permissions (or set submit: false)"
	fi
}

check() {
	local submit=${INPUT_SUBMIT:-true}
	case $submit in
	true) ;;
	false)
		echo "submit is false, so the release won't be submitted to Locally"
		printf 'enabled=false\n' >>"$GITHUB_OUTPUT"
		return
		;;
	*)
		fail "submit must be true or false (got '$submit')"
		;;
	esac
	require_id_token
	printf 'enabled=true\n' >>"$GITHUB_OUTPUT"
}

send() {
	local extension=${INPUT_EXTENSION:?INPUT_EXTENSION is required}
	local namespace=${INPUT_NAMESPACE:?INPUT_NAMESPACE is required}
	local tag=${INPUT_TAG:?INPUT_TAG is required}
	local api
	api=$(normalise_api_url "${INPUT_API_URL-}") || fail "$(api_url_rule "${INPUT_API_URL-}")"
	# Only https, also after a redirect, except for a local API.
	local proto='=https'
	[[ $api == http://* ]] && proto='=http,https'
	require_id_token

	local work
	if [ -n "${RUNNER_TEMP-}" ]; then
		mkdir -p "$RUNNER_TEMP/publish-extension"
		work=$(mktemp -d "$RUNNER_TEMP/publish-extension/submit.XXXXXX")
	else
		work=$(mktemp -d)
	fi
	# shellcheck disable=SC2064 # expand now: work is local
	trap "rm -rf '$work'" EXIT

	# The request token goes in a curl config on stdin, keeping it off the
	# command line.
	local audience token
	audience=$(jq -rn --arg a "$api/extensions/publish" '$a | @uri')
	if ! printf 'header = "Authorization: bearer %s"\n' "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" |
		curl -sS --fail --max-time 30 --retry 3 --proto '=https' --proto-redir '=https' -K - \
			-- "$ACTIONS_ID_TOKEN_REQUEST_URL&audience=$audience" >"$work/token.json"; then
		fail "couldn't get an OIDC token from GitHub for $api/extensions/publish"
	fi
	token=$(jq -r '.value // empty' <"$work/token.json" 2>/dev/null) || token=''
	rm -f "$work/token.json"
	[ -n "$token" ] || fail "couldn't get an OIDC token from GitHub: the response had no token"
	printf '::add-mask::%s\n' "$token"

	echo "Submitting $namespace/$extension $tag to $api"
	local status
	if ! status=$(
		PUBLISH_TOKEN=$token PUBLISH_EXTENSION="$namespace/$extension" PUBLISH_TAG=$tag \
			jq -n '{token: $ENV.PUBLISH_TOKEN, extension: $ENV.PUBLISH_EXTENSION, tag: $ENV.PUBLISH_TAG}' |
			curl -sS --max-time 60 -A locallybuild-publish-extension/1 \
				-H 'Content-Type: application/json' -H 'Accept: application/json' \
				-o "$work/response.json" -w '%{http_code}' \
				--proto "$proto" --proto-redir "$proto" \
				--data-binary @- -- "$api/v1/extensions/publish"
	); then
		fail "couldn't reach $api to submit the release; re-run the workflow"
	fi
	token=''

	if [ "$status" = 202 ]; then
		local uuid
		uuid=$(jq -r '.submissionUUID // empty' <"$work/response.json" 2>/dev/null) || uuid=''
		[ -n "$uuid" ] || fail "Locally accepted the submission but returned no submission UUID"
		# It goes into GITHUB_OUTPUT and the job summary, so only a UUID will do.
		[[ $uuid =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
			fail "Locally accepted the submission but its submission UUID isn't a UUID: '$uuid'"
		printf 'submission-uuid=%s\n' "$uuid" >>"$GITHUB_OUTPUT"
		notice "submitted $namespace/$extension $tag to Locally as submission $uuid."
		if [ -n "${GITHUB_STEP_SUMMARY-}" ]; then
			# shellcheck disable=SC2016 # the backticks are markdown
			printf 'Submitted to Locally for review: submission `%s`\n\n' "$uuid" >>"$GITHUB_STEP_SUMMARY"
		fi
		return
	fi

	if [ "$status" = 429 ]; then
		fail "Locally returned HTTP 429: too many requests from this runner. Wait a minute, then re-run the workflow"
	fi

	local code message
	code=$(jq -r '.error // empty' <"$work/response.json" 2>/dev/null) || code=''
	if [ -z "$code" ]; then
		fail "Locally returned HTTP $status without an error code; re-run the workflow, and report it if it keeps happening"
	fi
	message=$(jq -r '.message // empty' <"$work/response.json")
	local detail="$code (HTTP $status)"
	[ -n "$message" ] && detail="$detail: $message"
	fail "Locally refused the submission: $detail. $(explain_error "$code")"
}

case ${1-} in
check) check ;;
send) send ;;
*)
	echo "usage: $0 check|send" >&2
	exit 2
	;;
esac
