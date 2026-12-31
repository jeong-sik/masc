# Setting up the unified multi-account server

Every MASC workspace boots the unified multi-account RBAC engine. This guide
covers both local loopback auto-bootstrap (zero-config for a local operator)
and explicit OAuth activation for remote multi-user installations. Two other
guides go on from here:
[Invitations on the account server](account-server-invitations.md) and
[The MCP endpoint of a person](account-server-mcp.md).

## What the unified server is

- It answers the health probes (`GET /health`, `/health/live`,
  `/health/ready`), loopback local-operator sign-in (`POST /api/v1/auth/local-login`),
  the login routes of any OAuth login clients in `config.json`, the sign-in
  page at `/`, the dashboard at `/dashboard`, the routes of invitations, the
  allowlist and members, the unified workspace routes behind `Auth_gate`, and
  the unified MCP endpoint (`POST /mcp`). `/accounts/console` sends a browser
  to `/dashboard#/account`.
- Every protected route requires a verified browser session cookie, personal
  access token (PAT), or service credential evaluated by `Auth_gate`. Admin
  operations require an Admin browser session (PATs never hold Admin
  permissions).
- Operator Keepers (from `<base>/.masc/config/keepers/*.toml`) and personal
  Keepers created by signed-in members run concurrently in the same engine.
  A person's private Keeper memory, addons, and SSE streams remain
  owner-only until the owner puts that Keeper in the shared pool. This
  does not cover the run history of MASC's own jobs: every Admin can open the
  recorded input and output of a run, such as a Librarian run that worked for a
  person's Keeper, and that text can quote the Keeper's conversation.
- Every signed-in member reads what the workspace shares: Board posts with
  their comments, hearths and sub-boards, wiki pages, published artifacts
  and durable attachments. A `Direct` post opens only to the member who
  wrote it, a member it addresses, and the owner of a Keeper it addresses;
  being an Admin does not open another person's `Direct` post. A durable
  attachment opens to every member who has its id. A service credential reads
  no post detail, hearth, sub-board, artifact or attachment.
- The dashboard previews an HTML artifact without its `<style>` blocks, which
  the page's `style-src 'self'` refuses; `style` attributes and attachment
  images show. An older `/api/v1/media/` link, in an artifact, a comment or a
  wiki page, does not load there.

## Local zero-config boot (auto-bootstrap)

When starting `masc start --base-path <base>` on a fresh workspace with no
prior authorization log or external high-water store:

- MASC automatically initializes the multi-account authorization zone with an
  external high-water store outside `<base>` (under
  `$XDG_CONFIG_HOME/masc/authz-stores/` or `~/.config/masc/authz-stores/`),
  failing closed if `<base>` contains that store (for example `$HOME`).
- MASC provisions a `Local_operator` Admin principal, enrolls any existing
  `<base>/.masc/config/keepers/*.toml` manifests as `Operator` Keepers, and
  writes mode `0600` credentials under `<base>/.masc/auth/`:
  - `local-operator.key` — exchanged on loopback via
    `POST /api/v1/auth/local-login` (which issues an `HttpOnly`
    `__Host-masc_session` cookie via `Set-Cookie` and never echoes the cookie
    in the JSON response body). `masc auth rotate-local-key` replaces it and
    ends the other sign-ins of the local operator.
  - `local-operator.session` — active loopback Admin session cookie used by
    local CLI commands and `masc-tui`.

### Verify or refresh the local operator session

Use the unified login command against the workspace's loopback server:

```sh
masc login --base-path <base> --port 8935
```

The command confirms the workspace listener before sending credentials. It asks
the server whether the session in `<base>/.masc/auth/local-operator.session`
still works and keeps it when it does. When it has ended, or there is none, the
command exchanges the local key for a new Admin session and writes that file
with mode `0600`. A server that is not ready changes nothing: the command fails
and makes no session. It prints no credential value. With no running workspace
owner, it bootstraps or checks the workspace under its BasePath lease. Add
`--json` for machine-readable status.

External MCP clients use `masc mcp-config`, which issues a scoped non-admin PAT
instead of exposing the operator session. The PAT ends after 90 days unless a
flag says otherwise, and `masc auth pat list` and `masc auth pat revoke` show
and end the PATs of the local operator. A browser on this computer signs in
with `masc dashboard --base-path <base>`. Every way in is in
[Signing in](sign-in.md).

## Explicit OAuth setup (remote multi-user installations)

### Before you start

- An https address that people open, in front of the server's port. The
  OAuth login clients take only an https redirect.
- A login client at GitHub, at Google, or at both:
  - GitHub: an OAuth App whose callback URL is
    `https://<host>/auth/github/callback`.
  - Google: an OAuth client whose redirect URI is
    `https://<host>/auth/oidc/callback`.
- One user and one home for every command below and the server.
  `masc auth bootstrap` writes an install record under
  `$XDG_CONFIG_HOME/masc/`, or `~/.config/masc/` when that is not set, and
  the record names the external store. The server and the other
  `masc auth` commands find the store only through that record, so run them
  with the same `HOME` and `XDG_CONFIG_HOME`. A server that cannot match the
  store with the authorization log stops (`AuthorizationUncertain`), as after
  a move of the base path or a restore from a backup.
  [Signing in](sign-in.md#when-the-accounts-keep-the-server-from-starting)
  says how to go on.

### Create the login client

You make a login client once per server, at the provider, before step 1. The
people you invite need no client of their own: they sign in with the GitHub or
Google account they already have. You need one client ID and one client secret
per provider you turn on. A provider's pages change, so these steps name only
what the provider's own pages state. Where a label differs, follow the page.

**GitHub** ([Creating an OAuth app](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app)):

1. Click your profile picture, then Settings, Developer settings, OAuth apps,
   and New OAuth App. Before your first app the button reads "Register a new
   application".
2. Fill in "Application name" and "Homepage URL". The homepage is the https
   address people open.
3. In "Authorization callback URL" enter `https://<host>/auth/github/callback`.
   An OAuth App takes up to 10 callback URLs, so one app can serve several
   servers.
4. Click "Register application".
5. Take the Client ID and the client secret from the app's configuration page
   ([Authenticating to the REST API with an OAuth app](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authenticating-to-the-rest-api-with-an-oauth-app)).

**Google** ([Manage OAuth Clients](https://support.google.com/cloud/answer/6158849),
[Branding](https://support.google.com/cloud/answer/15549049),
[App Audience](https://support.google.com/cloud/answer/15549945),
[OpenID Connect](https://developers.google.com/identity/openid-connect/openid-connect)):

1. In a Google Cloud project, open the Branding page and fill in the app name,
   user support email and developer contact information. The app's user type
   says who can use it: External is available to any Google Account once the
   publishing status is "In production", and Internal limits it to the members
   of your Google Cloud organization. For people outside your organization
   choose External. A sign-in-only app does not have to be published first (see
   below).
2. Open the Clients page, click "Create client" and choose the web application
   type.
3. Under "Authorized redirect URIs" add `https://<host>/auth/oidc/callback`,
   and write the same string in `redirect_uri` in step 1. Google compares the
   value exactly (scheme, case and a trailing `/`) and can need from five minutes
   to a few hours to apply a change.
4. Copy the client ID and the client secret. Google shows the full secret only
   once, when the client is created; later only its last four characters show.
   If you lose it, rotate the secret.

The sign-in asks Google for the `openid` scope only. While the publishing status of the
app is "Testing", Google states that an app which asks only for the sign-in
scopes (`openid`, `email`, `profile`) needs no test users and its authorizations
do not expire after seven days.

Keep the client secret out of Git and out of `config.json`. Write it to a
file that only the user of the server can read, and name that file in
`client_secret_file` in step 1. A `client_secret_env` variable works too, but
then every shell that starts or restarts the server needs it exported.

## 1. Configure OAuth login clients in config.json

Write `<base>/.masc/auth/config.json`, or add the members to the file that is
there. The file holds the login clients and nothing else:

```json
{
  "github": {
    "client_id": "<client ID of the OAuth App>",
    "redirect_uri": "https://<host>/auth/github/callback",
    "client_secret_file": "/<absolute path>/github-client-secret"
  }
}
```

Paste the secret, then press Ctrl-D, so it stays out of the shell history:

```sh
(umask 077 && cat > /<absolute path>/github-client-secret)
chmod 600 /<absolute path>/github-client-secret
```

- The server accepts the top-level members `github`, `google`, `slack` and
  `slack_apps`. An unknown member stops the boot.
- A client names its secret with exactly one of two members.
  `client_secret_file` is the absolute path of a file that holds the secret
  alone. `client_secret_env` is the name of an environment variable of the
  server process. The secret is not written in `config.json`, because
  backups copy it. Keep the file outside `<base>` for the same reason.
- The server reads the file when it starts. The file has to be a regular
  file, not a link, owned by the user of the server, with no permission
  for its group or others. It holds the secret alone on one line, not a
  JSON document. Blanks and line breaks around the secret are taken off.
- `google` takes the same members, with the redirect
  `https://<host>/auth/oidc/callback`.
- For Slack, register `https://<host>/auth/slack/link/callback` on each
  app used for authentication. A person already signed in to MASC gives
  separate consent for `openid profile` when linking a Slack account.
- `slack_apps` maps each exact Slack **App ID** to a client with the three
  fields shown above. Use that app's OAuth **Client ID** in `client_id`.
  Each Keeper uses one app, including when several Keepers share a
  workspace. Two app entries with the same Client ID prevent startup.
  Owner registration with a Slack sign-in requires an entry for the
  verified app. If it is missing, the server returns
  `slack_keeper_login_unavailable` before starting OAuth. Add the entry and
  restart the account server, or register the owner with a one-time code.
- The optional `slack` member serves personal OAuth links only. An app
  can also provide personal sign-in if you explicitly configure it here.
  A manager starts owner registration in the Keeper's settings, with the
  sign-in of the Keeper's app or with a one-time owner code sent to that app
  by DM. The code needs no Slack client. Account link codes and guest codes
  cannot register an owner.
  Existing personal Slack links and person or channel grants remain readable.
  They give no ownership or invitation rights. Register each Keeper from its
  settings and invite its guests again. Only development builds wrote
  `keeper_owner` records without an App ID. Such a record cannot be replayed
  as authority for any app and prevents the authorization log from loading.
  Before testing an unreleased build, back up the complete authorization
  store and log together. Keep test data separate from the live account
  server. Never edit an authorization log to supply a missing App ID.
  Upgrade the server before adding `slack_apps`. See the
  [Slack app setup guide](slack-keeper-app.ko.md) for a configuration example.
- The server does not start when `client_id` is empty, when the variable
  that `client_secret_env` names is unset or empty, when the file that
  `client_secret_file` names is missing, empty, a link, owned by another
  user, has any permission for its group or others, or holds a second
  line, a tab or a carriage return inside the secret, when a redirect is
  not an https URL with a host and no query or fragment, when its path is not
  the callback of its provider, or when its origin is not that of the
  base URL of the server (step 3), when one is set.
- A redirect is read as it is written. The path has to be the callback
  byte for byte: `/%61uth/github/callback` or `/auth/../auth/github/callback`
  stops the boot, because the server answers 404 on a path that only decodes
  or resolves to the callback. The scheme and the host may be in another
  case, and `:443` may be written out. A redirect with a userinfo
  (`https://name@<host>/…`), an empty port (`https://<host>:/…`) or a port
  above 65535 stops the boot.

## 2. Activate the workspace and invite the first Admin

Stop any server on the workspace first. The command takes the workspace
lease.

Write the address of the workspace into `<base>/.masc/config/runtime.toml`
first. The command builds the invitation link on it and reads it before it
writes anything: with no address it refuses and writes nothing. Copy the
`config/runtime.toml` this release ships to that path and add the key to its
`[transport]` table. TOML refuses a second `[transport]` header.

```toml
[transport]
http_base_url = "https://<host>"
```

```sh
masc auth bootstrap --base-path <base> --external-store <absolute path of a new file>
```

- The external store is a file that the authorization log writes to before
  and after each change. Its path must be absolute and outside the base
  path, and outside the directory of the authorization log when a link puts
  that directory elsewhere. The command refuses any other. Put it outside
  what the backups of the base path copy as well: a backup restored over the
  base path must not take the store back with it.
- The command does not write `<base>/.masc/config/runtime.toml`. It names
  the file as the one the account server reads what people may connect from
  (step 6). A refused command, as for an external store inside the base path,
  writes nothing.
- The command prints the link of the first Admin invitation once,
  `https://<host>/accounts/invite#<token>`. The link works once and expires
  after 24 hours. Only a digest of the token is written, so a lost link
  cannot be read again.
- For a link that expired or was lost, stop the server and run
  `masc auth invite --base-path <base>`. It reads the address as the server
  does (step 3), writes one more Admin invitation and revokes none. While a
  server runs on the workspace, the command is refused for the lease and
  says where else to go: once an Admin has signed in, Account → Invites of
  the dashboard (`/dashboard#/account/invites`) issues invitations with no
  stop of the server (step 5).

When using Cloudflare, the sign-in and invitation pages send
`Cache-Control: no-store, no-transform` to keep the HTML and its Content
Security Policy together. If the public invitation page still has a
rewritten script, check whether a rule overrides that header. Disable Rocket
Loader for the sign-in and invitation paths if they are still affected.
[Cloudflare response body inspection](https://developers.cloudflare.com/rules/configuration-rules/response-body-inspection/)
and [Rocket Loader page exclusion](https://developers.cloudflare.com/speed/optimization/content/rocket-loader/ignore-javascripts/).

## 3. Start the account server

The server reads its address from the `http_base_url` that step 2 wrote.

```sh
masc start --base-path <base> --port <port>
```

- A client with `client_secret_env` needs the variable exported in the
  shell that runs `masc start` or `masc restart`: the server gets the
  environment of that command. Before `masc restart` asks the running
  server to stop, it loads the settings the replacement will load
  (`runtime.toml` and the environment of the command) and judges the login
  clients as the boot does: it builds them and compares their redirects
  with the base URL. When the replacement would stop on them (the variable
  is unset, the file is refused, a field of `config.json` is wrong, or a
  redirect is not on the base URL), restart leaves the running server in
  place and names what to fix.

- The server compares the redirect of each login client with
  `http_base_url` and builds invitation links on it. Without it the server
  compares nothing and builds no invitation link.
- The file stops the boot, and `masc auth`, when `http_base_url` is not an
  http(s) origin with a host and no user, path, query or fragment. An empty
  value is refused too: remove the key to have no public address.
- No environment variable sets the address. Each workspace reads its own
  `http_base_url`.

- Export the secret variable of every login client in `config.json` that
  names one with `client_secret_env`. A `google` client names its own.
- The server's `PATH` must include an absolute directory containing an
  executable regular file named `true`. Without it, a person's subscription
  sign-in returns 503 before starting the client. Look in the server log for
  `Setup login was not prepared: PATH holds no true utility`. Correct `PATH`
  in the shell that runs `masc restart`, restart the server, then retry the
  connection.
- `GET /health/ready` answers `{"ready":true}` once the engine is ready. It
  answers 503 while the engine starts, and the login routes answer then.
  After that it answers 503, as the signed-in routes of a person do, once
  the authorization log or its store stops (a write failed, or another
  process changed the file) or the two stop matching
  (`AuthorizationUncertain`). It stays so until a restart reads the files
  again.
- The dashboard is read from the first of these that is a directory:
  `MASC_ASSETS_DIR`, the `assets` directory three levels above the binary's
  directory (a checkout's `_build/default/bin`), and `assets` beside the
  binary. The working directory is not searched. Both installs put the bundle
  beside the binary: the release install (`scripts/install.sh`), and
  `scripts/install-local-build.sh` after `make build`, which copies it to
  `<prefix>/assets/dashboard`. So the server reads the bundle of the
  same install as every other workspace of that binary, and needs no setting.
  An install that predates this left the bundle in the base path of one
  workspace only; that copy is no longer read, so install again. With no
  bundle at all, `/dashboard` answers 503.
- The server binds the TLS listener of `[transport] https_port` in
  `<base>/.masc/config/runtime.toml` (8938 when the file sets none, `0`
  turns it off). `MASC_HTTPS_PORT` does not set it: `masc auth bootstrap`
  writes the shipped file, which holds 8938, so change the key there.
  On a host that runs multiple workspaces, give each workspace its own HTTPS
  port or `0`.
- `masc restart` replaces the running server. The new server takes the
  environment of the shell that runs `masc restart`, so export the
  `client_secret_env` variables there too. A `client_secret_file` needs
  nothing in the shell. It also needs the `HOME` and `XDG_CONFIG_HOME` that the
  running server was started with: when the install record or the external
  store is not found through them, restart leaves the running server in place
  and names the folder it looked in.

## 4. Sign in as the first Admin

Open the link of step 2 and sign in with GitHub or Google. The person who
signs in through an Admin invitation becomes an Admin.

## 5. Let more people in

An Admin does all of this in the Account workspace of the dashboard,
signed in: its Invites, Allowlist, Members and Sign-ins & Tokens tabs
(`/dashboard#/account/invites`, `/dashboard#/account/allowlist`,
`/dashboard#/account/members`, `/dashboard#/account/credentials`) send the
requests below.

- **An invitation.** An Admin issues a Member or an Admin invitation and
  hands over its link. See
  [Invitations on the account server](account-server-invitations.md).
- **The allowlist.** An Admin registers an identity, and that person signs in
  at `/` with no link and becomes a Member. The request is
  `POST /api/v1/auth/allowlist` from an Admin's browser session, with the
  CSRF token, as for invitations. The body is
  `{"provider":"github","user_id":<id>}` or
  `{"provider":"google","sub":"<sub>"}`, with the members in this order.
  A last member `"permission_set_id":"<id>"` is optional: the person then
  holds that permission set from the moment they join.
  A GitHub login can change, so the key is the numeric user id:
  `gh api users/<login> --jq .id`. The answer names a `registration_id`;
  `DELETE /api/v1/auth/allowlist/<registration_id>` removes the entry.
- **Who is in.** An Admin's browser session reads three lists, with no
  CSRF token: `GET /api/v1/auth/allowlist` (`{"registrations": [...]}`),
  `GET /api/v1/auth/invites` (`{"invites": [...]}`, with no token) and
  `GET /api/v1/auth/members` (`{"recorded_since_ms": ..., "members": [...]}`).
  Each item has a `status`. An entry that is `removal_pending`, an invitation
  that is `revocation_pending` and a member whose `held` is not empty carry a
  change the log did not record: the store holds it, nobody joins or acts
  through it, and making the same change again closes it. For a member `held`
  names which: `revoke`, `disable`, `delete`, or `policy_revoke`, a permission
  set that was attached; attach one again, the one the member has or another.
  A member also says how they came in: `joined_at_ms`, `joined_through` (the
  invitation or the allowlist entry) and `let_in_by`, the user id of the Admin
  who wrote it, or `null` when the host operator made the invitation.
  `last_used_at_ms` is the latest use of a sign-in or an access token of theirs,
  and `null` when the server knows of none since `recorded_since_ms`.
  With no session the answer is 401; a session of a person who is not an Admin,
  or a request from another origin, gets 403.
- **Roles.** A person is an Admin or a Member. An Admin invitation makes an
  Admin; an invitation for a Member and an allowlist entry make a Member.
  Account → Members in the dashboard makes an active Member an Admin
  (`POST /api/v1/auth/members/<user_id>/grant-admin`) and takes the role
  away (`.../revoke-admin` with a cause). The new Admin acts as one on the
  next request. A grant of a disabled or held person, or of an Admin, is a
  409, and the last Admin that acts keeps the role.
- **Where people are signed in.** `GET /api/v1/auth/sessions` lists the
  sign-ins of the person who asks, and `GET /api/v1/auth/pats` their access
  tokens. Each says when it last worked and from which program, a token that
  has ended too. `recorded_since_ms` is when the server began to record that, so
  an empty `last_used_at_ms` means "not since then". The server saves the record
  every five minutes and when it stops, so a crash loses up to five minutes of
  it. A person ends one with `DELETE
  /api/v1/auth/sessions/<session_id>` or `DELETE /api/v1/auth/pats/<pat_id>`,
  and every sign-in but the one they ask from with
  `POST /api/v1/auth/sessions/end-others`. An Admin reads the sign-ins and
  tokens of everybody at `GET /api/v1/auth/credentials` and ends any of them
  with the same two requests. An Admin issues none for somebody else. The same
  answer says who let each Slack guest of an Operator Keeper in and when, and
  how many guests a person's Keeper has. Any Admin ends a guest of an Operator
  Keeper with `DELETE
  /api/v1/auth/keepers/slack-guests/<grant_id>?keeper=<name>`. In the
  dashboard a person does this in Account → Profile & UI
  (`/dashboard#/account/profile`) and Account → Access Tokens
  (`/dashboard#/account/pats`), and an Admin for everybody in Account →
  Sign-ins & Tokens.
- **A lost laptop or a leaked token.**
  `POST /api/v1/auth/members/<user_id>/end-credentials` ends every sign-in and
  every access token of one person and leaves them a member: they sign in again
  and issue new tokens. Account → Members in the dashboard has a button for it
  beside the one that disables the person. The answer counts both. When the log
  stops taking records half way, the `error` comes with the counts so far, and
  every request that needs an account gets a 503 until the server is restarted.
  The same request then goes on with the rest. What somebody did with the
  cookie or the token before that stays. An Admin reads the access changes from
  the time it was lost. With an Admin's cookie they could have invited
  themselves: an invitation the person issued works for a day, and `DELETE
  /api/v1/auth/invites/<invite_id>` takes it back. A Slack account they linked
  acts as the person until the person unlinks it.
- **What one person holds.** An Admin who thinks about stopping somebody reads
  `GET /api/v1/auth/members/<user_id>/access`: the permissions of the person and
  the permission set that narrows them, the runtimes they own, lend and borrow,
  their model accounts, Keepers and patches, and how many open tokens, Slack
  accounts, Slack guests, invitations and allowlist entries there are. The
  answer has no key and no Slack id. Everybody who is signed in reads the same
  about themselves at `GET /api/v1/auth/access`. With `?tool=<name>` both say
  whether the person may call that tool, and `keeper` beside the answer says on
  whose Keepers. `patches` is `null` while the server refuses a patch file, and
  the server log names the file.
- **World access.** Both access responses include `world_access`. Its
  `read_memory` and `ask_observer` decisions apply to a browser session.
  `outside_role` means the role lacks permission, `outside_permission_set`
  means the set restricts it, and `not_acting` means the person cannot act.
  `allowed` lets someone request the operation. The server checks individual
  sources separately. The permissions also apply to other workspace actions.
  In `GET /api/v1/auth/permission-sets`, the top-level `world_access` previews
  the `member` and `admin` roles without a set. Each set previews an active
  Member with that set. This reflects the current definition. It can change
  before a person signs in. A Slack guest invitation alone grants neither
  a browser session nor a workspace role.
- **Stopping a person.** `POST /api/v1/auth/members/<user_id>/disable` ends
  every browser session and every PAT the person has, and every invitation
  they issued. After `.../enable` they sign in again and issue new tokens: a
  cookie, a token or an invitation from before does not come back. Taking the
  Admin role away with the cause `security_incident` ends them too, and the
  person signs in again as a Member. With the cause `operational` they stay
  signed in, and their invitations end. While a person is stopped, nobody uses a
  runtime they lent, and their Keepers do not answer Slack guests. The files and
  conversations of their Keepers, the keys of their model accounts and their
  patches stay on the server, after a deletion too.
- **What a stop does not undo.** An identity that an Admin added to the
  allowlist stays on it when that Admin is stopped or deleted, and whoever
  signs in with it becomes a Member. The access changes say who added each
  entry, and `DELETE /api/v1/auth/allowlist/<registration_id>` takes one off.
  After the enable, the Slack accounts linked to the person, the guests of
  their Keepers' Slack apps and the people they opened their Keepers to are as
  they were before. When the reason was that someone else had a cookie of
  theirs, the person goes through these first: whoever had it could have
  linked a Slack account of their own or let a guest in.
- **Authentication refusals.** The account gates log 401 and 403 responses
  for requests that present credentials. These entries contain a fixed route
  label, status, and error category. Resource-specific denials after the
  gate, such as attachment or queued-message ownership checks, are outside
  this log. An unsuccessful GitHub or Google callback is also logged, unless
  the browser no longer had the cookie of its start, which lasts ten minutes.
  When the line says that GitHub or Google refused the client ID or the client
  secret, nobody signs in with that provider until you correct the login client
  and restart the server. An Admin reads the lines under Observability, Logs,
  and in `<base>/.masc/logs/`, where they stay for seven days.

## 6. Declare what people connect

- `<base>/.masc/config/runtime.toml` declares what people may connect: a
  provider for each client. It is the file you copied from
  `config/runtime.toml` of this release and wrote the address into before
  `masc auth bootstrap` (step 2). The command does not write it. The copy
  has no provider and no order. Add a provider for each client people may connect,
  an order that calls them, and `default = "main"` to its `[runtime]` table:

  ```toml
  [providers.claude-code]
  protocol = "claude-code"
  command = "claude"
  max-concurrent = 2

  [providers.codex]
  protocol = "codex-app-server"
  command = "codex"
  max-concurrent = 2

  [runtime.orders.main]
  steps = [
    { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
    { service = "codex", model = "gpt-6.2-sol", effort = "medium" },
  ]
  ```

- Edit the file to change what people connect. The server reads it at each
  request, so an edit needs no restart, and the
  [runtime.toml reference](../RUNTIME-TOML-REFERENCE.md) lists its rows.
- Without the file, GraphQL `Query.personIntegrations` answers an error and every
  connection is refused with 400. A workspace that an earlier build
  activated has the file only if someone wrote it: `config/runtime.toml` of
  the repository at this release holds the same bytes.
- A person connects a subscription of a client that runtime.toml declares
  as a provider. The login of a client that it does not declare is refused
  with 400 before it starts. Antigravity is refused even when it is
  declared: its credential is a copy in the setup registry, which has no
  owner.
- The sign-in of the client runs on the server, and the console shows what
  it prints. The person opens the link in a browser of their own. Claude
  Code waits for a code typed into the console; Codex prints a
  code to enter or confirm on the page the link opens.
- The server sets `BROWSER` for that client to a command that does nothing,
  the `true` of its own `PATH`. Claude Code 2.1.326 runs the command in
  place of a browser of the server, where an approval would sign in the
  account of whoever sits there. A server whose `PATH` holds no `true` in
  an absolute directory answers the sign-in of a person with 503 and makes
  no directory for it.
- GraphQL `Query.personIntegrations` tells a signed-in person which
  subscriptions they may connect and which models to offer for each. A
  multi-account process calls the models of Claude Code. It refuses those of
  Codex for its native tools.
- The models are the ones the catalog lists for the service of the provider,
  and the ones the table of that service describes
  (`[runtime.services.<service>.models."<model>"]`).
- A model that a check would refuse is left out: one that calls no tools, one
  whose context window nobody states or is smaller than its client takes, and
  one whose table states what its client never reads. The `max-context` of the
  provider and `[runtime].max-context` bound the window. An order can state its
  own in place of the second, and a person has no order. The orders of the
  operator do not change this list.
- Each model comes with `efforts`, how hard it can think: the ones it takes,
  an empty list where there is none to pick, and `null` where nobody says which
  it takes. A `null` is only for an official client, which is handed whatever
  the person picks. Over HTTP a check refuses an effort until the table of the
  service lists it (`accepted-reasoning-efforts`), so the list is empty until
  then. `thinking_switch` says whether thinking can be turned on and off.
- A check that passes records the model the person asked for, with its
  effort, as a Runtime of theirs. That Runtime keeps its model when the
  operator edits an order.
- When a provider whose models are called has none to offer, the account
  server writes that to its log once at its start, as `masc auth preview`
  prints it.
- The person makes Keepers on their own Runtimes, from the console or from
  an MCP client. See [The MCP endpoint of a person](account-server-mcp.md).
- Account → My Model Accounts (`/dashboard#/account/providers`) lists the
  subscriptions a signed-in person may connect, with a button for each way
  the server offers (a login through the official client, an API key), below
  the accounts the person holds.
- A browser that is signed in and opens `/` goes on to `/accounts/console`,
  which sends it to `/dashboard#/account`. A login that starts at `/` or at
  an invitation link comes back there. When the server cannot give the
  dashboard, `/` says so and offers the sign-out in its place: the dashboard
  is read from the bundle of step 3, and the server logs once at its start
  when it cannot read it.

## 7. API keys of people

- A person connects a provider of Claude Code with an API key in place of a
  login. No other client takes a key in this release. The provider is one
  that runtime.toml declares (step 6).
- In the console the person presses API 키로 연결 on the service, enters the
  key and saves it. The account is then in their list. They
  check a model on it and make Keepers on it as on an account they signed
  in to.
- The server keeps the key in a file that is not encrypted:
  `<base>/.masc/accounts/<namespace>/api-keys/<account id>/<generation>`,
  mode 0600, in folders of mode 0700. The user the server runs as reads it,
  and a backup of the base path copies it. The console says so before the
  person saves.
- No answer, page or log line shows a key again.
- key 바꾸기 on the card of the account takes another key for it. The
  server stops reading the key before and removes its file. 없애기 removes
  the account with its key file and its home. Neither revokes the key where
  it was issued: the person does that there.
- A card that says the key file is not on the server: the person gives a
  key with key 바꾸기.
- A card with key 다시 보내기 or 다시 없애기 had a replacement or a
  removal that did not finish. Pressing it finishes it.
- A card that says the server could not read the key file: the file is
  there and the server does not take it as a key file. A check or a turn on
  the account writes the reason to the log of the server. The file belongs
  to the user the server runs as, with mode 0600.
- Restore `<base>/.masc/auth`, the external store and
  `<base>/.masc/accounts` from the same point in time. With the records
  taken back and the key folders left as they were, the next start removes
  the key files the records do not name, and their owners give a key again.
  The key file of an account that was made after that point stays on disk,
  and no list shows the account.
- Once a key was replaced, 0.73.1 and earlier builds do not read the
  records.
- Once a check recorded a model (step 6), 0.88.0 and earlier builds do not
  read the records. A Runtime those builds recorded names no model, and this
  release does not start while the log holds one. Such a record stays in the
  log after its person or account is gone, so count them there before the
  upgrade. This prints the number, which must be 0:

  ```sh
  jq -r 'select(.kind == "runtime" and (.body | has("model") | not)) | .kind' \
    <base>/.masc/auth/authz.jsonl | wc -l
  ```

## Try it on this machine first

`masc auth preview` serves the login routes, the sign-in page at `/` and
the dashboard at `/dashboard` on 127.0.0.1 without TLS. It needs an activated workspace. Write the
`config.json` of step 1 in a scratch base path, without `github` or
`google`: the preview makes its own login client from the flags below.
Put `http_base_url = "http://127.0.0.1:8940"` in the `[transport]` table of
`<scratch base>/.masc/config/runtime.toml` first, as in step 2.

```sh
masc auth bootstrap --base-path <scratch base> --external-store <scratch store file>
export MASC_GITHUB_CLIENT_SECRET=<client secret>
masc auth preview --base-path <scratch base> --github-client-id <client ID>
```

- The store file follows the rule of step 2: an absolute path outside the
  scratch base path.
- The GitHub OAuth App needs the callback URL
  `http://127.0.0.1/auth/github/callback`. GitHub takes a loopback redirect
  on any port.
- Open the link that bootstrap printed. The preview also serves the MCP
  endpoint of a person, and no Board route. It holds the workspace lease
  until Ctrl-C.
- The dashboard comes from the dashboard bundle of the binary, as on the
  server. When the preview cannot read it, its output says so at the start
  and `/dashboard` answers 503.

## What is not there yet

- `masc auth invite` writes Admin invitations only, and no command revokes
  one.
- A workspace whose authorization log records a historical `Off` mode event
  refuses to start (`Accounts_turned_off`) and is not re-activated in place.
  Move its `.masc` away, run `masc auth forget --base-path <base>`, and the
  next start makes a new workspace there.
- The API key of a person is not encrypted on disk.
