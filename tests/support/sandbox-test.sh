#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# sandbox-test.sh - the process sandbox and its opt-out, end to end.
#
# szzl's capability set lets it write under ~, /tmp, /run/user, /run/media,
# /media, /mnt and /dev. This starts `szzl --daemon` (fakesink, no plugins,
# no MPRIS) four times with log.file pointing somewhere else (a directory
# under /var/tmp) or under /tmp, asks `szzl status` over the socket, quits it
# with `szzl ctl app.quit`, and checks:
#   - sandbox on (the default): status says active and the log outside the
#     set is never written (Landlock refuses the open)
#   - sandbox on, log under /tmp: the log has the "sandbox: active" line
#   - sandbox.enabled: false in the config file: status says declined with
#     the file in the reason, the log outside the set is written and has the
#     "sandbox: declined" line, stderr has tallow's notice
#   - --no-sandbox: the same for one run
# It skips (exit 0) when the kernel has no Landlock or /var/tmp is not usable
# as a place outside the set. Nothing outside two temporary directories is
# touched; both are removed at exit.
#
# Usage: bash tests/support/sandbox-test.sh PATH/TO/szzl

set -euo pipefail

SZZL=""
TMP_DIR=""
OUT_DIR=""
SOCK=""
CFG=""

# remove the temporary directories (EXIT trap)
cleanup () {
	if [[ -n "${TMP_DIR}" ]]
	then
		rm -rf -- "${TMP_DIR}"
	fi
	if [[ -n "${OUT_DIR}" ]]
	then
		rm -rf -- "${OUT_DIR}"
	fi
}

# print a skip notice and leave successfully
skip () {
	echo "sandbox-test: skipped: ${1}"
	exit 0
}

# print a failure and leave
fail () {
	echo "sandbox-test: FAILED: ${1}"
	exit 1
}

# is $1 (an absolute, resolved path) inside szzl's writable set
inside_set () {
	local p="${1}"
	local d

	for d in "${HOME}" /tmp /run/user /run/media /media /mnt /dev
	do
		d="$(realpath -m -- "${d}")"
		if [[ "${p}" == "${d}" || "${p}" == "${d}/"* ]]
		then
			return 0
		fi
	done
	return 1
}

# run one daemon: run_case NAME LOG_FILE EXTRA_ARGS...; leaves the status
# reply in ${TMP_DIR}/NAME.status and stderr in ${TMP_DIR}/NAME.err
run_case () {
	if [[ $# -lt 2 ]]
	then
		echo 'run_case() requires at least 2 positional arguments'
		echo 'run_case <name> <log-file> [szzl-args ...]'
		exit 1
	fi

	local name="${1}"
	local log="${2}"
	shift 2
	local pid
	local i

	rm -f -- "${SOCK}"
	"${SZZL}" -c "${CFG}" --daemon --sink fakesink --no-mpris --no-plugins --no-autoplay \
		--socket "${SOCK}" --set "log.file=${log}" "$@" 2>"${TMP_DIR}/${name}.err" &
	pid=$!
	for (( i = 0; i < 100; i++ ))
	do
		if [[ -S "${SOCK}" ]]
		then
			break
		fi
		sleep 0.1
	done
	if [[ ! -S "${SOCK}" ]]
	then
		kill "${pid}" 2>/dev/null || true
		cat -- "${TMP_DIR}/${name}.err"
		fail "${name}: the daemon did not open its socket"
	fi
	"${SZZL}" -c "${CFG}" --socket "${SOCK}" "$@" status >"${TMP_DIR}/${name}.status" 2>/dev/null \
		|| fail "${name}: szzl status failed"
	"${SZZL}" -c "${CFG}" --socket "${SOCK}" "$@" ctl app.quit >/dev/null 2>&1 || true
	for (( i = 0; i < 100; i++ ))
	do
		if ! kill -0 "${pid}" 2>/dev/null
		then
			break
		fi
		sleep 0.1
	done
	if kill -0 "${pid}" 2>/dev/null
	then
		kill "${pid}" 2>/dev/null || true
		fail "${name}: the daemon did not quit"
	fi
	wait "${pid}" || true
}

# the status reply has "sandbox": "$2"
expect_state () {
	local name="${1}"
	local state="${2}"

	if ! grep -qF -- "\"sandbox\": \"${state}\"" "${TMP_DIR}/${name}.status"
	then
		cat -- "${TMP_DIR}/${name}.status"
		fail "${name}: status does not say sandbox ${state}"
	fi
}

sandbox_test () {
	if [[ $# -ne 1 ]]
	then
		echo 'sandbox_test() requires 1 positional argument'
		echo 'sandbox_test <path/to/szzl>'
		exit 1
	fi

	SZZL="$(realpath -- "${1}")"
	local outside

	if [[ ! -r /sys/kernel/security/lsm ]] || ! grep -qw landlock /sys/kernel/security/lsm
	then
		skip "no Landlock in this kernel"
	fi
	if [[ ! -d /var/tmp || ! -w /var/tmp ]]
	then
		skip "/var/tmp is not writable"
	fi

	trap cleanup EXIT
	TMP_DIR="$(mktemp -d /tmp/szzl-sbx.XXXXXX)"
	OUT_DIR="$(mktemp -d /var/tmp/szzl-sbx.XXXXXX)"
	OUT_DIR="$(realpath -- "${OUT_DIR}")"
	if inside_set "${OUT_DIR}"
	then
		skip "${OUT_DIR} is inside szzl's writable set"
	fi
	SOCK="${TMP_DIR}/s.sock"
	CFG="${TMP_DIR}/config.yaml"
	export SZZL_CONFIG_DIR="${TMP_DIR}/cfg"
	export SZZL_DATA_DIR="${TMP_DIR}/data"
	export XDG_STATE_HOME="${TMP_DIR}/state"
	unset TLW_CAPS_QUIET

	# 1. the default: the sandbox is on and a write outside the set fails
	: >"${CFG}"
	outside="${OUT_DIR}/on.log"
	run_case on "${outside}"
	if grep -q 'has no Landlock' "${TMP_DIR}/on.err"
	then
		skip "Landlock is not enforced here"
	fi
	expect_state on active
	if [[ -e "${outside}" ]]
	then
		fail "on: ${outside} was written although the sandbox is on"
	fi

	# 2. the startup line, with the log where the sandbox allows it
	run_case on_log "${TMP_DIR}/on.log"
	grep -q 'INFO sandbox: active' "${TMP_DIR}/on.log" \
		|| fail "on_log: no 'sandbox: active' line in the log"

	# 3. sandbox.enabled: false in the file
	printf 'sandbox:\n  enabled: false\n' >"${CFG}"
	outside="${OUT_DIR}/file.log"
	run_case file "${outside}"
	expect_state file declined
	grep -qF -- "\"sandbox_reason\": \"sandbox.enabled is false in ${CFG}\"" "${TMP_DIR}/file.status" \
		|| fail "file: the reason does not name ${CFG}"
	[[ -s "${outside}" ]] || fail "file: ${outside} was not written with the sandbox declined"
	grep -q 'WARNING sandbox: declined (sandbox.enabled is false in' "${outside}" \
		|| fail "file: no 'sandbox: declined' line in the log"
	grep -q 'tallow: sandbox: declined' "${TMP_DIR}/file.err" \
		|| fail "file: no notice on stderr"

	# 4. --no-sandbox, for one run
	: >"${CFG}"
	outside="${OUT_DIR}/flag.log"
	run_case flag "${outside}" --no-sandbox
	expect_state flag declined
	[[ -s "${outside}" ]] || fail "flag: ${outside} was not written with --no-sandbox"

	echo "sandbox-test: ok (on, its log line, sandbox.enabled false, --no-sandbox)"
}

sandbox_test "$@"
