#!/usr/bin/env bash
# Checks the action's inputs before anything is built into a release: the
# extension name and namespace, and that the tag is v<semver> and is the tag
# this run was started by.
#
# Reads INPUT_EXTENSION, INPUT_NAMESPACE, INPUT_TAG, INPUT_API_URL,
# INPUT_SUBMIT and GITHUB_REF. Prints an ::error:: for every problem found and
# exits non-zero if there were any.
#
# PUBLISH_EXTENSION_TEST_REF replaces GITHUB_REF. It exists only for this
# repository's end-to-end test, which runs from workflow_dispatch (GitHub
# doesn't let a workflow override GITHUB_REF), and is refused unless submit
# is false, so it can never be part of a submission.
set -euo pipefail

# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"

extension=${INPUT_EXTENSION-}
namespace=${INPUT_NAMESPACE-}
tag=${INPUT_TAG-}
ref=${GITHUB_REF-}
api_url=${INPUT_API_URL-}
submit=${INPUT_SUBMIT:-true}

# These match the rules Locally applies when an extension or publisher is
# created, so a name that passes here is one Locally can hold.
extension_re='^[a-z][a-z0-9-]{0,40}[a-z0-9]$'
namespace_re='^[a-z0-9][a-z0-9-]{0,38}$'

failed=0

if [ -n "${PUBLISH_EXTENSION_TEST_REF-}" ]; then
	if [ "$submit" != false ]; then
		error "PUBLISH_EXTENSION_TEST_REF is only for this action's own tests and requires submit: false"
		failed=1
	else
		warning "PUBLISH_EXTENSION_TEST_REF is set, so the tag check uses '$PUBLISH_EXTENSION_TEST_REF' instead of '$ref'. It's only for this action's own tests"
		ref=$PUBLISH_EXTENSION_TEST_REF
	fi
fi

if ! normalise_api_url "$api_url" >/dev/null; then
	error "$(api_url_rule "$api_url")"
	failed=1
fi

if ! [[ $extension =~ $extension_re ]]; then
	error "extension must be the extension's name without its namespace, such as resend: 2-42 lower-case letters, digits and hyphens, starting with a letter (got '$extension')"
	failed=1
fi

if ! [[ $namespace =~ $namespace_re ]]; then
	error "namespace must be a publisher namespace such as locallybuild: up to 39 lower-case letters, digits and hyphens, not starting with a hyphen (got '$namespace')"
	failed=1
fi

if ! [[ $tag =~ $semver_tag_re ]]; then
	error "tag must look like v1.2.3 (a v followed by a semantic version, optionally with a pre-release such as v1.2.3-rc.1), got '$tag'"
	failed=1
fi

if [ "$ref" != "refs/tags/$tag" ]; then
	error "run this from a tag push: the workflow ran for '$ref', but tag '$tag' needs refs/tags/$tag (trigger the workflow with 'on: push: tags')"
	failed=1
fi

exit "$failed"
