# Setting up the account server

A workspace activated for multi-account use boots as the account server.
This guide takes an operator from a workspace to a first Admin who has
signed in. Two other guides go on from there:
[Invitations on the account server](account-server-invitations.md) and
[The MCP endpoint of a person](account-server-mcp.md).

## What the account server is

- It answers the health probes (`GET /health`, `/health/live`,
  `/health/ready`), the login routes of the login clients in `config.json`,
  the sign-in page at `/`, the dashboard at `/dashboard`, the routes of
  invitations, of the allowlist and of members, and the MCP endpoint of a
  person (`POST /mcp`). `/accounts/console` sends a browser to
  `/dashboard#account`.
- It serves only routes that are public or that check a browser session or
  a personal access token themselves. No route of the single-user server is
  there, and it starts none of the operator's Keepers. The dashboard shows a
  signed-in person what the account server's own routes answer.
- Every signed-in member reads what the workspace shares: Board posts with
  their comments, hearths and sub-boards, wiki pages, published artifacts
  and durable attachments. A `Direct` post opens only to the member who
  wrote it, a member it addresses and the owner of a Keeper it addresses;
  being an Admin does not open it. A durable attachment, though, opens to
  every member who has its id, one that a `Direct` post carries too. A
  service credential reads no post detail, hearth, sub-board, artifact or
  attachment there. The account server takes no Board write; an Admin edits
  wiki pages.
- With a `shared_source` in `config.json`, members read what another
  installation chose to share instead, read only (step 8).
- The dashboard there previews an HTML artifact without its `<style>`
  blocks, which the page's `style-src 'self'` refuses; `style` attributes
  and attachment images show. An older `/api/v1/media/` link, in an
  artifact, a comment or a wiki page, does not load there.
- A workspace that is activated no longer boots as a single user. Turning
  the accounts off and taking `account_mode` out of `config.json` brings
  back a single-user boot (see [Turn the accounts off](#turn-the-accounts-off)),
  and this build does not activate a workspace a second time. Activate a
  base path that you keep for the accounts, not the one your single-user
  server runs on.

## Before you start

- An https address that people open, in front of the server's port. The
  login clients take only an https redirect.
- A login client at GitHub, at Google, or at both:
  - GitHub: an OAuth App whose callback URL is
    `https://<host>/auth/github/callback`.
  - Google: an OAuth client whose redirect URI is
    `https://<host>/auth/oidc/callback`.
- `MASC_ALLOW_ANONYMOUS_MUTATIONS` off in the shell that runs the commands
  below and the server.
- One user and one home for every command below and the server.
  `masc auth bootstrap` writes an install record under
  `$XDG_CONFIG_HOME/masc/`, or `~/.config/masc/` when that is not set, and
  the record names the external store. The server and the other
  `masc auth` commands find the store only through that record. Run them
  with the same `HOME` and `XDG_CONFIG_HOME`, and do not move the base path
  afterwards. A server that cannot match the store with the authorization
  log stops (`AuthorizationUncertain`), and this build has no procedure
  that makes the two agree again.

## 1. Ask for multi-account use in config.json

Run `masc init --base-path <base>` in a new workspace. It writes
`<base>/.masc/auth/config.json` with multi-account mode and token checks
enabled. Add your login client to that file before activation. For example:

```json
{
  "enabled": true,
  "require_token": true,
  "account_mode": "Multi_account",
  "github": {
    "client_id": "<client ID of the OAuth App>",
    "redirect_uri": "https://<host>/auth/github/callback",
    "client_secret_env": "MASC_GITHUB_CLIENT_SECRET"
  }
}
```

- `client_secret_env` names the environment variable that holds the client
  secret. The secret is not written in the file: the server rewrites the
  file, and backups copy it.
- `google` takes the same three members, with the redirect
  `https://<host>/auth/oidc/callback`.
- The server does not start when `client_id` is empty, when the variable
  that `client_secret_env` names is unset or empty, when a redirect is not
  an https URL with a host and no query or fragment, when its path is not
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

```sh
MASC_HTTP_BASE_URL=https://<host> masc auth bootstrap --base-path <base> --external-store <absolute path of a new file>
```

- The address goes on the command line here because the workspace has no
  runtime.toml yet. Step 3 writes it into the file.

- The external store is a file that the authorization log writes to before
  and after each change. Its path must be absolute and outside the base
  path, and outside the directory of the authorization log when a link puts
  that directory elsewhere. The command refuses any other. Put it outside
  what the backups of the base path copy as well: a backup restored over the
  base path must not take the store back with it.
- The command puts `<base>/.masc/config/runtime.toml` in place before it
  activates the workspace, and says what it found there (step 6). When it
  cannot, it activates nothing and the same command runs again. A command
  that is refused before that, as for an external store inside the base
  path, makes no file and no directory there.
- The command prints the link of the first Admin invitation once,
  `https://<host>/accounts/invite#<token>`. The link works once and expires
  after 24 hours. Only a digest of the token is written, so a lost link
  cannot be read again.
- For a link that expired or was lost, stop the server and run
  `masc auth invite --base-path <base>`. It reads the address as the server
  does (step 3), writes one more Admin invitation and revokes none. While a
  server runs on the workspace, the command is refused for the lease and
  says where else to go: once an Admin has signed in, the 초대 링크
  (invitations) panel of the console issues invitations with no stop of the
  server (step 5).

When using Cloudflare, the sign-in and invitation pages send
`Cache-Control: no-store, no-transform` to keep the HTML and its Content
Security Policy together. If the public invitation page still has a
rewritten script, check whether a rule overrides that header. Disable Rocket
Loader for the sign-in and invitation paths if they are still affected.
[Cloudflare response body inspection](https://developers.cloudflare.com/rules/configuration-rules/response-body-inspection/)
and [Rocket Loader page exclusion](https://developers.cloudflare.com/speed/optimization/content/rocket-loader/ignore-javascripts/).

## 3. Start the account server

Add the address of the workspace to the `[transport]` table of
`<base>/.masc/config/runtime.toml`, the file step 2 put in place. The file
already has that table, and TOML refuses a second `[transport]` header.

```toml
[transport]
http_base_url = "https://<host>"
```

```sh
export MASC_GITHUB_CLIENT_SECRET=<client secret>
masc start --base-path <base> --port <port>
```

- The server compares the redirect of each login client with
  `http_base_url` and builds invitation links on it. Without it the server
  uses the address it binds and compares nothing.
- The file stops the boot, and `masc auth`, when `http_base_url` is not an
  http(s) origin with a host and no user, path, query or fragment. An empty
  value is refused too: remove the key to use the address the server binds.
- `MASC_HTTP_BASE_URL` in the environment comes before the file. A shell
  that exports it for another workspace on the same host, such as a
  single-user server, hands the account server that address. The boot then
  stops with `redirect_uri_origin_mismatch`. Move such an export out of the
  shell's startup file and give each workspace its own `http_base_url`.

- Export the secret variable of every login client in `config.json`. A
  `google` client names its own.
- The server's `PATH` must include an absolute directory containing an
  executable regular file named `true`. Without it, a person's subscription
  sign-in returns 503 before starting the client. Look in the server log for
  `Setup login was not prepared: PATH holds no true utility`. Correct `PATH`
  in the shell that runs `masc restart`, restart the server, then retry the
  connection.
- The log says that the account server listens on the port and serves the
  routes of its own table, and no route that reads the credentials of a
  single user.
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
  `<prefix>/assets/dashboard`. So the account server reads the bundle of the
  same install as every other workspace of that binary, and needs no setting.
  An install that predates this left the bundle in the base path of one
  workspace only; that copy is no longer read, so install again. With no
  bundle at all, `/dashboard` answers 503.
- The server binds the TLS listener of `[transport] https_port` in
  `<base>/.masc/config/runtime.toml` (8938 when the file sets none, `0`
  turns it off). `MASC_HTTPS_PORT` in the environment comes before the file.
  On a host that also runs a single-user server on 8938, give the account
  server another port or `0`.
- `masc restart` replaces it as it replaces a single-user server. The new
  server takes the environment of the shell that runs `masc restart`, so
  export the client secrets there too.

## 4. Sign in as the first Admin

Open the link of step 2 and sign in with GitHub or Google. The person who
signs in through an Admin invitation becomes an Admin.

## 5. Let more people in

An Admin does all of this in the account console at `/accounts/console`,
signed in: its panels 초대 링크 (invitations), 허용 목록 (the allowlist) and
들어온 사람 (who is in) send the requests below.

- **An invitation.** An Admin issues a Member or an Admin invitation and
  hands over its link. See
  [Invitations on the account server](account-server-invitations.md).
- **The allowlist.** An Admin registers an identity, and that person signs in
  at `/` with no link and becomes a Member. The request is
  `POST /api/v1/auth/allowlist` from an Admin's browser session, with the
  CSRF token, as for invitations. The body is
  `{"provider":"github","user_id":<id>}` or
  `{"provider":"google","sub":"<sub>"}`, with the members in this order.
  A GitHub login can change, so the key is the numeric user id:
  `gh api users/<login> --jq .id`. The answer names a `registration_id`;
  `DELETE /api/v1/auth/allowlist/<registration_id>` removes the entry.
- **Who is in.** An Admin's browser session reads three lists, with no
  CSRF token: `GET /api/v1/auth/allowlist` (`{"registrations": [...]}`),
  `GET /api/v1/auth/invites` (`{"invites": [...]}`, with no token) and
  `GET /api/v1/auth/members` (`{"members": [...]}`). Each item has a
  `status`. An entry that is `removal_pending`, an invitation that is
  `revocation_pending` and a member whose `held` is not empty carry a
  change the log did not record: the store holds it, nobody joins or acts
  through it, and making the same change again closes it (for a member,
  `held` names which: `revoke`, `disable` or `delete`). With no session
  the answer is 401; a session of a person who is not an Admin, or a
  request from another origin, gets 403.
- **Roles.** A person is an Admin or a Member. An Admin invitation makes an
  Admin; an invitation for a Member and an allowlist entry make a Member.
  Account → Members in the dashboard makes an active Member an Admin
  (`POST /api/v1/auth/members/<user_id>/grant-admin`) and takes the role
  away (`.../revoke-admin` with a cause). The new Admin acts as one on the
  next request. A grant of a disabled or held person, or of an Admin, is a
  409, and the last Admin that acts keeps the role.

## 6. Declare what people connect

- `<base>/.masc/config/runtime.toml` declares what people may connect: a
  provider for each client, with the models of each. Where no entry is at
  that path, `masc auth bootstrap` (step 2) writes the file this release
  ships, readable by its owner only. It keeps an entry that is there, a
  link or a directory included, and does not read it. The file is published
  by a rename that replaces nothing. On a file system that has no such
  rename the command stops with the reason the operating system gives:
  copy `config/runtime.toml` of the repository at this release to the path
  and run the command again.
- Edit the file to change what people connect. The account server reads it
  at each request, so an edit needs no restart, and the
  [runtime.toml reference](../RUNTIME-TOML-REFERENCE.md) lists its rows.
  The account server never writes the file, and `masc setup` refuses a
  workspace whose `config.json` asks for Multi_account.
- Without the file, `GET /api/v1/auth/integrations` answers 503 and every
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
- `GET /api/v1/auth/integrations` tells a signed-in person which
  subscriptions and models they may connect. A multi-account process calls
  the models of Claude Code. It refuses those of Codex for its
  native tools. It leaves out a model whose runtime.toml row declares no
  tool calling, and names it under `withheld` with the reason.
- A subscription that is left with no model has none to check, so no new
  Runtime is made on it, and the console does not name it among the
  subscriptions to connect now for a Keeper. For a provider whose models are
  called, the console says so, with the reason, where the subscription is
  picked and on the card of an account of it, and the account server writes
  the same to its log once at its start, as `masc auth preview` prints it.
  A provider whose models are refused says that refusal instead. The reasons
  are that runtime.toml binds no model to the provider
  (`[<provider>."<model>"]`), that the bound model has no row, and that its
  row does not set `tools-support = true`.
- The person makes Keepers on their own Runtimes, from the console or from
  an MCP client. See [The MCP endpoint of a person](account-server-mcp.md).
- Runtime → Quotas lists the subscriptions a signed-in person may connect,
  with a button for each way the server offers (a login through the
  official client, an API key). The list opens by itself while the person
  has no account.
- A browser that is signed in and opens `/` goes on to `/accounts/console`,
  which sends it to `/dashboard#account`. A login that starts at `/` or at
  an invitation link comes back there. When the server cannot give the
  dashboard, `/` says so and offers the sign-out in its place: the dashboard
  is read from the bundle of step 3, and the server logs once at its start
  when it cannot read it.

## 7. API keys of people

- A person connects a provider of Claude Code with an API key in place of a
  login. No other client takes a key in this release. The provider is one
  that runtime.toml declares (step 6).
- In the console the person opens API key 로 연결, picks the subscription,
  enters the key and saves it. The account is then in their list. They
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

## 8. Show the records of another installation

The account server can show its members what another installation chose to
share: Board posts and their comments, wiki pages, published artifacts and
attachments, read only. That installation, the source below, can be your
single-user server. Both run on one machine, and the source runs a release
that has the shared routes. With a source, the account server shows no Board,
wiki page, artifact or attachment of its own base path.

On the source:

- Name what to share in `<source base>/.masc/config/runtime.toml`. Nothing
  is shared until a list names it.

  ```toml
  [share]
  board_hearths = []   # a sub-board's slug is a hearth too
  wiki_pages = []      # slug
  artifacts = []       # artifact id
  ```

- Every post of a chosen hearth is shared with its comments, the later ones
  too. A `Direct` post is never shared. Of a chosen artifact the current
  revision is shared.
- Whoever can post or comment in a chosen hearth, or edit a chosen wiki page,
  can show the members any durable attachment whose digest they know: the
  server does not check where an attached digest came from.
- The server reads the table at the first shared request and keeps it, so
  restart it after an edit. An unknown key, a value that is not a list of
  strings, an empty entry, a wiki slug no page can have (`search` is one) or
  an id that is not an artifact id makes every shared route answer 503
  `share_config_invalid`, and the log of the source names the cause.
- Before the restart, see what the table would show:

  ```sh
  masc share show --base-path <source base>
  ```

  The running source reads `runtime.toml` as it is now and prints, for each
  hearth, the posts it would show (public, unlisted and internal), their
  comments and attachments, and how many `Direct` posts stay unshown. A wiki
  page or an artifact that is not there, or does not read, is named. The
  output says when the running server still holds another table. The command
  exits with 1 when a hearth shows nothing (a misspelled name does), a page or
  an artifact is missing, the table does not read, or no server holds the
  workspace. It needs the sign-in that `masc login` keeps.
- Issue the credential the account server reads with:

  ```sh
  masc token shared-reader --base-path <source base>
  ```

  It prints the path of the file that holds the token,
  `<source base>/.masc/auth/shared-reader.token`, readable by this user
  only. Its role, `Reader`, has one permission, to read the shared routes.
  The token does not expire. Running the command again replaces it, and
  `masc token revoke shared-reader --base-path <source base>` closes it from
  the next request. No other role's token is written to that file, so
  `masc login --agent shared-reader` is refused.

On the account server:

- Add `shared_source` to `<base>/.masc/auth/config.json`:

  ```json
  "shared_source": {
    "url": "http://127.0.0.1:<source port>",
    "token_file": "<source base>/.masc/auth/shared-reader.token"
  }
  ```

- `url` is an `http` origin on loopback (`localhost`, `127.0.0.0/8` or `::1`)
  with its port, and with no user, path, query or fragment. `token_file` is
  an absolute path that the user of the account server can read. The server
  reads it at each request, so a new token needs no restart.
- Restart the account server. A `url` or a `token_file` that breaks these
  rules stops the boot, and the message names what to correct. The boot reads
  no token and connects to nothing, so it starts while the source is down.
  Its log says that it shows the shared records of the source.
- The two servers run on one machine. `Reader` limits what the account
  server reads through the source's routes. It does not keep an account
  server that runs as the same user away from the source's files.

What members see:

- The Board, wiki pages and artifacts of the source that the lists name. The
  dashboard says in the Knowledge view that it reads another installation
  read only, and hides wiki editing, the lint and log views, the source
  filter, the sort and this server's Memory. The source sends a wiki page's
  title, tags, revision and body, its summary in the list, and no author,
  dates, backlinks or link list. Wiki writes, the wiki log and lint answer
  404 `not_shared`.
- The source sends the account server no events, so an open screen does not
  change by itself. The refresh button of the Board, wiki or artifact view
  reads the list and the open item again. When the open item cannot be read
  again, it stays on the screen with the error above it.
- A durable attachment opens when a shared post, comment or wiki page
  carries it, from `/api/v1/media/<sha256>` links too. A picture that only a
  shared artifact points at does not load, and neither does a file of the
  older media store.
- A record the source does not share is a 404 `not_found`. When the source
  is down or fails otherwise, a member reads 502
  `shared_source_unavailable`, and so does a list on a source whose release
  has no shared routes. When the source refuses the token, or the token file
  cannot be read, a member reads 502 `shared_source_unauthorized`. The log
  of the account server says why.
- The source limits requests per client address (`MASC_RATE_LIMIT` per
  second, bursts of `MASC_RATE_BURST`; 100 and 150 unless set), and every
  request of the account server comes from one loopback address. The members
  share that limit with the other clients of the source at that address.
  Over it they read 502 `shared_source_unavailable`.

To close the share, revoke the token on the source. To show the account
server's own records again, take `shared_source` out of `config.json` and
restart the account server.

## Try it on this machine first

`masc auth preview` serves the login routes, the sign-in page at `/` and
the console at `/accounts/console` on 127.0.0.1 without TLS. It needs an activated workspace. Write the
`config.json` of step 1 in a scratch base path, without `github` or
`google`: the preview makes its own login client from the flags below.

```sh
MASC_HTTP_BASE_URL=http://127.0.0.1:8940 masc auth bootstrap --base-path <scratch base> --external-store <scratch store file>
export MASC_GITHUB_CLIENT_SECRET=<client secret>
masc auth preview --base-path <scratch base> --github-client-id <client ID>
```

- The address goes on the bootstrap command only. Exported, it would stay
  in the shell and come before the runtime.toml of every server started
  from it.

- The store file follows the rule of step 2: an absolute path outside the
  scratch base path.
- The GitHub OAuth App needs the callback URL
  `http://127.0.0.1/auth/github/callback`. GitHub takes a loopback redirect
  on any port.
- Open the link that bootstrap printed. The preview also serves the MCP
  endpoint of a person, and no Board route. It holds the workspace lease
  until Ctrl-C.
- The console comes from the dashboard bundle of the binary, as on the
  account server. When the preview cannot read it, its output says so at
  the start and the console answers 503.

## Turn the accounts off

Stop every masc process on the workspace, run
`masc auth off --base-path <base>`, and take `account_mode` out of
`config.json`. A server then boots a single user. No turn runs for a Keeper
or on a Runtime of the accounts, and this build does not turn the accounts
on again. While the homes of people remain under `.masc/accounts`, a
single-user turn that gives a client its native tools is refused on that
base path.

## What is not there yet

- `masc auth invite` writes Admin invitations only, and no command revokes
  one.
- A workspace whose accounts were turned off is not activated again.
- The API key of a person is not encrypted on disk.
