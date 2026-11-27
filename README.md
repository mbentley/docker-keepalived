# mbentley/keepalived

Minimal Alpine-based [keepalived](https://www.keepalived.org/) image for running VRRP (floating virtual IPs) in a container.

## Contents

* [Usage](#usage)
* [Required capabilities](#required-capabilities)
* [Configuration](#configuration)
* [Entrypoint behavior](#entrypoint-behavior)
* [Example: HA HAProxy on macvlan](#example-ha-haproxy-on-macvlan)
* [Optional: realtime scheduling](#optional-realtime-scheduling)
* [Building](#building)

## Usage

The image does not ship a config file; you must mount one:

```bash
docker run -d \
  --name keepalived \
  --cap-add NET_ADMIN \
  --cap-add NET_BROADCAST \
  --cap-add NET_RAW \
  -v "${PWD}/keepalived.conf:/etc/keepalived/keepalived.conf:ro" \
  mbentley/keepalived
```

## Required capabilities

| Capability      | Why                                          |
| --------------- | -------------------------------------------- |
| `NET_ADMIN`     | Add/remove the virtual IP on the interface   |
| `NET_BROADCAST` | Send gratuitous ARP when taking over the VIP |
| `NET_RAW`       | Open the raw socket used for VRRP adverts    |

Without these, keepalived will start but log permission errors when it tries to open the VRRP socket or add the address.

## Configuration

The default config path is `/etc/keepalived/keepalived.conf`. A minimal config for testing:

```nginx
global_defs {
  script_user root
  enable_script_security
}

vrrp_instance STUB {
  state BACKUP
  interface eth0
  virtual_router_id 51
  priority 100
  advert_int 1

  authentication {
    auth_type PASS
    auth_pass stubpass
  }

  # TEST-NET-1 address (RFC 5737); safe placeholder
  virtual_ipaddress {
    192.0.2.10/32 dev eth0
  }
}
```

With no peer, the instance will transition to `MASTER` after a few seconds:

```text
(STUB) Entering BACKUP STATE (init)
(STUB) Entering MASTER STATE
```

## Entrypoint behavior

`CMD` holds the full keepalived command:

```bash
keepalived --dont-fork --log-console --no-syslog -f /etc/keepalived/keepalived.conf
```

To change arguments, override the whole command rather than appending to it:

```bash
docker run ... mbentley/keepalived \
  keepalived --dont-fork --log-console --no-syslog --log-detail -f /etc/keepalived/custom.conf
```

When the command is `keepalived` (or a path ending in `/keepalived`, such as `/usr/sbin/keepalived`), the entrypoint runs pre-flight checks before starting:

1. Determines the config file from `-f <path>`, `--use-file <path>`, or `--use-file=<path>` (defaults to `/etc/keepalived/keepalived.conf`)
2. Exits with an error if the config file doesn't exist (keepalived on its own exits silently with no config)
3. Validates the config with `keepalived -t`; the container exits if the config is invalid

Any other command (for example, `sh` for debugging) is run as-is without checks:

```bash
docker run -it --rm mbentley/keepalived sh
```

## Example: HA HAProxy on macvlan

Run keepalived as the owner of the macvlan network namespace and have HAProxy share it with `network_mode: service:keepalived`. Each node gets its own macvlan IP; the VIP floats between them.

| Node | Container IP   | Priority |
| ---- | -------------- | -------- |
| A    | `192.168.1.11` | 150      |
| B    | `192.168.1.12` | 100      |
| VIP  | `192.168.1.10` | n/a      |

`compose.yaml` (node A):

```yaml
services:
  keepalived:
    image: mbentley/keepalived
    networks:
      lan:
        ipv4_address: 192.168.1.11
    cap_add:
      - NET_ADMIN
      - NET_BROADCAST
      - NET_RAW
    volumes:
      - ./keepalived.conf:/etc/keepalived/keepalived.conf:ro
    restart: unless-stopped

  haproxy:
    image: haproxy:3.2
    network_mode: service:keepalived
    depends_on:
      - keepalived
    volumes:
      - ./haproxy.cfg:/usr/local/etc/haproxy/haproxy.cfg:ro
    restart: unless-stopped

networks:
  lan:
    external: true
```

`keepalived.conf` (node A; on node B, set `priority 100` and swap `unicast_src_ip` / `unicast_peer`):

```nginx
global_defs {
  script_user root
  enable_script_security
}

vrrp_script chk_haproxy {
  script "/usr/bin/wget -q -T 1 -O /dev/null http://127.0.0.1:8405/healthz"
  interval 2
  fall 2
  rise 2
}

vrrp_instance HAPROXY {
  state BACKUP
  interface eth0
  virtual_router_id 51
  priority 150
  advert_int 1
  unicast_src_ip 192.168.1.11
  unicast_peer {
    192.168.1.12
  }
  authentication {
    auth_type PASS
    auth_pass changeme
  }
  virtual_ipaddress {
    192.168.1.10/24 dev eth0
  }
  track_script {
    chk_haproxy
  }
}
```

Relevant `haproxy.cfg` bits:

```haproxy
# health endpoint for keepalived's track_script
frontend health
  bind 127.0.0.1:8405
  mode http
  monitor-uri /healthz

# bind to the wildcard, not the VIP, so HAProxy starts on the backup node too
frontend https
  bind :443
  ...
```

Notes:

* Because HAProxy shares keepalived's network namespace, recreating the keepalived container requires recreating HAProxy as well. `docker compose up` handles this; a bare `docker restart keepalived` does not.
* Use `nopreempt` in the `vrrp_instance` if you don't want the VIP to move back automatically when the higher-priority node recovers.
* Avoid `use_vmac`; it tries to create a macvlan on top of the container's macvlan interface. Gratuitous ARP is sufficient.
* As with any macvlan setup, the Docker host itself can't reach the container IPs or the VIP directly.

## Optional: realtime scheduling

On startup, keepalived may log:

```text
NOTICE: setting config option max_auto_priority should result in better keepalived performance
```

To enable it, add `max_auto_priority` to `global_defs` and grant `SYS_NICE`:

```nginx
global_defs {
  max_auto_priority
}
```

```bash
docker run ... --cap-add SYS_NICE ... mbentley/keepalived
```

This lets the VRRP process raise itself to realtime priority so adverts stay on time under host load. It's optional; on a lightly loaded host it makes little difference.

## Building

```bash
docker build -t mbentley/keepalived .
```
