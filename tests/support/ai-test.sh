#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# ai-test.sh - the AI flow end to end, against a fake ace-server.
#
# Starts tests/support/fake-ace-server.py on a free loopback port and a
# real `szzl --daemon` (fakesink, no plugins, no MPRIS, the sandbox on)
# whose ai.url points at it, with lyrics on and a key file. Then
# `szzl ctl ai.play lofi` and checks:
#   - a tune appears in ai.folder/Lo-fi, named for its tempo and key
#     (20261206-201500-88bpm-C-minor.mp3), starting with an ID3 tag whose
#     title is the line the lyrics sing most ("Hold on tonight")
#   - the model was asked again for a song written without words (the
#     fake writes none the first time)
#   - every request carried the key as a bearer token, and /synth got the
#     plan /lm wrote (its audio_codes)
#   - ai.status counts the tune; ai.stop turns the flow off
#   - quitting szzl with a job in flight (the fake holds it "running")
#     cancels that job on the server before szzl exits
# It skips (exit 0) without python3. Nothing outside one temporary
# directory is touched; it is removed at exit, and both processes stopped.
#
# Usage: bash tests/support/ai-test.sh PATH/TO/szzl

set -euo pipefail

SZZL=""
TMP_DIR=""
SERVER_PID=""
DAEMON_PID=""
SOCK=""
CFG=""

# stop the processes and remove the temporary directory (EXIT trap)
cleanup () {
	if [[ -n "${DAEMON_PID}" ]]
	then
		kill "${DAEMON_PID}" 2>/dev/null || true
		wait "${DAEMON_PID}" 2>/dev/null || true
	fi
	if [[ -n "${SERVER_PID}" ]]
	then
		kill "${SERVER_PID}" 2>/dev/null || true
		wait "${SERVER_PID}" 2>/dev/null || true
	fi
	if [[ -n "${TMP_DIR}" ]]
	then
		rm -rf -- "${TMP_DIR}"
	fi
}

# print a skip notice and leave successfully
skip () {
	echo "ai-test: skipped: ${1}"
	exit 0
}

# print a failure (with the daemon's stderr and the server's log) and leave
fail () {
	echo "ai-test: FAILED: ${1}"
	if [[ -n "${TMP_DIR}" ]]
	then
		echo "--- szzl stderr"
		cat -- "${TMP_DIR}/szzl.err" 2>/dev/null || true
		echo "--- fake ace-server log"
		cat -- "${TMP_DIR}/ace.log" 2>/dev/null || true
	fi
	exit 1
}

# run a command in the daemon and print its result
ctl () {
	"${SZZL}" -c "${CFG}" --socket "${SOCK}" ctl "$@"
}

ai_test () {
	if [[ $# -ne 1 ]]
	then
		echo 'ai_test() requires 1 positional argument'
		echo 'ai_test <path/to/szzl>'
		exit 1
	fi

	SZZL="$(realpath -- "${1}")"
	local here
	local port=""
	local tune=""
	local i
	local status
	local lm_before
	local cancels

	command -v python3 >/dev/null || skip "no python3 for the fake ace-server"
	here="$(dirname -- "$(realpath -- "${BASH_SOURCE[0]}")")"

	trap cleanup EXIT
	TMP_DIR="$(mktemp -d /tmp/szzl-ai.XXXXXX)"
	SOCK="${TMP_DIR}/s.sock"
	CFG="${TMP_DIR}/config.yaml"
	export SZZL_CONFIG_DIR="${TMP_DIR}/cfg"
	export SZZL_DATA_DIR="${TMP_DIR}/data"
	export XDG_STATE_HOME="${TMP_DIR}/state"
	export TLW_CAPS_QUIET=1

	# the fake model, on a port the kernel picks
	python3 -I "${here}/fake-ace-server.py" "${TMP_DIR}/port" "${TMP_DIR}/ace.log" "${TMP_DIR}/hold" &
	SERVER_PID=$!
	for (( i = 0; i < 100; i++ ))
	do
		if [[ -s "${TMP_DIR}/port" ]]
		then
			port="$(<"${TMP_DIR}/port")"
			break
		fi
		sleep 0.1
	done
	[[ -n "${port}" ]] || fail "the fake ace-server did not start"

	printf 'secret\n' >"${TMP_DIR}/key"
	cat >"${CFG}" <<-EOF
	ai:
	  url: http://127.0.0.1:${port}/v1
	  key_file: ${TMP_DIR}/key
	  folder: ${TMP_DIR}/music
	  duration: 30
	  ahead: 1
	  lyrics: true
	log:
	  file: ${TMP_DIR}/szzl.log
	EOF

	"${SZZL}" -c "${CFG}" --daemon --sink fakesink --no-mpris --no-plugins --no-autoplay \
		--socket "${SOCK}" 2>"${TMP_DIR}/szzl.err" &
	DAEMON_PID=$!
	for (( i = 0; i < 100; i++ ))
	do
		if [[ -S "${SOCK}" ]]
		then
			break
		fi
		sleep 0.1
	done
	[[ -S "${SOCK}" ]] || fail "the daemon did not open its socket"

	ctl ai.play lofi >/dev/null || fail "ai.play lofi failed"

	# the first tune: written out (twice: the first try has no words), rendered, saved
	for (( i = 0; i < 200; i++ ))
	do
		tune="$(find "${TMP_DIR}/music/Lo-fi" -maxdepth 1 -name '*.mp3' -print -quit 2>/dev/null || true)"
		if [[ -n "${tune}" ]]
		then
			break
		fi
		sleep 0.1
	done
	[[ -n "${tune}" ]] || fail "no tune was saved in ${TMP_DIR}/music/Lo-fi"
	[[ "$(basename -- "${tune}")" =~ ^[0-9]{8}-[0-9]{6}-88bpm-C-minor\.mp3$ ]] \
		|| fail "the tune's name does not say its tempo and key: ${tune}"
	[[ "$(head -c 3 -- "${tune}")" == "ID3" ]] || fail "the tune has no ID3 tag"
	grep -qa 'Hold on tonight' -- "${tune}" || fail "the tune's title is not its hook"

	(( $(grep -c '^POST /lm ' "${TMP_DIR}/ace.log") >= 2 )) \
		|| fail "a song written without words was not written again"
	if grep -E '^(GET|POST) ' "${TMP_DIR}/ace.log" | grep -qv 'auth=Bearer secret'
	then
		fail "a request went without the key"
	fi
	grep -q '^POST /synth .*audio_codes' "${TMP_DIR}/ace.log" \
		|| fail "/synth did not get the plan /lm wrote"

	for (( i = 0; i < 50; i++ ))
	do
		status="$(ctl ai.status 2>/dev/null || true)"
		if [[ "${status}" == *"Lo-fi, sung: "*" made"* && "${status}" != *": 0 made"* ]]
		then
			break
		fi
		sleep 0.1
	done
	[[ "${status}" == *"Lo-fi, sung: "*" made"* && "${status}" != *": 0 made"* ]] \
		|| fail "ai.status does not count the tune: ${status}"

	[[ "$(ctl ai.stop)" == *off* ]] || fail "ai.stop did not stop the flow"
	[[ "$(ctl ai.status)" == *off* ]] || fail "ai.status after ai.stop is not off"

	# quitting with a job in flight calls it off on the server
	: >"${TMP_DIR}/hold"
	lm_before="$(grep -c '^POST /lm ' "${TMP_DIR}/ace.log")"
	ctl ai.play jazz >/dev/null || fail "ai.play jazz failed"
	for (( i = 0; i < 100; i++ ))
	do
		if (( $(grep -c '^POST /lm ' "${TMP_DIR}/ace.log") > lm_before ))
		then
			break
		fi
		sleep 0.1
	done
	(( $(grep -c '^POST /lm ' "${TMP_DIR}/ace.log") > lm_before )) || fail "ai.play jazz asked the model for nothing"
	cancels="$(grep -c 'cancel=1' "${TMP_DIR}/ace.log" || true)"
	ctl app.quit >/dev/null 2>&1 || true
	for (( i = 0; i < 100; i++ ))
	do
		if ! kill -0 "${DAEMON_PID}" 2>/dev/null
		then
			break
		fi
		sleep 0.1
	done
	kill -0 "${DAEMON_PID}" 2>/dev/null && fail "the daemon did not quit"
	wait "${DAEMON_PID}" 2>/dev/null || true
	DAEMON_PID=""
	(( $(grep -c 'cancel=1' "${TMP_DIR}/ace.log" || true) > cancels )) \
		|| fail "quitting left the model's job running (no cancel reached the server)"
	echo "ai-test: ok (a sung tune made, named, titled and counted; the key sent; lyrics retried; a job in flight cancelled on quit)"
}

ai_test "$@"
