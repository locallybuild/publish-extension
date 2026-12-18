# shellcheck shell=bash
# Helpers shared by the action's scripts. Source it; don't run it.
#
# Kept to bash 3.2 (macOS's /bin/bash) so the tests run on a Mac as well as on
# GitHub's runners: no associative arrays, mapfile or ${var,,}.

# A release tag: v followed by a semantic version (https://semver.org).
# shellcheck disable=SC2034 # used by the scripts that source this file
semver_tag_re='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$'

# escape_command_value escapes a message for a workflow command, so a newline
# in an input can't start a command of its own.
escape_command_value() {
	local s=$1
	s=${s//'%'/'%25'}
	s=${s//$'\r'/'%0D'}
	s=${s//$'\n'/'%0A'}
	printf '%s' "$s"
}

# error prints a GitHub Actions error annotation without exiting, so a check
# can report every problem it finds before failing.
error() {
	printf '::error::%s\n' "$(escape_command_value "$*")"
}

# fail prints an error annotation and exits.
fail() {
	error "$@"
	exit 1
}

notice() {
	printf '::notice::%s\n' "$(escape_command_value "$*")"
}

# sha256_hex prints the SHA-256 of stdin as lower-case hex. GitHub's Linux
# runners have sha256sum; macOS has shasum.
sha256_hex() {
	local out
	if command -v sha256sum >/dev/null 2>&1; then
		out=$(sha256sum)
	else
		out=$(shasum -a 256)
	fi
	printf '%s\n' "${out%% *}"
}

# file_size prints a file's size in bytes (wc -c works the same on GNU and
# BSD, unlike stat).
file_size() {
	local n
	n=$(wc -c <"$1")
	printf '%s\n' "${n//[[:space:]]/}"
}

warning() {
	printf '::warning::%s\n' "$(escape_command_value "$*")"
}

# normalise_api_url url prints the Locally API URL without trailing slashes,
# or fails if it isn't one the action will send a token to: https (http only
# for localhost and 127.0.0.1), no user name or password, query or fragment.
# Anything starting with "-" fails too, so it can't be read as a curl option.
normalise_api_url() {
	local url=$1
	case $url in -*) return 1 ;; esac
	while [[ $url == */ ]]; do
		url=${url%/}
	done
	local re='^(https?)://([^/?#@[:space:][:cntrl:]]+)(/[^?#[:space:][:cntrl:]]*)?$'
	[[ $url =~ $re ]] || return 1
	if [ "${BASH_REMATCH[1]}" = http ] && ! [[ ${BASH_REMATCH[2]} =~ ^(localhost|127\.0\.0\.1)(:[0-9]+)?$ ]]; then
		return 1
	fi
	printf '%s\n' "$url"
}

# api_url_rule url prints the error for an api-url normalise_api_url refuses.
api_url_rule() {
	printf "api-url must be an https:// URL with no user name, query or fragment, such as https://api.locally.build (http:// is allowed only for localhost and 127.0.0.1), got '%s'\n" "$1"
}
