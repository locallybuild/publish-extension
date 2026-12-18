# shellcheck shell=bash
# What each error from Locally's POST /v1/extensions/publish means, and what
# to do about it. Source it; don't run it.
#
# The codes mirror hosted-services'
# tools/api/internal/endpoints/oidc/extension_publish.go and the release
# checks in tools/common/githubrelease. Keep them in step when the API changes.

# explain_error code prints a one-line explanation of an API error code.
explain_error() {
	case $1 in
	invalid_request_body | missing_required_fields)
		echo "Locally couldn't read the request. This is a bug in the publish-extension action; please report it."
		;;
	invalid_extension)
		echo "The extension must be <namespace>/<name>. Check the extension and namespace inputs."
		;;
	invalid_tag)
		echo "The tag must be v followed by a semantic version, such as v1.2.3."
		;;
	invalid_token)
		echo "GitHub's OIDC token was malformed or had no iss or repository claim. Re-run the workflow."
		;;
	invalid_token_signature)
		echo "The OIDC token's signature didn't verify. Re-run the workflow to get a fresh token."
		;;
	token_expired)
		echo "The OIDC token expired before Locally checked it. Re-run the workflow."
		;;
	invalid_audience)
		echo "The token was made for another audience. Set api-url to the Locally API's public URL, such as https://api.locally.build."
		;;
	no_publisher_trust)
		echo "Locally has no publisher trust for this repository. Ask a Locally administrator to add one for it in the admin tool."
		;;
	workflow_not_allowed)
		echo "No publisher trust for this repository allows this workflow. The trust's workflow file must be this workflow's file name, and the run must be from a tag."
		;;
	extension_not_allowed)
		echo "This repository's trust doesn't list this extension, or the extension doesn't exist under this namespace. Ask a Locally administrator to add it to the trust."
		;;
	tag_mismatch)
		echo "The tag sent isn't the tag this run was started by. Leave the tag input at its default."
		;;
	version_exists)
		echo "This version is already published. Release a new version with a new tag."
		;;
	submission_in_progress)
		echo "A submission for this version is already awaiting review or approved. Wait for the review, or ask for it to be rejected before re-running."
		;;
	release_not_found)
		echo "Locally couldn't find the GitHub release for this tag. Locally reads releases without credentials, so the repository must be public."
		;;
	release_is_draft)
		echo "The GitHub release is a draft. Publish it, then re-run the workflow."
		;;
	no_assets)
		echo "Locally found no archive on the release named locally-extension-<name>-<os>-<arch>-v<version>.tar.gz for this extension and version."
		;;
	duplicate_target)
		echo "The release has more than one archive for the same os and arch."
		;;
	bad_asset_url)
		echo "An asset isn't hosted at this repository's release download path."
		;;
	internal_error)
		echo "Locally hit an internal error. Re-run the workflow, and report it if it keeps happening."
		;;
	upstream_error)
		echo "Locally couldn't reach GitHub or the token issuer. Re-run the workflow."
		;;
	publishing_unavailable)
		echo "Publishing isn't configured on this Locally API. Tell whoever runs it."
		;;
	*)
		echo "See the publishing guide for what this code means."
		;;
	esac
}
