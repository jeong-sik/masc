# Keeper egress policy

The operator runbook for `network_mode = "policy"`.

On Docker and supported microVM backends, `none` disables external networking
and `inherit` uses the runtime's network. On Apple Container, `policy` routes
guest egress through a MASC proxy that checks each destination against the
Keeper's allowlist.

The lane is fail-closed at the network, not at an environment variable. A
subprocess that opens its own socket does not get out, because the guest is
on a host-only network with no route except the proxy.

## Availability

| Backend | Policy lane |
|---|---|
| `microvm` + `apple_container` | Available |
| `microvm` + `firecracker` | Refused. A dedicated TAP has no proxy-only route. See [Firecracker networking](../guides/FIRECRACKER.md#네트워크를-쓰는-경우). |
| `microvm` + `microsandbox` | Refused — msb's network profiles are unmeasured, and msb does not boot under masc today |
| `microvm` + `nerdctl_kata` | Refused — a Kata guest's egress boundary is unmeasured |
| `docker` | Refused — the Docker egress boundary is unmeasured |
| `remote_ssh` | Refused — an endpoint's network is its own host's policy |

Each refusal names what has to be measured before it can be lifted. A mode
that is policy on one backend and advice on another is worse than one that
says no, so none of them fall back to `inherit`.

For `remote_ssh`, set egress rules on the endpoint. See
[Choose a Keeper sandbox](../KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox)
for the execution and isolation boundaries.

## 1. Declare what the keeper may reach

In the Keeper's settings on the dashboard, under **접속을 허용한 주소**, which
stands there once its network is **허용 목록만**, or in the effective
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

In `<base>/.masc/config/keepers/<name>.toml`:

```toml
sandbox_profile = "microvm"
microvm_backend = "apple_container"
network_mode = "policy"
```

The proxy starts when the keeper is turned on. A keeper that was already
running when its mode became `policy` has none, and its guest is refused
(`microvm_policy_proxy_unknown`) until the keeper is turned off and on once.

`network_mode` is the keeper's declaration; `[egress.keepers.<name>]` is the
operator's answer to it. They are apart for the same reason
`sandbox_profile = "remote_ssh"` sits apart from `[exec.ssh.endpoints.*]`:
a keeper names a lane, and what that lane permits is not the keeper's to
say.

## 3. What the guest sees

Two flags, and both are the policy rather than a default:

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

The guest is told where the proxy is through four environment variables set
on its boot — `http_proxy`, `https_proxy`, and both upper-case spellings.
All four, because the common clients do not agree on which they read: curl
and wget take the lower-case names, many Go and Java clients take the
upper-case ones, and `gh` inherits whichever its libc build honours. Setting
one and not the other is how a keeper reaches the proxy for `git` and
silently finds no route for `gh`.

The value is an address, not a name, because the guest has no resolver. The
address is the policy network's own gateway, read from the network at boot:
container assigns the subnet, so a fixed address would be right only until a
host had a network on that one already.

`NO_PROXY` is deliberately absent. An exception list there would be a second
allowlist, one the proxy never sees and cannot record.

This is convenience, not enforcement. A client that ignores these finds no
route rather than a way around — the enforcement point is the host-only
network, not this list. A guest that is never handed them is merely stuck,
so a boot that does not know the proxy's address is refused rather than
started.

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
