#!/bin/sh
set -e

# the config must live at this path; mount a directory containing it at
#   /etc/keepalived
CONFIG_FILE="/etc/keepalived/keepalived.conf"

# only run the pre-flight checks if we're launching keepalived itself (bare name
#   or full path like /usr/sbin/keepalived); anything else (e.g. `sh` for
#   debugging) gets exec'd as-is
case "${1}" in
  keepalived|*/keepalived)
    # keepalived exits silently with no config (and `keepalived -t` returns 0),
    #   so fail loudly instead
    if [ ! -f "${CONFIG_FILE}" ]
    then
      echo "ERROR: ${CONFIG_FILE} not found; mount a directory containing keepalived.conf at /etc/keepalived" >&2
      exit 1
    fi

    # validate the config using the same command and args that will run (so
    #   options like --config-id are honored); non-zero exit (and set -e) stops
    #   the container. note: this treats warnings as errors
    "$@" --config-test
    ;;
esac

# replace this shell with the CMD so it runs as PID 1 and receives signals
exec "$@"
