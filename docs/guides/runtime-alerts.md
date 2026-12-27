# Runtime alerts: what only a person can clear

The server keeps one list of runtime blocks that wait for a person. The list
holds four kinds of alert.

- `account_needs_person`: MASC cannot use an account until a person does
  something about it. `cause` says why:
  - `credential_rejected`: the service refused the account's credential.
  - `payment_refused`: the service refused to serve the account until it is
    paid for, and stated no time it will serve it again. It answered HTTP 402,
    or its official client said that the plan ended or a payment is due. Claude
    Code answers the same when an organization has turned off subscription
    sign-in; its administrator has to turn it on.
  - `every_request_refused`: the service refused even the smallest request and
    gave no reason a program can read. Anthropic's API can answer this way when
    the credit balance is too low or a spend limit is reached.
  - `key_unreadable`: there is no key for the account. The settings declare
    none, or the one they declare cannot be read.
  - `home_unusable`: MASC cannot use the `config.toml` of the account's Codex
    home.

  A refusal holds until a call on the account gets an answer after it. A
  payment refusal also clears when the service states a time it will serve the
  account again, and a refused credential when an operator signs in to that
  account again and the client confirms it. The server reads a key file and a
  Codex home again when it starts and when `runtime.toml` is saved. The alert
  also clears when nothing calls the account any more.
- `no_callable_candidate`: every step of the order that operator Keepers use,
  the steps of the spare order included, rests until a time its service
  stated. It clears when one of them can be called again or when the Keepers
  move to another order.
- `verifier_lane_blocked`: nothing can check finished work. The job that does
  (`verifier_exact`) has no account that can do it, for example because the ones
  it calls are off. Or every step of it rests, has used up its limit or waits
  for a person at its account, or the last check found none that could answer.
  A job that is turned off raises no alert. Neither does a server that could
  not load its model settings, or could not set up its internal jobs from
  them: the server's log says why.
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
  that is refused joins `accounts` and one that recovers leaves it, with no
  notice of its own.

A spent limit raises no `account_needs_person` when the service states no end
for it: it opens again by itself.

A turn whose every step failed, the steps of the spare order included, raises
no alert of its own. A network failure, a rate limit or a timeout passes by
itself. Two refusals do not, and a Keeper's turn that meets them does not add
them to this list:

- The service refuses the account with HTTP 403 and gives no reason a program
  can read.
- The service does not have the model any more (HTTP 404).

The failed turn says what the service answered. MASC counts neither failures
nor minutes toward an alert.

The server computes the list from what it holds in memory and does not store
it. After a restart, refusals and rests learned before are unknown until the
server sees them again. The list does not report them as cleared.

One stop cannot be in the list. When the server cannot trust its authorization
records any more, as after another program wrote to them, it refuses everyone,
and this list with them. The server's desktop then gets one notice, the server
log one error with the reason, and a watcher a `503`. Restart the server. If it
does not start, run `masc auth status`
([Signing in](sign-in.md#when-the-accounts-keep-the-server-from-starting)).

## Where the list is shown

| Where | What it shows | What it needs |
|---|---|---|
| The server's desktop | A notice when an alert appears or clears. At start, a notice for each alert that already holds. A click opens the Models screen. A server outside the Mac's login may not be able to post `outside_mac_login` here; the dashboard shows it. | macOS with `terminal-notifier` on the server's `PATH`, or `osascript`, whose notices take no click |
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
      "accounts": ["…"],
      "runtime_ids": ["…"],
      "cause": "credential_rejected"
    },
    {
      "kind": "no_callable_candidate",
      "assignment_id": "…",
      "release_at": 1797000000.0,
      "release_runtime_id": "…",
      "release_model": "…",
      "keepers": ["…"]
    },
    {
      "kind": "verifier_lane_blocked",
      "lane_id": "verifier_exact",
      "slot_ids": ["…"],
      "models": ["…"],
      "release_at": null,
      "release_runtime_id": null,
      "release_model": null
    },
    {
      "kind": "outside_mac_login",
      "accounts": ["…"],
      "runtime_ids": ["…"]
    }
  ]
}
```

- `cause` is one of the five listed above under `account_needs_person`.
- Names are for people, and two accounts can share one. Tell alerts, accounts
  and models apart by their ids.
- `accounts` are the names of the accounts as the **Models** screen shows them.
  There are several when more than one uses the same key or login. `scope_id`
  is an opaque id.
- A runtime id names an account and what a step asks of it:
  `<account>.<model>`, followed by the effort and the other values of the step.
  `runtime_ids` lists the ones that call the account, and `slot_ids` the ones of
  the job.
- `models` are the models of the job, each with the name of its account:
  `gpt-6.2-sol (Codex A)`. Two efforts of one model are one name. `slot_ids`
  and `models` are empty when the job has no account to call.
- `assignment_id` is the name of the order.
- `release_at` is Unix seconds: the earliest release a service stated.
  `release_runtime_id` is what can be called again then, and `release_model` is
  its model with the name of its account. All three are `null` for a
  job that no stated time brings back.
- An alert is named by its subject: `scope_id`, `assignment_id` or `lane_id`.
  When the cause, the release, the Keepers or the steps change, it is still the same
  alert. A list holds `outside_mac_login` at most once.
- `instance_id` names the server process and workspace that answered. A new
  value means the server restarted or the workspace changed. Treat that list
  as new and report what it holds once.
- The server answers `503` when its authorization records have stopped. It
  then cannot tell which running Keepers belong to the operator, and that
  lasts until a restart reads the records again. It also answers `503` while a
  save of the model settings is being written. Keep the last list you read.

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
  def key: if .kind == "account_needs_person" then "account:" + .scope_id
           elif .kind == "no_callable_candidate" then "order:" + .assignment_id
           elif .kind == "verifier_lane_blocked" then "job:" + .lane_id
           elif .kind == "outside_mac_login" then "mac_login"
           else "unknown:" + (.kind // "none") end;
  def line: if .kind == "account_needs_person"
            then "account \(.accounts | join(", ")): \(.cause)"
            elif .kind == "no_callable_candidate"
            then "order \(.assignment_id): nobody can answer \(.keepers | join(", "))"
            elif .kind == "verifier_lane_blocked"
            then "job \(.lane_id): nobody can do it"
            elif .kind == "outside_mac_login"
            then "restart MASC from a new terminal on the Mac itself: it cannot read the sign-ins of \(.accounts | join(", "))"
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

- The local operator's session lasts seven days. Run
  `masc login --base-path "$BASE"` before each run of the watcher. It keeps
  the session while it works and signs in again once it has ended.
- An alert that appears and clears between two runs is not seen. Run the
  watcher more often to make that window smaller.
