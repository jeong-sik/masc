# Runtime alerts: what only a person can clear

The server keeps one list of runtime blocks that wait for a person
([RFC](../rfc/RFC-a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told.md)).
The list holds these kinds of alert.

- `account_needs_person`: the provider refused the account's credential,
  refused even the smallest request, there is no key for the account (the
  settings declare none, or the one they declare cannot be read), or MASC cannot
  use the `config.toml` of its Codex home. It clears when the key and the home
  are repaired and no refusal holds, or when no runtime uses the account any
  more. The server reads a key file and a Codex home again when it starts and
  when `runtime.toml` is saved. A refusal holds until a call on the account gets
  an answer after it. A refused credential also clears when an operator signs in
  to that account again and the client confirms it.
- `no_callable_candidate`: every candidate that an operator Keeper's walk on
  an assignment may call, spare candidates included, rests until a time its
  provider stated. It clears when a candidate can be called again or when the
  Keepers move to another assignment.
- `verifier_lane_blocked`: every slot on the verification lane
  (`verifier_exact`) is blocked — either every configured slot was rejected at
  admission, every admitted slot rests on a stated wait or quota window or uses
  an account that needs a person, or a verification run failed across every
  admitted slot without a verdict (for example, when a model does not take tools
  or an official client needs an update). It clears when a slot becomes callable
  again, when an observed block clears on a verdict, account sign-in or
  `runtime.toml` save, or when the lane has no configured slots.
- `outside_mac_login`: official clients that keep their sign-in in the
  keychain, such as Claude Code, report that they are not signed in, and no
  open Mac login holds the server. macOS ties a process to the login it was
  started in. A server that keeps running while you log out of the Mac and in
  again cannot read the keychain. This one alert takes the place of an
  `account_needs_person` for each of those accounts. Open a new terminal on
  the Mac's own screen and restart MASC there: a server started over ssh is
  outside the login too. Sign in again only to an account that is
  still refused after that. Codex keeps its sign-in in a file, so its refusal
  stays an `account_needs_person`. While this alert is open, another account
  that is refused joins `runtime_ids` and one that recovers leaves it, with no
  notice of its own.

The server computes the list from what it holds in memory and does not store
it. After a restart, refusals and rests learned before are unknown until the
server sees them again. The list does not report them as cleared.

## Where the list is shown

| Where | What it shows | What it needs |
|---|---|---|
| The server's desktop | A notice when an alert appears or clears. At start, a notice for each alert that already holds. A click opens the dashboard screen that shows the account, the assignment or the lane. A server outside the Mac's login may not be able to post `outside_mac_login` here; the dashboard shows it. | macOS with `terminal-notifier` on the server's `PATH`, or `osascript`, whose notices take no click |
| Dashboard | **Runtime** rows in the top bar's notifications, and a browser notification when the browser allows it | An Admin session |
| A watcher you run | `GET /api/v1/runtime/alerts` | An Admin session |

## The list

```json
{
  "instance_id": "…",
  "alerts": [
    {
      "kind": "account_needs_person",
      "scope_id": "…",
      "runtime_ids": ["…"],
      "cause": "credential_rejected"
    },
    {
      "kind": "no_callable_candidate",
      "assignment_id": "…",
      "release_at": 1797000000.0,
      "release_runtime_id": "…",
      "keepers": ["…"]
    },
    {
      "kind": "verifier_lane_blocked",
      "lane_id": "verifier_exact",
      "slot_ids": ["…"],
      "release_at": null,
      "release_runtime_id": null
    },
    {
      "kind": "outside_mac_login",
      "runtime_ids": ["…"]
    }
  ]
}
```

- `cause` is `credential_rejected`, `every_request_refused`, `key_unreadable`
  or `home_unusable`.
- `runtime_ids` names the runtimes that use the account, as `runtime.toml`
  names them. `scope_id` is an opaque id.
- `lane_id` names the verification lane (`verifier_exact`) and `slot_ids` lists
  the slot runtime ids on that lane (the admitted slots, or the rejected slots
  when none was admitted).
- `release_at` is Unix seconds: the earliest release a provider stated.
  `release_runtime_id` names the candidate that releases then. On
  `verifier_lane_blocked`, both fields are `null` when no slot has a stated
  release time (for example, when slots were rejected at admission, an account
  needs a person, or a run failed across all slots).
- An alert is named by its subject: `scope_id`, `assignment_id` or `lane_id`.
  When the cause, the release, the Keepers or the slots change, it is still the
  same alert. A list holds `outside_mac_login` at most once.
- `instance_id` names the server process and workspace that answered. A new
  value means the server restarted or the workspace changed. Treat that list
  as new and report what it holds once.
- The server answers `503` when its authorization records have stopped. It
  then cannot tell which running Keepers belong to the operator, and that
  lasts until a restart reads the records again. Keep the last list you read.

## Watching an unattended install

A host with no desktop and no open dashboard still needs someone told. Run a
watcher on the server's host on a schedule. It reads the list with the local
operator's session ([Sign in](sign-in.md)) and prints what appeared or cleared
since its last run. Send its output to whatever pages the person on call.

The watcher exits with an error when it cannot read the list, so your
scheduler reports a failed run, and the last list stands. That covers an
expired session, a server that does not answer within 30 seconds and a
`503`. The watcher prints the server's reason with the status.

```sh
#!/bin/sh
# Prints the runtime alerts that appeared or cleared since the last run.
set -eu
MASC=${MASC:-http://127.0.0.1:8935}
BASE=${BASE:?set BASE to the workspace the server runs}
SEEN=${SEEN:-${XDG_STATE_HOME:-$HOME/.local/state}/masc-runtime-alerts.json}

session=$(cat "$BASE/.masc/auth/local-operator.session")
mkdir -p "$(dirname "$SEEN")"
# The list is read into a file beside SEEN, and the last step renames it over
# SEEN: a run cut short leaves the last list whole.
body=$(mktemp "$SEEN.XXXXXX")
trap 'rm -f "$body"' EXIT
trap 'exit 1' HUP INT TERM
# curl reads the session from its standard input: on its command line any
# user of the host could read it with ps.
code=$(printf 'header = "Cookie: __Host-masc_session=%s"\n' "$session" |
  curl -sS --max-time 30 -K - -o "$body" -w '%{http_code}' \
    "$MASC/api/v1/runtime/alerts")
if [ "$code" != 200 ]; then
  reason=$(jq -r '.error // empty' "$body" 2>/dev/null || true)
  echo "runtime alerts: the server answered $code${reason:+: $reason}" >&2
  exit 1
fi

[ -f "$SEEN" ] || echo '{"instance_id": null, "alerts": []}' > "$SEEN"
# jq reads both lists from their files: on its command line any user of the
# host could read them with ps.
jq -nr --slurpfile seen "$SEEN" --slurpfile read "$body" '
  def key: if .kind == "account_needs_person"
           then "account:" + .scope_id
           elif .kind == "verifier_lane_blocked"
           then "verifier_lane:" + .lane_id
           elif .kind == "outside_mac_login" then "mac_login"
           elif .kind == "no_callable_candidate"
           then "assignment:" + .assignment_id
           else "unknown:" + (.kind // "none") end;
  def line: if .kind == "account_needs_person"
            then "account \(.runtime_ids | join(", ")): \(.cause)"
            elif .kind == "verifier_lane_blocked"
            then "verifier lane \(.lane_id) (\(.slot_ids | join(", "))): every slot is blocked"
                 + (if .release_runtime_id != null and .release_at != null
                    then "; \(.release_runtime_id) back at \(.release_at | floor | todateiso8601)"
                    else "" end)
            elif .kind == "outside_mac_login"
            then "restart MASC from a new terminal on the Mac itself: it cannot read the sign-ins of \(.runtime_ids | join(", "))"
            elif .kind == "no_callable_candidate"
            then "assignment \(.assignment_id): no candidate for \(.keepers | join(", "))"
            else "\(.kind // "unknown"): \(tojson)" end;
  $seen[0] as $before | $read[0] as $after |
  if $before.instance_id != $after.instance_id then
    $after.alerts[] | "open: " + line
  else
    [$before.alerts[] | key] as $old | [$after.alerts[] | key] as $new
    | ($after.alerts[] | select((key | IN($old[])) | not) | "raised: " + line),
      ($before.alerts[] | select((key | IN($new[])) | not) | "cleared: " + line)
  end'
mv "$body" "$SEEN"
```

- The local operator's session lasts seven days. Renew it on the same
  schedule, for example once a day, with `masc login --base-path "$BASE"`.
- An alert that appears and clears between two runs is not seen. Run the
  watcher more often to make that window smaller.
