#!/usr/bin/env bash
# Hermetic environment for cases that run libexec/launch.sh.
#
# launch.sh reads RIOTBOX_* from the caller's environment and sources the
# user and system config layers. A developer's own config, or a RiotBox
# session running the suite (which exports RIOTBOX_NESTED=1 and more), would
# otherwise change which launch path the case exercises.
#
# riotbox_test_isolate_env <dir> unsets every RIOTBOX_* variable and the
# Context Mode variables launch.sh reads, then points the config layers at
# empty directories under <dir>: XDG_CONFIG_HOME=<dir>/.config and
# RIOTBOX_SYSCONF_DIR=<dir>/sysconf (host-config.sh honours both, so /etc is
# never read). Call it first; a case then exports whatever it sets on purpose.
# A case that writes its own config may re-export XDG_CONFIG_HOME afterwards.

riotbox_test_isolate_env() {
	local dir="$1" name
	for name in $(compgen -v RIOTBOX_); do
		unset "${name}"
	done
	unset CONTEXT_MODE_DIR CONTEXT_MODE_DATA_DIR _CONTEXT_MODE_WIRED
	mkdir -p "${dir}/.config" "${dir}/sysconf"
	export XDG_CONFIG_HOME="${dir}/.config"
	export RIOTBOX_SYSCONF_DIR="${dir}/sysconf"
}
