#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# check-docs.sh - the documentation keeps up with the code:
#   - every directory under docs/ has a 00_index.org
#   - every docs/**/*.org starts with the org headers szzl's docs use
#   - every key in src/szzl/config/schema.tlw has a `*** KEY` heading in
#     docs/configuration/reference.org and appears in data/config.example.yaml
#   - every built-in command has a line in docs/usage/commands.org
#
# Usage: bash tests/support/check-docs.sh   (from the repository root)

set -euo pipefail

check_docs () {
	local fail=0
	local dir
	local file
	local header
	local key
	local leaf
	local section
	local cmd

	# 00_index.org everywhere
	while IFS= read -r dir
	do
		if [[ ! -f "${dir}/00_index.org" ]]
		then
			echo "check-docs: ${dir} has no 00_index.org"
			fail=1
		fi
	done < <(find docs -type d)

	# the org headers
	while IFS= read -r file
	do
		for header in '#+title:' '#+description:' '#+authors:' '#+created:' '#+updated:' '#+version:'
		do
			if ! head -n 12 "${file}" | grep -qF -- "${header}"
			then
				echo "check-docs: ${file} lacks ${header}"
				fail=1
			fi
		done
	done < <(find docs -name '*.org')

	# every config key: a reference heading and a place in the example
	while IFS= read -r key
	do
		if ! grep -qE "^\*+ ${key//./\\.}[[:space:]]*$" docs/configuration/reference.org
		then
			echo "check-docs: config key ${key} has no heading in docs/configuration/reference.org"
			fail=1
		fi
		section="${key%%.*}"
		leaf="${key#*.}"
		if ! awk -v s="${section}:" -v l="  ${leaf}:" '$0 == s { in_s = 1; next } /^[a-z]/ { in_s = 0 } in_s && index($0, l) == 1 { found = 1 } END { exit !found }' data/config.example.yaml
		then
			echo "check-docs: config key ${key} is missing from data/config.example.yaml"
			fail=1
		fi
	done < <(grep -soE 'k\("[a-z_]+\.[a-z_]+"' src/szzl/config/schema.tlw | sed -E 's/k\("([^"]+)"/\1/')

	# every built-in command is documented
	while IFS= read -r cmd
	do
		if ! grep -qF -- "${cmd}" docs/usage/commands.org
		then
			echo "check-docs: command ${cmd} is not in docs/usage/commands.org"
			fail=1
		fi
	done < <(grep -soE 'add\(app, "[a-z_.]+"' src/szzl/core/builtin.tlw | sed -E 's/add\(app, "([^"]+)"/\1/')

	return "${fail}"
}

check_docs "$@"
