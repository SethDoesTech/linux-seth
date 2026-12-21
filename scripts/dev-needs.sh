#! /bin/sh
# SPDX-License-Identifier: GPL-2.0
# Copyright (c) 2020, Google LLC. All rights reserved.
# Author: Saravana Kannan <saravanak@google.com>

# Keep /bin/sh for targets that do not provide Bash.

help() {
	cat << EOF
Usage: $(basename "$0") [-c|-d|-m|-f] [filter options] <list of devices>

This script needs to be run on the target device once it has booted to a
shell.

The script takes as input a list of one or more device directories under
/sys/devices and then lists the probe dependency chain (suppliers and
parents) of these devices. It does a breadth first search of the dependency
chain, so the last entry in the output is close to the root of the
dependency chain.

By default it lists the full path to the devices under /sys/devices.

It also takes an optional modifier flag as the first parameter to change
what information is listed in the output. If the requested information is
not available, the device name is printed.

  -c	lists the compatible string of the dependencies
  -d	lists the driver name of the dependencies that have probed
  -m	lists the module name of the dependencies that have a module
  -f	list the firmware node path of the dependencies
  -g	list the dependencies as edges and nodes for graphviz
  -t	list the dependencies as edges for tsort

The filter options provide a way to filter out some dependencies:
  --allow-no-driver	By default dependencies that don't have a driver
			attached are ignored. This is to avoid following
			device links to "class" devices that are created
			when the consumer probes (as in, not a probe
			dependency). If you want to follow these links
			anyway, use this flag.

  --exclude-devlinks	Don't follow device links when tracking probe
			dependencies.

  --exclude-parents	Don't follow parent devices when tracking probe
			dependencies.

EOF
}

# All paths resolved here are directories. Run cd in a subshell.
resolve_dir() (
	CDPATH='' cd -P -- "$1" && pwd -P
)

find_parent() {
	PARENT=${1%/*}
	while [ -n "$PARENT" ] && [ "$PARENT" != /sys/devices ]
	do
		if [ -e "$PARENT/driver" ]
		then
			return 0
		fi
		PARENT=${PARENT%/*}
	done
	return 1
}

detail_compat() {
	f=$1/of_node/compatible
	if [ -e "$f" ]
	then
		# A compatible property is a list of NUL-terminated strings.
		tr '\000' '\n' < "$f" | paste -s -d ' ' -
	else
		printf '%s\n' "$1"
	fi
}

detail_module() {
	if [ -e "$1/driver/module" ]
	then
		path=$(resolve_dir "$1/driver/module") || return 1
		printf '%s\n' "${path##*/}"
	else
		printf '%s\n' "$1"
	fi
}

detail_driver() {
	if [ -e "$1/driver" ]
	then
		path=$(resolve_dir "$1/driver") || return 1
		printf '%s\n' "${path##*/}"
	else
		printf '%s\n' "$1"
	fi
}

detail_fwnode() {
	if [ -e "$1/firmware_node" ]
	then
		resolve_dir "$1/firmware_node"
	elif [ -e "$1/of_node" ]
	then
		resolve_dir "$1/of_node"
	else
		printf '%s\n' "$1"
	fi
}

detail_graphviz() {
	if [ "$2" != ROOT ]
	then
		printf '"%s"->"%s"\n' "${2##*/}" "${1##*/}"
	else
		printf '"%s"\n' "${1##*/}"
	fi
}

detail_tsort() {
	printf '"%s" "%s"\n' "$2" "$1"
}

detail_device() {
	printf '%s\n' "$1"
}

detail=detail_device
ALLOW_NO_DRIVER=0
ALLOW_DEVLINKS=1
ALLOW_PARENTS=1

while [ $# -gt 0 ]
do
	ARG=$1
	case $ARG in
		--help)
			help
			exit 0
			;;
		-c)
			detail=detail_compat
			;;
		-m)
			detail=detail_module
			;;
		-d)
			detail=detail_driver
			;;
		-f)
			detail=detail_fwnode
			;;
		-g)
			detail=detail_graphviz
			;;
		-t)
			detail=detail_tsort
			;;
		--allow-no-driver)
			ALLOW_NO_DRIVER=1
			;;
		--exclude-devlinks)
			ALLOW_DEVLINKS=0
			;;
		--exclude-parents)
			ALLOW_PARENTS=0
			;;
		*)
			# Stop at the first argument that's not an option.
			break
			;;
	esac
	shift
done

if [ $# -eq 0 ]
then
	help
	exit 1
fi

# Use the positional parameters as a FIFO. Keep visited paths separate
# from output lines since several devices may share a driver or module.
walk() {
	NL='
'
	SEEN=$NL
	while [ "$#" -gt 0 ]
	do
		CONSUMER=$(resolve_dir "$1") || return 1
		shift
		case $SEEN in
			*"$NL$CONSUMER$NL"*) continue ;;
		esac
		SEEN=$SEEN$CONSUMER$NL

		if [ ! -e "$CONSUMER/driver" ] && [ "$ALLOW_NO_DRIVER" -eq 0 ]
		then
			continue
		fi

		ROOT=1
		if [ "$ALLOW_DEVLINKS" -eq 1 ]
		then
			for SL in "$CONSUMER"/supplier:*
			do
				[ -d "$SL" ] || continue
				# Skip proxy links, which may introduce cycles.
				[ "$(cat "$SL/sync_state_only")" = 0 ] || continue
				SUPPLIER=$(resolve_dir "$SL/supplier") || return 1
				if [ ! -e "$SUPPLIER/driver" ] && [ "$ALLOW_NO_DRIVER" -eq 0 ]
				then
					continue
				fi

				set -- "$@" "$SUPPLIER"
				"$detail" "$CONSUMER" "$SUPPLIER" || return 1
				ROOT=0
			done
		fi

		if [ "$ALLOW_PARENTS" -eq 1 ] && find_parent "$CONSUMER"
		then
			set -- "$@" "$PARENT"
			"$detail" "$CONSUMER" "$PARENT" || return 1
			ROOT=0
		fi

		if [ "$ROOT" -eq 1 ]
		then
			"$detail" "$CONSUMER" ROOT || return 1
		fi
	done
}

# Preserve the first occurrence of each line in breadth-first order.
output=$(walk "$@") || exit 1
[ -n "$output" ] || exit 0
printf '%s\n' "$output" | awk '!seen[$0]++'
