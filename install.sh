#!/bin/sh
set -u
ORIG_PATH=$PATH

TOOLKIT=${1:-}
case "$TOOLKIT" in
sap-cpq-axi)
	REPO=https://github.com/CanidiumLLC/sap-cpq-axi
	PY=3.12.15
	;;
sap-workflow-axi)
	REPO=https://github.com/CanidiumLLC/sap-workflow-axi
	PY=3.12.15
	;;
*)
	echo "usage: curl -LsSf https://canidiumllc.github.io/toolkits/install.sh | sh -s <toolkit>   (toolkits: sap-cpq-axi, sap-workflow-axi)" >&2
	exit 64
	;;
esac
UV_VERSION=0.12.23
CLIENT_ID=Iv23liJtzBAKnsT8xlN3
OWNER="the person who sent you this command"
START=$(date +%s)

step() { printf '\n%s\n' "$*"; }
stop() {
	printf '\nSTOPPED: %s\n' "$1" >&2
	[ -z "${2:-}" ] || printf 'What to do: %s\n' "$2" >&2
	exit 1
}

echo "Installing $TOOLKIT for $(id -un)"

step "1/4 Git"
if ! git --version >/dev/null 2>&1; then
	[ "$(uname -s)" = Darwin ] || stop "Git is not installed" "install Git, then paste the install command again"
	echo "  Apple's Command Line Tools (they include Git) are needed first."
	echo "  Click Install in the window that opened, then Agree."
	echo "  (If you don't see the window, click its icon in the Dock.)"
	echo "  This takes a few minutes; this window carries on by itself."
	WAITED=0
	until xcode-select -p >/dev/null 2>&1 && [ -x "$(xcode-select -p)/usr/bin/git" ]; do
		[ "$WAITED" -lt 1800 ] || stop "the Command Line Tools did not install within 30 minutes" \
			"click Install in the Command Line Tools window (its icon is in the Dock), then paste the install command again"
		sleep 5
		WAITED=$((WAITED + 5))
	done
	git --version >/dev/null 2>&1 || stop "the Command Line Tools installed but Git does not run" "send $OWNER this output"
fi
echo "  ok  $(git --version)"

step "2/4 uv (installs Python tools for your user only)"
BIN=${UV_INSTALL_DIR:-${XDG_BIN_HOME:-$HOME/.local/bin}}
PATH="$BIN:$PATH"
export PATH
if command -v uv >/dev/null 2>&1; then
	echo "  ok  $(uv --version)"
else
	curl -LsSf "https://astral.sh/uv/$UV_VERSION/install.sh" | sh -s -- --quiet ||
		stop "uv did not install" "check the network connection, then paste the install command again"
	command -v uv >/dev/null 2>&1 || stop "uv installed but cannot be found in $BIN" "send $OWNER this output"
	echo "  ok  installed $(uv --version)"
fi

step "3/4 GitHub access to $REPO"
NO_ACCESS_WHY="GitHub did not give read access to $REPO: either your GitHub account cannot read it, or the Canidium Toolkit Installer app is not installed on it"
NO_ACCESS="ask $OWNER for read access to $REPO; if you already have it, $OWNER adds the repository in the Canidium Toolkit Installer app's Repository access settings. Then paste the install command again"
REFRESH=
if [ -n "${TOOLKIT_SOURCE:-}" ]; then
	echo "  skipped: installing from $TOOLKIT_SOURCE"
else
	field() { sed -n "s/.*\"$1\": *\"\{0,1\}\([^\",}]*\).*/\1/p"; }
	ask() { curl -fsS -X POST -H "Accept: application/json" "$@"; }
	START_JSON=$(ask -d "client_id=$CLIENT_ID" https://github.com/login/device/code) ||
		stop "could not reach GitHub" "check the network connection, then paste the install command again"
	DEVICE=$(printf '%s' "$START_JSON" | field device_code)
	CODE=$(printf '%s' "$START_JSON" | field user_code)
	PAGE=$(printf '%s' "$START_JSON" | field verification_uri)
	WAIT=$(printf '%s' "$START_JSON" | field interval)
	[ -n "$DEVICE" ] || stop "GitHub did not start the sign-in" "send $OWNER this output"
	echo "  Sign in to GitHub in the browser page that opens and approve."
	echo "  If it asks for a code, enter:  $CODE"
	echo "  (page: $PAGE)"
	if command -v pbcopy >/dev/null 2>&1; then printf '%s' "$CODE" | pbcopy && echo "  The code is on the clipboard."; fi
	if command -v open >/dev/null 2>&1; then open "$PAGE" 2>/dev/null; elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$PAGE" >/dev/null 2>&1; fi
	WAIT=${WAIT:-5}
	ACCESS=
	DEADLINE=$(($(date +%s) + 900))
	while [ -z "$ACCESS" ]; do
		[ "$(date +%s)" -lt "$DEADLINE" ] || stop "the sign-in code expired" "paste the install command again"
		sleep "$WAIT"
		ANSWER=$(ask -d "client_id=$CLIENT_ID" -d "device_code=$DEVICE" \
			-d "grant_type=urn:ietf:params:oauth:grant-type:device_code" https://github.com/login/oauth/access_token) || continue
		ACCESS=$(printf '%s' "$ANSWER" | field access_token)
		case "$(printf '%s' "$ANSWER" | field error)" in
		"" | authorization_pending) ;;
		slow_down) WAIT=$((WAIT + 5)) ;;
		access_denied) stop "the GitHub sign-in was cancelled" "paste the install command again and click Authorize" ;;
		*) stop "GitHub sign-in failed: $(printf '%s' "$ANSWER" | field error_description)" "paste the install command again" ;;
		esac
	done
	REFRESH=$(printf '%s' "$ANSWER" | field refresh_token)
	GIT_CONFIG_COUNT=1
	GIT_CONFIG_KEY_0="http.${REPO%/*}/.extraheader"
	GIT_CONFIG_VALUE_0="Authorization: Basic $(printf 'x-access-token:%s' "$ACCESS" | base64 | tr -d '\n')"
	GCM_INTERACTIVE=never
	GIT_TERMINAL_PROMPT=0
	export GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 GCM_INTERACTIVE GIT_TERMINAL_PROMPT
	ACCESS=
	git ls-remote "$REPO" HEAD >/dev/null 2>&1 || stop "$NO_ACCESS_WHY" "$NO_ACCESS"
	echo "  ok  signed in; read access"
fi

step "4/4 $TOOLKIT"
if [ -z "${TOOLKIT_SOURCE:-}" ]; then
REF=${TOOLKIT_REF:-$(git ls-remote --tags --refs "$REPO" | sed -n 's#.*refs/tags/##p' |
	sed -n 's/^\(.*v\)\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$/\2 \1\2/p' |
	sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1 | cut -d ' ' -f 2)}
[ -n "$REF" ] || stop "no release of $TOOLKIT was found" "send $OWNER this output"
fi
SOURCE=${TOOLKIT_SOURCE:-git+$REPO@$REF}
echo "  installing $SOURCE (about a minute the first time)"
uv tool install --force --quiet --python "$PY" "$SOURCE" ||
	stop "uv tool install did not finish" "paste the install command again; if it repeats, send $OWNER this output"
TOOL_BIN=$(uv tool dir --bin)
SETUP=$(printf '%s\n' "$REFRESH" | "$TOOL_BIN/$TOOLKIT" self setup --json --github-token-stdin --seconds "$(($(date +%s) - START))") ||
	{ printf '%s\n' "$SETUP"; stop "$TOOLKIT self setup failed" "run $TOOL_BIN/$TOOLKIT self setup and send $OWNER its output"; }
printf '%s\n' "$SETUP"
case "$SETUP" in
*'"github_sign_in": "not saved'*) echo 'The sign-in was not saved; the next update asks you to approve in the browser again' ;;
esac
UV=$(command -v uv)
PATH_FAILED=
case ":$ORIG_PATH:" in
*":$TOOL_BIN:"*) ;;
*)
	if [ -z "${UV_NO_MODIFY_PATH:-}" ]; then
		for LOGIN in zsh bash; do
			SHELL=/bin/$LOGIN PATH=$ORIG_PATH "$UV" tool update-shell >/dev/null 2>&1 || PATH_FAILED=1
		done
	else
		PATH_FAILED=1
	fi
	;;
esac

printf '\nDone in %ss: %s from %s.\n' "$(($(date +%s) - START))" "$TOOLKIT" "${TOOLKIT_SOURCE:-$REF}"
echo "Update later with:    $TOOLKIT self update"
echo "Uninstall with:       $TOOLKIT self uninstall"
NOTICE=$(printf '%s\n' "$SETUP" | sed -n 's/.*"notice": *"\([^"]*\)".*/\1/p')
[ -z "$NOTICE" ] || echo "$NOTICE"
if [ -n "$PATH_FAILED" ]; then
	echo "Could not update PATH; add $TOOL_BIN to your shell PATH."
else
	echo "(In a new terminal window, if $TOOLKIT is not found here.)"
fi

if (: </dev/tty) 2>/dev/null; then
	"$TOOL_BIN/$TOOLKIT" self finish </dev/tty ||
		echo "The last step did not finish: run $TOOLKIT self finish"
fi
