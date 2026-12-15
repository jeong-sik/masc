# Runtime alerts: what only a person can clear

The server keeps one list of runtime blocks that wait for a person
([RFC](../rfc/RFC-a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told.md)).
The list holds two kinds of alert.

- `account_needs_person`: the provider refused the account's credential,
  refused even the smallest request, or the account's configured key cannot
  be read. It clears when a call on the account is answered after the
  refusal, or when the key can be read again.
- `no_callable_candidate`: every candidate that an operator Keeper's walk on
  an assignment may call, spare candidates included, rests until a time its
  provider stated. It clears when a candidate can be called again or when the
  Keepers move to another assignment.

The server computes the list from what it holds in memory and does not store
it. After a restart, refusals and rests learned before are unknown until the
server sees them again. The list does not report them as cleared.

## Where the list is shown

| Where | What it shows | What it needs |
|---|---|---|
| The server's desktop | A notice when an alert appears or clears. At start, one notice for the alerts that already hold. | macOS with `terminal-notifier` or `osascript` on the server's `PATH` |
| Dashboard | **Runtime** rows in the top bar's notifications, and a browser notification when the browser allows it | An Admin session |
| A watcher you run | `GET /api/v1/runtime/alerts` | An Admin session |

## The list

```json
{
  "instance_id": "…",
  "alerts": [
    { "kind": "account_needs_person", "scope_id": "…", "cause": "credential_rejected" },
    {
      "kind": "no_callable_candidate",
      "assignment_id": "…",
      "release_at": 1797000000.0,
      "release_runtime_id": "…",
      "keepers": ["…"]
    }
  ]
}
```

- `cause` is `credential_rejected`, `every_request_refused` or `key_unreadable`.
- `release_at` is Unix seconds: the earliest release a provider stated.
  `release_runtime_id` names the candidate that releases then.
- An alert is named by its subject: `scope_id` or `assignment_id`. When the
  cause, the release or the Keepers change, it is still the same alert.
- `instance_id` names the server process and workspace that answered. A new
  value means the server restarted or the workspace changed. Treat that list
  as new and report what it holds once.
- The server answers `503` when it cannot tell which running Keepers belong
  to the operator. Keep the last list you read.

## Watching an unattended install

A host with no desktop and no open dashboard still needs someone told. Run a
watcher on the server's host on a schedule. It reads the list with the local
operator's session ([Sign in](sign-in.md)) and prints what appeared or cleared
since its last run. Send its output to whatever pages the person on call.

```sh
#!/bin/sh
# Prints the runtime alerts that appeared or cleared since the last run.
set -eu
MASC=${MASC:-http://127.0.0.1:8935}
BASE=${BASE:?set BASE to the workspace the server runs}
SEEN=${SEEN:-${XDG_STATE_HOME:-$HOME/.local/state}/masc-runtime-alerts.json}

# A failed read keeps the last list and reports nothing.
now=$(curl -fsS \
  -H "Cookie: __Host-masc_session=$(cat "$BASE/.masc/auth/local-operator.session")" \
  "$MASC/api/v1/runtime/alerts") || exit 0

mkdir -p "$(dirname "$SEEN")"
[ -f "$SEEN" ] || echo '{"instance_id": null, "alerts": []}' > "$SEEN"
jq -nr --argjson before "$(cat "$SEEN")" --argjson after "$now" '
  def key: if .kind == "account_needs_person"
           then "account:" + .scope_id else "assignment:" + .assignment_id end;
  def line: if .kind == "account_needs_person"
            then "account \(.scope_id): \(.cause)"
            else "assignment \(.assignment_id): no candidate for \(.keepers | join(", "))" end;
  if $before.instance_id != $after.instance_id then
    $after.alerts[] | "open: " + line
  else
    [$before.alerts[] | key] as $old | [$after.alerts[] | key] as $new
    | ($after.alerts[] | select((key | IN($old[])) | not) | "raised: " + line),
      ($before.alerts[] | select((key | IN($new[])) | not) | "cleared: " + line)
  end'
printf '%s\n' "$now" > "$SEEN"
```

- The local operator's session lasts seven days. Renew it on the same
  schedule, for example once a day, with `masc login --base-path "$BASE"`.
- An alert that appears and clears between two runs is not seen. Run the
  watcher more often to make that window smaller.
