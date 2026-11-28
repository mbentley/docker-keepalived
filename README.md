# mbentley/keepalived

Minimal Alpine-based [keepalived](https://www.keepalived.org/) image for running VRRP (floating virtual IPs) in a container.

## Contents

* [Usage](#usage)
* [Required capabilities](#required-capabilities)
* [Configuration](#configuration)
* [Reloading the config](#reloading-the-config)
* [Entrypoint behavior](#entrypoint-behavior)
* [Example: HA HAProxy on macvlan](#example-ha-haproxy-on-macvlan)
* [Optional: realtime scheduling](#optional-realtime-scheduling)
* [Building](#building)

## Usage

The image does not ship a config file. Mount a directory containing `keepalived.conf` at `/etc/keepalived`:

```bash
docker run -d \
  --name keepalived \
  --cap-add NET_ADMIN \
  --cap-add NET_RAW \
  -v "${PWD}/keepalived:/etc/keepalived:ro" \
  mbentley/keepalived
```

Mount the directory rather than the single file. Most editors save by writing a new file and renaming it over the old one, and a single-file bind mount stays pinned to the old file, so the container wouldn't see your edits. The directory is also a convenient place for any track/notify scripts.

## Required capabilities

| Capability  | Why                                                                     |
| ----------- | ----------------------------------------------------------------------- |
| `NET_ADMIN` | Add/remove the virtual IP on the interface                              |
| `NET_RAW`   | Raw/packet sockets for VRRP adverts and gratuitous ARP on VIP takeover |

`NET_RAW` is in Docker's default capability set, so only `NET_ADMIN` is strictly required with Docker. It's listed explicitly for runtimes or configurations that drop it.

Without these, keepalived will start but log permission errors when it tries to open the VRRP socket or add the address.

## Configuration

The config must be at `/etc/keepalived/keepalived.conf`; the entrypoint checks that path and won't start without it. To keep your config somewhere else on the host, change the left side of the mount, e.g. `-v /srv/ha/keepalived:/etc/keepalived:ro`.

A minimal config for testing:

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
    # max 8 characters; see the startup check below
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

Notes:

* `authentication` is optional. `auth_type PASS` sends the password in cleartext, so it only protects against accidentally mixing up two VRRP clusters, not against an attacker. If you use it, both nodes must match.
* Don't use `vrrp_strict` unless you know you need it. It enforces strict RFC compliance: it rejects `authentication` (which stops the container at startup) and adds firewall rules inside the container that block traffic to the VIP other than VRRP.

## Reloading the config

keepalived reloads its config on `SIGHUP`. A reload skips the entrypoint's startup check, so validate first:

```bash
docker exec keepalived keepalived --config-test && docker kill -s HUP keepalived
```

## Entrypoint behavior

`CMD` holds the full keepalived command:

```bash
keepalived --dont-fork --log-console --no-syslog -f /etc/keepalived/keepalived.conf
```

To change arguments, override the whole command rather than appending to it. Keep the config at `/etc/keepalived/keepalived.conf`:

```bash
docker run ... mbentley/keepalived \
  keepalived --dont-fork --log-console --no-syslog --log-detail -f /etc/keepalived/keepalived.conf
```

When the command is `keepalived` (or a path ending in `/keepalived`, such as `/usr/sbin/keepalived`), the entrypoint runs a startup check before starting:

1. Exits with an error if `/etc/keepalived/keepalived.conf` doesn't exist (keepalived on its own exits silently with no config)
2. Runs the same command with `--config-test` added; the container exits if the check fails

The check treats **warnings as errors**. Things keepalived would normally just log and work around will stop the container instead, for example:

| Log message                                       | Cause                                             |
| ------------------------------------------------- | ------------------------------------------------- |
| `Truncating auth_pass to 8 characters`            | `auth_pass` is longer than 8 characters           |
| `Disabling track script ... not found/accessible` | A `vrrp_script` path doesn't exist in this image   |
| `unknown state 'X', defaulting to BACKUP`         | Typo in `state` (must be `MASTER` or `BACKUP`)    |

This is deliberate. A config that "mostly works" is how you end up with two masters or a VIP that never moves. If the container keeps restarting, run `docker logs keepalived` and fix whatever is printed just before it exits.

Any other command (for example, `sh` for debugging) is run as-is without checks:

```bash
docker run -it --rm mbentley/keepalived sh
```

## Example: HA HAProxy on macvlan

keepalived and HAProxy need to share a network namespace: keepalived puts the VIP on the interface and HAProxy serves traffic on it. Rather than having one of them own the namespace, a tiny pause container owns it (the same pattern Kubernetes uses for pods), and both join it with `network_mode: service:netns`.

The reason: when the container that owns a namespace is restarted or recreated, every container that joined it loses its network entirely (only `lo` is left) until it is recreated as well. The pause image does nothing but sleep and never changes, so update tooling never recreates it. keepalived and HAProxy can then each be updated or restarted on their own.
Each node gets its own macvlan IP; the VIP floats between them.

| Node | Container IP   | Priority |
| ---- | -------------- | -------- |
| A    | `192.168.1.11` | 150      |
| B    | `192.168.1.12` | 100      |
| VIP  | `192.168.1.10` | n/a      |

`compose.yaml` (node A):

```yaml
services:
  # owns the network namespace so keepalived/haproxy can be recreated independently
  netns:
    image: mbentley/pause
    networks:
      lan:
        ipv4_address: 192.168.1.11
    restart: unless-stopped

  keepalived:
    image: mbentley/keepalived
    network_mode: service:netns
    cap_add:
      - NET_ADMIN
      - NET_RAW
    volumes:
      - ./keepalived:/etc/keepalived:ro
    restart: unless-stopped

  haproxy:
    image: haproxy:3.2
    network_mode: service:netns
    volumes:
      - ./haproxy:/usr/local/etc/haproxy:ro
    restart: unless-stopped

networks:
  lan:
    external: true
```

`keepalived/keepalived.conf` (node A; on node B, set `priority 100` and swap `unicast_src_ip` / `unicast_peer`):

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

Relevant `haproxy/haproxy.cfg` bits:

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

* If HAProxy is down, `chk_haproxy` fails and keepalived releases the VIP so the other node takes over.
* If keepalived is killed hard (`docker kill`, OOM), it can't remove the VIP, and because the namespace outlives it, the VIP stays on this node while the other node takes over (both have it). keepalived removes the leftover VIP as soon as it starts again, which `restart: unless-stopped` does within seconds. A normal `docker stop` or recreate removes the VIP cleanly.
* Changing the `netns` service's config (e.g. its IP) makes Compose recreate it, and `keepalived`/`haproxy` with it. That's expected; just don't put anything in it that changes often.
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
