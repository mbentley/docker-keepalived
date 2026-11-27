#!/bin/sh
set -e

# only run the pre-flight checks if we're launching keepalived itself (bare name
#   or full path like /usr/sbin/keepalived); anything else (e.g. `sh` for
#   debugging) gets exec'd as-is
case "${1}" in
  keepalived|*/keepalived)
    # default config path; overridden below if -f/--use-file is passed
    CONFIG_FILE="/etc/keepalived/keepalived.conf"
    PREV_ARG=""

    # walk the args to find the config file path keepalived will actually use
    for ARG in "$@"
    do
      # handle the space-separated form: `-f /path` or `--use-file /path`
      #   (the previous arg was the flag, so this arg is the path)
      case "${PREV_ARG}" in
        -f|--use-file)
          CONFIG_FILE="${ARG}"
          ;;
      esac

      # handle the equals form: `--use-file=/path`
      case "${ARG}" in
        --use-file=*)
          CONFIG_FILE="${ARG#--use-file=}"
          ;;
      esac

      PREV_ARG="${ARG}"
    done

    # keepalived exits silently with no config, so fail loudly instead
    if [ ! -f "${CONFIG_FILE}" ]
    then
      echo "ERROR: ${CONFIG_FILE} not found; mount a config file" >&2
      exit 1
    fi

    # validate the config syntax using the same binary that was passed in;
    #   non-zero exit (and set -e) stops the container
    "${1}" -t -f "${CONFIG_FILE}"
    ;;
esac

# replace this shell with the CMD so it runs as PID 1 and receives signals
exec "$@"
