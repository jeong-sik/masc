# Keeper egress policy

The operator runbook for `network_mode = "policy"`.

Docker and microVM guests default to `none`, which disables external networking.
`inherit` uses the runtime's network. On Apple Container and Firecracker,
`policy` gives the guest one route to the outside, through its Keeper's
authenticated CONNECT proxy. The proxy checks each requested host and port
against the Keeper's allowlist. On Apple Container the guest can also reach
some services of the host itself without the proxy; see
[what the guest reaches on the host](#what-an-apple-guest-reaches-on-the-host).

## Availability

| Backend | Policy lane |
|---|---|
| `microvm` + `apple_container` | Available |
| `microvm` + `firecracker` | Available over vsock. Only `inherit` needs a [dedicated TAP](../guides/FIRECRACKER.md#네트워크를-쓰는-경우). |
| `microvm` + `microsandbox` | Refused — msb's network profiles are unmeasured, and msb does not boot under masc today |
| `microvm` + `nerdctl_kata` | Refused — a Kata guest's egress boundary is unmeasured |
| `docker` | Refused — the Docker egress boundary is unmeasured |
| `remote_ssh` | Refused — an endpoint's network is its own host's policy |

The dashboard and terminal read `policy_backends` from the server's
`keeper.network_mode` schema. Use the clients and server from the same revision.
When the runtime is unset, the editors check the server's default. It is
Apple Container on macOS. Select Firecracker explicitly on Linux.
The Docker and SSH profiles reject `policy` when MASC reads the declaration.
A saved microVM declaration can still name a backend without a policy
transport. In that case MASC opens no proxy and refuses to boot the guest.
It never switches to `inherit`.

For `remote_ssh`, set egress rules on the endpoint. See
[Choose a Keeper sandbox](../KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox)
for the execution and isolation boundaries.

## 1. Declare what the keeper may reach

In the Keeper's settings on the dashboard, under **접속을 허용한 주소**, which
stands there once its network is **허용한 주소만**, or in the effective
`<base>/.masc/config/runtime.toml`:

```toml
[egress.keepers.rondo]
allow = [
  "github.com",
  "api.github.com",
  "*.githubusercontent.com",
]
```

One table per keeper, keyed by the keeper's name. `allow` is required: a
table without it fails the load rather than being read as an empty list,
because the two spellings of "reaches nothing" should not both be silent.

**A rule is parsed when the file is read, not when a request arrives.** An
entry the matcher and a resolver could read differently fails the load and
names the byte:

```
egress.keepers.rondo.allow: "evil\x00.example.com" is not a host this lane
will match: byte \x00 at offset 4 is not allowed in a host
```

That is the whole reason the check lives here. An allowlist with a hole in
it is worse than no allowlist, because it reads as protection.

### What a rule admits

A rule is a host and the port it may be reached on. An unqualified rule
means port 443, so an allowlist of ordinary web hosts needs no `:443` after
each entry; a service on another port says so.

| Rule | Admits | Refuses |
|---|---|---|
| `github.com` | `github.com:443`, `GitHub.COM:443`, `github.com.:443` | `api.github.com`, `github.com:80` |
| `*.github.com` | `api.github.com:443`, `a.b.github.com:443` | `github.com:443`, `notgithub.com:443` |
| `registry.internal:8443` | that host on 8443 | the same host on 443 |
| `140.82.121.6` | that address on 443 | any name |

A host may be named twice to permit two ports:

```toml
allow = ["registry.internal", "registry.internal:8443"]
```

A host the allowlist names, reached on a port it does not, is reported as
that and not as an unlisted host, and the refusal says which ports would
have worked:

```
registry.internal is allowed on 8443, not on port 443
```

The two are different mistakes fixed in different places, and reporting the
first as the second sends an operator looking for a rule they already
wrote.

A wildcard is strictly below its apex, and matching is on parsed labels, so
`notgithub.com` cannot ride `*.github.com` the way a string-suffix check
would let it. A name rule never admits an address: an allowlist of
`github.com` is not permission to open a socket to github's IP, so an
address a keeper must reach is listed as itself.

A keeper with no `[egress.keepers.<name>]` table has an empty allowlist, and
an empty allowlist admits nothing. Omitting the table is not permission.

## 2. Put the keeper in the lane

Set these keys under `[keeper]` in `<base>/.masc/config/keepers/<name>.toml`.
Use `apple_container` on macOS or `firecracker` on Linux/KVM. The selected
backend must have a promoted build of the Keeper's `sandbox_image`.

```toml
sandbox_profile = "microvm"
microvm_backend = "apple_container"
network_mode = "policy"
```

The proxy starts with the Keeper. If you edit the file while the Keeper is
running, pause and restart the Keeper to start its listener. A policy guest
cannot start without its proxy.

`network_mode` is the keeper's declaration; `[egress.keepers.<name>]` is the
operator's answer to it. They are apart for the same reason
`sandbox_profile = "remote_ssh"` sits apart from `[exec.ssh.endpoints.*]`:
a keeper names a lane, and what that lane permits is not the keeper's to
say.

## 3. What the guest sees

### Firecracker

MASC starts the guest with only loopback, without a virtual network card,
TAP or guest DNS server. The shim relays connections from `127.0.0.1:1022` over vsock
to the Keeper's private Unix socket on the host. The proxy resolves names
after authentication and the allowlist check. When the listener changes,
the next turn boots a new guest on the same work disk.

### Apple Container

MASC starts the guest with two network flags.

- `--network <keeper-specific-name>` — a host-only network owned by one
  Keeper, not a network shared by the fleet. For example, Keeper `probe` uses
  `masc-egress-policy-probe`. `Keeper_sandbox_microvm.policy_network_name`
  supplies the same stable name to network creation, listing and inspection.
  Already-valid lowercase names keep that spelling; names that need bounding
  or owner disambiguation use a trimmed Keeper segment plus a 128-bit digest
  of the original name, always within Apple's 63-byte and alphanumeric-edge
  rules. Separate networks prevent one guest from reaching another Keeper's
  proxy and using its allowlist. Measured on container 1.3.1: a guest on an
  internal network cannot reach `1.1.1.1:443` or a public address by raw TCP,
  and can reach a listener on its own network's host gateway.
- `--no-dns` — no resolver in the guest, on purpose. The proxy speaks
  CONNECT, so the guest hands it a name and the proxy resolves that same
  name, after the allowlist has judged it. One resolver, downstream of the
  matcher.

MASC reads the gateway from the Keeper's network at boot and uses it as the
proxy address.

#### What an Apple guest reaches on the host

The allowlist does not cover the host itself. Measured on container 1.6.1
from a guest on a host-only network, by raw TCP to the gateway address:

| Host service listens on | From the guest |
|---|---|
| `127.0.0.1` only, as the MASC server does by default | Not reached |
| All interfaces (`0.0.0.0` or `*`), such as the macOS AirPlay receiver on port 5000 | Reached, without the proxy or its log |

`inherit` gave the same two answers. Before using `policy` or `inherit`, list
what the host offers with `lsof -nP -iTCP -sTCP:LISTEN`, and bind what a
Keeper must not reach to `127.0.0.1`. `none` has no route to the host, and
neither has a Firecracker `policy` guest, which has no network card.

### Proxy clients on both backends

Commands receive `http_proxy`, `https_proxy`, `HTTP_PROXY` and `HTTPS_PROXY`.
The URLs contain proxy credentials. Keep them out of logs and support reports.
MASC leaves `NO_PROXY` unset. A client that ignores the proxy has no direct
route to an external address.

For a failed CONNECT, check the proxy's HTTP response. A `407` indicates
missing or invalid authentication. A `403` indicates a rejected request or
destination. A `502` means the proxy failed to reach an admitted destination.

## 4. Reading what a keeper reached

Every request through the proxy produces one event, admitted or refused,
recorded when the request is judged rather than when the tunnel closes.

```
admitted api.github.com:443
refused: evil.com is not in this keeper's allowlist
refused: destination is not a host this lane will resolve: byte \x00 at offset 17 is not allowed in a host
upstream api.github.com:443 failed: Connection refused
```

`refused` and `upstream ... failed` are different facts and stay apart. A
refusal is the allowlist saying no; an upstream failure means the allowlist
said yes and the network did not cooperate. Reading one as the other is how
a policy problem gets chased as an outage.

A keeper's own account of where it went is not evidence. These events are.

## Limits worth stating

- **CONNECT only.** A proxy that also spoke plain HTTP would have to parse a
  body to say honestly what it forwarded; this one records an authority,
  which is the whole of what it can truthfully claim to know. The port is not
  fixed, but it is permitted per rule rather than left open, so the lane
  never becomes a generic tunnel by omission.
- **The proxy sees the name, not the payload.** TLS is tunnelled, not
  terminated. What a keeper sent to an allowed host is not recorded here.
- **The allowlist is read per request, so an edit applies to the next
  connection.** No restart, no reload command. The sibling SSH lane already
  re-reads its endpoint registry on every dispatch, and one `runtime.toml`
  behaving two ways would be worse than the cost of a parse.

  It is read per request rather than per connection because a tunnel
  outliving the policy that opened it is the one thing worse than a slow
  reload: the rules that admit a CONNECT are the rules in force when it is
  admitted, and that tunnel then runs to completion under them. Removing a
  host stops the next connection, not one already open.

  **A read that fails keeps the last rules that parsed**, and logs. That is
  fail-closed-to-previous, not fail-open: a typo in `runtime.toml` leaves the
  keeper with the reach you last successfully granted rather than widening
  it. Watch for this line, because the file and the enforced policy have
  diverged until it stops:

  ```
  egress allowlist unreadable, serving the last rules that parsed: <detail>
  ```

  **The first read is different.** There is no previous set to fall back to,
  so the lane is refused rather than served an empty allowlist that would
  read as a deliberate "reaches nothing":

  ```
  egress proxy not started keeper=<name>: <detail> (the lane stays closed)
  ```

- **Every request logs which allowlist judged it.** Each line carries a
  short hash of the rules in force at that moment:

  ```
  egress keeper=<name> rules=a1b2c3d4 admitted github.com:443
  egress keeper=<name> rules=a1b2c3d4 refused evil.com:443 (no rule)
  ```

  The rules are read per request, so `rules=` is what tells one policy from
  the next. Two lines with the same value were judged by the same allowlist;
  where it changes is where an edit took effect. Order and duplicates in the
  file do not move it -- the same rules written differently are the same
  policy -- and `rules=-` means nothing was judged, which is an accept that
  failed or a client that sent no request.

  **A `-stale` suffix means the file could not be read** and the keeper is
  running on the last rules that parsed:

  ```
  egress keeper=<name> rules=a1b2c3d4-stale admitted github.com:443
  ```

  Those rules are real -- they are the reach you last successfully granted --
  but they are not what the file says now. Without the suffix this line would
  be indistinguishable from a healthy one, because a stale set hashes to an
  ordinary generation, and the "where `rules=` changes is where the edit
  landed" reading would then give the opposite answer in exactly the case
  worth catching. Fix the file; the next request picks it up.

  To answer "when did this keeper gain that reach", grep the keeper's egress
  lines and look for where `rules=` changes:

  ```
  rg 'egress keeper=<name>' <log> | rg -o 'rules=[a-f0-9]{8}' | uniq -c
  ```

  That pattern matches the generation whether or not `-stale` follows it, so
  it answers "which policy" on its own. To find where a keeper was running
  on an unreadable file, grep the suffix instead:

  ```
  rg 'egress keeper=<name> rules=[a-f0-9]{8}-stale' <log> | head
  ```

- **This is not a complete security boundary.** Neither is any of the
  sandbox profiles. It bounds reach and records it; it does not make an
  unattended agent safe.
