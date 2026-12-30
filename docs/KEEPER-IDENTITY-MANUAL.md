---
status: runbook
---

# Attaching a work service to a Keeper

Attach a service -- Jira, Notion, Google Sheets -- to one Keeper and that
service's tools appear on that Keeper's surface. Attaching is one approval in
a browser; what comes back is stored as that Keeper's own secret. No other
Keeper can use it.

The dashboard lists the services declared under `config/identity/`.

## Two cases

| | Services | Setup |
|---|---|---|
| **Automatic identification** | Atlassian, Linear, Notion, Sentry, Stripe and others | browser consent |
| **App first** | Slack, Google Workspace, Asana, Zendesk and others | one app per client group and account |

Automatic login first checks the account's saved app, then the default
account's app. With neither on file, it follows the
[MCP client registration order](https://modelcontextprotocol.io/specification/2026-07-28/basic/authorization/client-registration).
It uses a Client ID Metadata Document (CIMD) when possible, then dynamic
registration (DCR) if available. Services that support neither need an app
from their console.

## GitHub

GitHub attaches with the token that Keeper's GitHub CLI already holds.
A `remote_ssh` Keeper's login stays on its endpoint, and masc sends that
Keeper's GitHub requests from there, so the endpoint needs `gh` and `curl`.

First run `masc keeper-github status --keeper <name> --base-path <workspace>`.
The command can return a readable status even if authentication failed.
Check the stored and effective logins. A projected token can select another
account. If the probe failed, check connectivity and GitHub's security log
before you approve a new device code.

`masc keeper-github login` uses GitHub CLI's device flow. GitHub
[limits tokens per account, application and scope set](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/token-expiration-and-revocation#token-revoked-due-to-excess-of-tokens-for-an-oauth-app-with-the-same-scope).
Issuing an eleventh can revoke an earlier token, including one in a separate
Keeper directory. Changing scopes for the sake of a new quota grants more access.

When several Keepers act as one account, choose a
[dedicated, least-privilege credential](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens).
Run `masc keeper-github set-token --keeper <name> --base-path <workspace>`
and enter it at the hidden prompt. The CLI stores the credential in a file
in that Keeper's private GitHub CLI directory. A credential shared by explicit
choice grants each recipient all its permissions and expires for all at once.
Keep credentials out of command arguments, chat and logs.

Both write commands check that the stored and effective probes authenticate
as the same account. A failed check leaves a written login in place for
inspection. A matching account alone does not establish repository access.
Verify the required operation separately. A fine-grained token covers one
resource owner and may need organization approval.

On the dashboard choose **기존 로그인으로 연결** once the Keeper has a
working login. Choose **새 기기 로그인** only to request a new grant. Both
actions bind tool discovery to the host and account the server confirmed.
If either changes during discovery, check the account and connect again.
The login remains replaceable for subsequent tool calls. Upgrade the
server with the dashboard. An older server rejects the account constraint.

## The ones that just work

On the dashboard, open **Settings → Services** on the Keeper page
and press **Connect**.
A new browser tab opens on the service's consent page. If it does not, the
panel shows the link.

[Todoist](https://www.todoist.com/ai-tools) requests task read and write access.
Choose [Intercom](https://developers.intercom.com/docs/guides/mcp) by workspace URL.
Use **Intercom (US)** for `app.intercom.com` or **Intercom (EU)** for
`app.eu.intercom.com`. Each region keeps its own app and login. New MASC
registrations request only the `mcp` scope. AU hosting is unsupported.

## Publishing MASC client metadata

For an installation already reachable over public HTTPS, set the public
origin in the workspace's `<base-path>/.masc/config/runtime.toml`. Edit
existing tables in place. The `[keeper_oauth]`, `[mcp_client]`, and
`[official_clients]` defaults below come from [`config/runtime.toml`](../config/runtime.toml). Always keep
client names truthful to your MASC installation; never set them to another
product's name (such as `"Claude Code"` or `"Codex"`) to bypass a provider's
allowlist.

```toml
[transport]
http_base_url = "https://masc.example.org"

[keeper_oauth]
registration_name = "MASC"
callback_path = "/api/v1/keepers/oauth/callback"
login_window_sec = 600
request_timeout_sec = 10.0
user_agent_product = "masc"
cimd_enabled = true
cimd_name = "MASC"
cimd_path = "/oauth/masc-client.json"
cimd_loopback = true

[mcp_client]
client_name = "MASC"
client_title = "MASC"
user_agent_product = "masc"

[official_clients]
client_name = "masc"
client_title = "MASC"
```

`[mcp_client]` sets `clientInfo.name`, `clientInfo.title`, and the HTTP
`User-Agent` product token (`<product>/<version>`) sent on outbound MCP
connections (`initialize`, stateless `_meta`, and HTTP headers). `[official_clients]`
sets `clientInfo` for ACP and Codex app-server hosts. Restart the server after
editing. With the example settings, a signed-out
GET of `https://masc.example.org/oauth/masc-client.json` must return HTTP 200
and JSON with that exact URL as `client_id`. Check the proxy for redirects or
a sign-in page. With no public HTTPS DNS origin or with `cimd_enabled = false`, the
document route returns 404. Local-only installs can still use saved apps or DCR.

The document advertises the configured public callback. With `cimd_loopback`
enabled it also lists the local callbacks and port when the listener supports
loopback. Set it to `false` to publish only public callbacks. Custom paths use
the `/oauth/` directory, a JSON filename for the document and a separate
non-JSON path for the callback. Update any saved apps' redirect URLs before
changing `callback_path`.

**자동** uses the document only when the issuer advertises
`client_id_metadata_document_supported`, allows a public client and the
current redirect URI is listed. No registration request or client secret is
needed. Consent still uses PKCE S256. The consent window begins after
discovery and any registration. Renewal and revocation keep using the original
identifier and verify the bound authorization server `issuer` (fail-closed if
discovery later names a different issuer). If a provider rejects MASC's public
CIMD document with `invalid_client` on the callback or token exchange, MASC
records that rejection for the current CIMD URL under
`.masc/identity/cimd-rejected/<provider>.json` and automatically falls back to
dynamic registration (DCR) on the next login attempt; disconnecting clears the
marker. A rejected authorization ends the attempt.

A provider that cannot read the document at all (for example, a firewall in
front of MASC challenges the provider's fetch) stops on its own authorize page
and never sends the browser back (RFC 6749 §4.1.2.1), so MASC cannot see the
refusal. The login start answer says which client it names: `client` is
`document`, `registered` (with `registration_client_name`) or `operator_app`.
While a `document` login waits, the dashboard login panel shows
**앱을 등록해 다시 로그인**. It sends `POST
/api/v1/keepers/oauth/client-document-refused` (admin) with
`{"keeper","provider","attempt_id"}` and an optional `account`, which writes
the same marker, then starts the login again with DCR. The route answers 409
for an attempt that is not waiting, one that did not use the document, and a
provider without a registration endpoint. The marker covers every Keeper of
the install for that provider: until it is cleared, each login registers a
new app with the provider. To undo a mistaken report, delete
`.masc/identity/cimd-rejected/<provider>.json`; a disconnect also clears it,
but deletes that Keeper's tokens too.

## Figma and other remote MCP clients

In Keeper settings, open **Figma → 지원 클라이언트 설정**.
Pick a [client supported by Figma](https://developers.figma.com/docs/figma-mcp-server/remote-server-installation/)
and copy its configuration. For other remote services use **다른 앱에서 MCP 설정**.

- For Claude Code or Codex, run the copied command in the terminal where you
  use that client. Authenticate from `/mcp` in a new Claude Code session or
  follow the Codex prompt when adding the server.
- For a new Cursor or VS Code `mcp.json`, paste the whole document. In an
  existing file, copy only the `figma` property into Cursor's `mcpServers`
  or VS Code's `servers` object. Keep any other entries.
- For another supported client, select **서버 URL** and paste it in the remote
  HTTP server settings. Some services require a separate OAuth client and
  the callback URL of the app that will sign in.

Review the account and permissions in the selected client. After consent, check
the Figma identity with `whoami`. The grant stays with that client.

A Keeper that connects directly registers under `Claude Code`, the name
[Figma's provider file](../config/identity/figma.toml) declares, because Figma
admits only the names of clients in its catalog. That declaration is the one
exception to the name rule under "Publishing MASC client metadata". Figma
documents no allowance for a client that borrows the name. A refused name ends
the login there.
`MASC` stays as the second name. Request it through Figma's waitlist form with
**클라이언트 등록 신청** in the Figma row, then pick `MASC` at login once it is
admitted. Changing the external setup example has no effect on Keeper login. If
you have an approved app, file it under **앱 설정**.

When diagnosing a connection, check public OAuth metadata, client registration,
user consent and tool discovery separately. A public metadata response does
not imply that the application is admitted.

### Edit the examples copied to other apps

The order of `[[clients]]` in the [dashboard configuration](../dashboard/config/remote-mcp.toml)
sets the menu order. Give each entry a unique `id`, a `label`, a `help` message
and a copy `format`. Rebuild the dashboard after editing the file.

- For `command`, put the executable and its arguments in `argv`. Include
  `{provider}` and `{url}` once each as separate arguments.
- For `json`, set `section` to the object that holds the server entries.
  Set `transport = "http"` to include `"type": "http"` alongside the URL.
- For `url`, the clipboard receives the public MCP address alone.

For services that require client approval, add a `[catalogs.<provider ID>]`
table with a `notice`, a `guide_url` for the official instructions and a
`request_url` for the application form. Use public HTTPS links for both.
The browser receives these settings. Keep secrets and tokens out of the file.
The provider declaration below supplies the name Keeper registers.

### Registration names on remote servers

As in the [Hermes HTTP server guide](https://hermesagent.com/docs/user-guide/features/mcp#http-servers),
`oauth.client_name` names the application being registered for a server.
Choosing **새 등록** explicitly requests a new client with the declared name
and scopes for this login, even if a saved app or CIMD is available.
The saved app stays intact. A successful login
replaces the connection for that account.

Send `provider` and optionally `oauth.client_name` to
`POST /api/v1/keepers/<keeper>/oauth-login`. Only names in the provider's
`registration_client_names` are accepted. A new registration returns
`registration_client_name` with the consent link. A refusal ends that attempt
without trying other names.

## The ones needing an app

Copy the exact **redirect URI** from the app setup panel. The default is

```
<this server's base URL>/api/v1/keepers/oauth/callback
```

Then hand over the id and secret:

- Dashboard: `앱 설정` on that service's row
- Directly: `POST /api/v1/keepers/oauth/client`
  `{"provider":"slack","client_id":"…","client_secret":"…"}`

This belongs to the whole masc, not to one Keeper, so it is entered once. The
answer says whether a secret is on file and never what it is.

A service that signs in without an app has no `앱 설정`, and masc refuses an app
for it. GitHub as shipped is one, and so is Figma Desktop. To use an app of your
own for GitHub, copy [its declaration](../config/identity/github.toml) to
`.masc/config/identity-overrides/github.toml` and set
`credential_source = "oauth_exchange"` in the copy. GitHub's row then has
`앱 설정`. A Keeper that was already attached through `gh` has no login with your
app yet: press `해제` on its GitHub row, then connect it again.

**Nine Google Workspace services share one app per account.** File a web
client once through Gmail, Drive, Docs, Sheets, Slides, Calendar, Chat,
Contacts (People API) or Tasks. Each service still asks for its own
permissions the first time you connect.

**With several Google accounts** each account gets an app of its own. An app
made on the personal setup page signs in only the Google account that made it;
another account is refused with `client_user_mismatch`. Make one on that page
while signed in as each account, and enter it with the app form's `계정`
(account) field set to the name the Keeper uses for that account. Through the
API that is
`{"provider":"gmail","account":"work","client_id":"…","client_secret":"…"}`.
One Keeper can hold several of them: see
[Several accounts of one service](#several-accounts-of-one-service).

- An account with no app of its own logs in with the `default` account's.
  Google requires a saved app under one of those accounts.
- A login records the app it used, and renewal and revocation use that app.
  Entering a `work` app later does not cut off a `work` login made with the
  `default` app; log in as `work` again to move it to the `work` app.
- An account name means the same app across this masc. Two Keepers that both
  name an account `work` log in with the same `work` app, so both must be the
  same Google account.
- Each account chip in a Keeper's settings says whether that account logs in
  with its own app (`자기 앱`) or the `default` account's (`default 앱`).

### In order

**0. Settle the callback URL first**

With the default `keeper_oauth.callback_path`, use

```
<this masc's address>/api/v1/keepers/oauth/callback
```

For ordinary services, masc builds the callback on the address your request
arrived on: opening the dashboard or TUI on `http://127.0.0.1:<port>` uses
`http://127.0.0.1:<port>/api/v1/keepers/oauth/callback` even when
`transport.http_base_url` of `runtime.toml` names a public tunnel, while opening the public `https://`
address uses that public callback. Without a live request context,
`transport.http_base_url` decides the base URL (or the bind address when unset).
The app-setup drawer shows the exact callback URL for that provider.

**Slack prefers the configured HTTPS callback.** If none is available, open
the dashboard on this machine using `http://127.0.0.1` or `http://localhost`.
Slack distinguishes those hosts. Copy the exact callback including the port
and path. Calendly still requires HTTPS. For remote access set
`[transport] http_base_url` of `runtime.toml` to an HTTPS address that
reaches this server.

**1. Slack**

Use the official [Slack MCP server](https://docs.slack.dev/ai/slack-mcp-server/)
at `https://mcp.slack.com/mcp` via Streamable HTTP. Slack requires a fixed
app identity and confidential OAuth. It does not support dynamic client
registration. The user's MCP login and the Keeper's bot installation grant
separate access, even when they use the same Slack app. Connecting MCP leaves
the bot's owner and guests in place. If the guest list is hidden, check the
MASC account used to register the owner in **내 프로필**. Compare account IDs
across local and public dashboards. Two admins can both appear as Operator.

Use a registered operator Keeper with MASC tools enabled. The turn builder
offers attached MCP tools only in that mode. Personal Keepers have Board
reads only. A saved account or a successful app login does not change the
Keeper's tool permissions.

1. On the target Keeper, `keeper_identity_link(provider="slack")` gives the
   signed-in dashboard page with Slack opened under **서비스 로그인**.
   Only give out the dashboard link. An admin can also reach it through
   **Keeper → 설정 → 서비스 → 서비스 추가 → Slack**.
   If the default app is ready, choose **Keeper 연결** and authorize the
   intended Slack account. If an app is missing or needs repair, open
   **앱 설정**. When only named apps are ready, choose the **Keeper 연결**
   button for the intended account. With both a default and named apps,
   use **다른 계정·공유** for a named login. The flags `app_required` and
   `client_secret_required` describe the provider's requirements. The Keeper
   does not inspect credentials. Missing app credentials stop the login before
   discovery and consent.
2. Create or reuse an internal or Marketplace app in [Slack app settings](https://api.slack.com/apps).
   Follow [Slack's harness setup](https://docs.slack.dev/ai/slack-mcp-server/connect-to-harnesses/)
   and enable **Agents → Slack Model Context Protocol (MCP) Server**.
3. In **OAuth & Permissions**, add the needed **User Token Scopes** and
   paste the exact callback in **Redirect URLs**. Press **Save URLs** and
   reload the settings for the app shown on Slack's consent screen. Keep
   any owner-link callback already in use. For public message search,
   public threads, file search and file reads, the corresponding starting set
   is `search:read.public channels:history search:read.files files:read`.
   Add `search:read.users` for people search and `users:read` for profiles.
   Leave out capabilities you do not need. Private channels, DMs, email
   and writes have separate [scope requirements](https://docs.slack.dev/ai/slack-mcp-server/#oauth-scopes-needed-on-user-token-for-different-tools).
4. Copy the Client ID and Client Secret from **Basic Information** into the
   **앱 설정** form. Enter the selected scopes, space separated, and press
   **공용 앱 저장**. A new app with no scopes requests the advertised set.
   For the same account and Client ID, an empty scope field retains existing
   restrictions. Choose **서비스가 공개한 전체 권한 요청** to remove the restriction.
   A blank secret keeps the stored secret. A different ID needs its own secret. Incomplete updates
   leave the previous registration in place. Saving the app only prepares
   sign-in. Press **Keeper 연결**, verify the workspace, account and consent
   screen, then authorize.
5. On the next turn check `keeper_identity_link(provider="slack")`.
   `catalog.status` distinguishes disabled, empty, unreadable and filtered
   catalogs. For `offered`, `catalog.read_tools` contains profile-selected
   model names. A partial catalog means some accounts or schemas were unusable.
   A live read is still needed to check authority. Ask for one public thread
   you can verify, then compare its channel, timestamp and attached file ID.
   Use the exact model name from the turn, e.g. `slack_slack_read_thread`
   for the remote `slack_read_thread`. See the [Keeper workflow](../skills/slack-keeper/references/mcp.md).

On upgrade, check any `.masc/config/identity-overrides/slack.toml` against
the shipped declaration. Overrides take precedence. The installer updates
the bundled `slack-keeper` Skill. When installing a binary manually, use that
binary's `masc init --skills-only --base-path BASE` and restart with the same
build. Startup alone leaves existing Skill trees in place, and locally edited
packages need [review before replacement](guides/builtin-skill-updates.md).

For a profile with `keeper.tools.attached_allow`, keep its existing entries
and select the exact prefixed names the connected account offers. A public
search followed by a thread and a file can require
`slack_slack_search_public`, `slack_slack_read_thread` and
`slack_slack_read_file`. A filtered catalog describes the Keeper profile.
It does not mean the account needs a broader Slack grant.

Check the Keeper's Patchbay `[[outside_text]]` rules before enabling private
search. The reads listed in `config/identity/slack.toml` count as
`sends_to_network`. A rule whose `ask` contains only `writes_outside` will
no longer prompt for those reads. Include `sends_to_network` in that rule
if you require approval. This also applies to other network reads covered
by the same rule. The declaration grants no Slack scopes.

**Repairing an app**

When an account uses the default app, **다시 로그인** opens **default**
if that app needs repair. Check the account name before saving. A missing
secret can be filled in while keeping the same app's scope restrictions.
If MASC cannot read the app file, it cannot preserve any fields. Enter the
new Client ID and Client Secret, then enter specific scopes or explicitly
select **서비스가 공개한 전체 권한 요청** and choose **공용 앱 교체**.
This changes the shared registration. Choose **Keeper 연결** or
**다시 로그인** separately to authorize the account.

**2. Google Workspace personal setup**

1. Open the Keeper's **Settings → Services** and select **App settings** on any
   Google service. Choose the account alias first. Changing accounts clears the
   app fields.
2. Open [Google personal setup](https://developers.google.com/workspace/guides/configure-mcp-servers)
   from the form. Choose **Web application**, copy the exact Callback URL into
   **Authorized redirect URIs** and check **Use this client for an AI-powered agent**.
   Expand **앱 만들기 전체 단계** for the detailed steps.
3. Download the web client JSON when you create the client. Select it with
   **Google OAuth JSON 불러오기**. The browser checks the redirect URL and fills
   the ID and secret locally. It never uploads the file. Desktop and service
   account files are rejected. Manual entry is available if you have no file.
4. Press **공용 앱 저장** or **앱 저장**. An import with untouched scopes preserves
   existing restrictions for the same account and client ID. New apps with
   no scopes and **서비스가 공개한 전체 권한 요청** request all permissions
   published by each service. A custom scope list applies across the account's Google
   services. Review the permissions when connecting each service.
5. For an existing project adding [Google Tasks](https://developers.google.com/workspace/tasks/guides/configure-mcp-server),
   enable `tasksmcp.googleapis.com`. Try `list_task_lists` after connecting.
   Sending Chat messages also requires Chat app configuration.

**3. Asana**

1. Open the Asana Developer Console at `app.asana.com/0/my-apps` and create an **MCP app** (not a standard API app).
2. Add the callback URL shown in the `앱 설정` drawer (local loopback or public `https://`) under OAuth Redirect URLs.
3. Under **Manage distribution**, allow the Asana workspace(s) the Keeper will use.
4. Enter both the Client ID and the required Client Secret in `앱 설정` on the Asana row, leaving OAuth Scopes blank (so masc requests Asana's published `default` scope; granular scopes are rejected on MCP apps).
5. Press Asana to connect. Keepers previously attached to Asana v1 must connect again after saving the v2 app.

## Once attached

Tool names read `<service>_<original name>`, so fetching a Jira issue is
`atlassian_getJiraIssue`. Two services using the same name do not collide.

A service's tool that says to load a skill, or to read a `skill://` address,
means `keeper_identity_resource`. Pass `provider` (the prefix of the
service's tool names, such as `figma` in `figma_get_metadata`), `action`
`read` and the `uri`, or `action` `list` for every address the service
publishes. The Keeper has to be attached to the service, and its profile
has to keep at least one of the service's tools. A read changes nothing on
the service, so it asks for no approval. A document too long to show whole
is stored, and the Keeper reads the rest from its marker with
`keeper_artifact_read`.

### List Figma folders and files

Figma's MCP server has no tool that lists a team's folders or files. Its REST
API does. A Keeper reads that API with `keeper_identity_rest`, and does not
have to be attached to Figma.

1. Make a personal access token in Figma's settings, with the scopes
   `folders:read` and `file_metadata:read`.
2. In the Dashboard's Keeper settings, open `시크릿`, leave the scope on this
   Keeper, and store the token under the name `FIGMA_API_KEY`.
3. Give the Keeper the team's address and ask for the list. The team ID is
   the number after `team` in the address of the team's page.

| Read | Takes | Returns |
|---|---|---|
| `list_team_folders` | `team_id` | The folders at the top of the team |
| `list_folder_folders` | `folder_id` | The folders directly inside a folder |
| `list_folder_files` | `folder_id` | The files directly inside a folder |
| `file_metadata` | `file_key` | A file's name, its folder, when it was last changed, its address and its version |

These only read, so they normally ask for no approval. A Patchbay
`[[outside_text]]` rule that asks about `sends_to_network` asks about them
too. A list holds the folders and files the token's owner can see. Figma also
sends the address of a preview image and the people who made or changed a
file; masc does not hand those to the Keeper. A token in
the shared secrets is used only when that Keeper's commands receive it. A
`remote_ssh` Keeper receives it when its endpoint's `env_allowlist` has the
name. Another service is read by the same tool once its declaration has a
`[rest]` table.

Readers with access to private tool details can view result cards in Keeper
chat and the tool inspector. Supported searches and lookups include Confluence
pages, Jira issues, Atlassian Rovo search results, GitHub issues and pull requests,
and Google Drive files. A linked title opens the item in a new tab. Expand the
sections below the cards to see more matches or the original result.

Open a tool in chat history to load its recorded result. When MASC splits a
long record into parts, service cards appear after the last part loads.
Failed or unrecognized results keep the original viewer. Viewing a result
never runs the remote tool again.

**View here** (여기서 보기) expands the returned text and fields for that item.
If a search returned only an excerpt, that is all you can read here. A link
such as **Open in Confluence** appears when the response provides a verifiable
destination. **Wide view** (넓게 보기) preserves the current table filter or
document page. Press Esc to return.

### Reading connector activity and decisions across Keepers

Open **커넥터 타임라인** directly below **Keepers** in the Dashboard
sidebar. Look for the clock icon when the sidebar is collapsed. On mobile, open
**More → 커넥터 타임라인**. You can also press **⌘K** or **Ctrl+K** and search
for `connector timeline`, or bookmark `#/keepers?view=connectors`.

**피드** opens first. It shows what Keepers did in connected services as posts.
A post is one finished turn: the Keeper's last words, the services it used, and
what it worked on, such as a pull request, a Jira issue, a Confluence page or a
mail conversation. Turns woken by the same schedule, Task or board post make one
thread. The list shows each thread once, with its latest post.

- **타래 보기** opens a thread where you stopped reading, or at its last post.
- **이어지는 일** lists the pull requests and issues that two or more loaded posts
  worked on. Select one to read those posts across threads and Keepers. Pages and
  mail conversations are only counted there, since a call holds no title for them.
  Open one from a post.
- **승인 요청** beside a service counts the calls that went to an approval, not to
  the service. A call sent after the approval does not appear in the feed.
- Select a face above the posts to read one Keeper.
- **여기까지 봤습니다** marks where your last visit ended. The browser remembers the
  place. **모두 본 것으로** moves it to the newest post.
- **기록** on a post opens the calls of that turn.

The feed holds no Slack or Discord conversation. Those are under **기록**
(`#/keepers?view=connectors&mode=records`), which lists every call, message,
question and decision one by one. The rest of this section describes that list.

Use **내 계정** for your own Keepers’ calls, messages, questions and decisions.
Bookmark `#/keepers?view=connectors&mode=records&scope=personal` for this view. Members
see call summaries. Admins can switch to **서버 전체** for operator Keepers,
their own Keepers and shared server events. Other users’ private Keepers stay
outside this view.

#### Open a Task's records and compare simultaneous events

1. On a Task, select **커넥터 타임라인** to list only its records. **내 보기로**
   restores your previous filters. To follow one pull request or Jira issue
   across turns, use **이어지는 일** in the feed.
2. In **열 나누기**, select **Keeper별**, **계정별** or **서비스별** to compare
   simultaneous events. **계정별** groups by owner. The server view also offers
   **실행 계정별**, based on the current runtime login, which can change over time.
   Approvals matching an attached tool on that Keeper appear under its service.
   Gate entries without a recorded service or a matching attachment stay under **Gate**.
   Verified service and operation names stay searchable after disconnection.
   **대기** counts all pending requests matching the column's filters. Select
   it to reveal the first one, even beyond the current page.
3. Choose 1 second, 1 minute, 10 minutes or 1 hour under **시간축 단위**.
   Events in a time window share a row. Empty intervals collapse. Use each
   timestamp to check elapsed time. Select **필터 접기** for more space or
   **한 열** for a single chronological list. With several columns, the colored
   dot marks the latest event's time.

#### Respond and check the outcome

- Select **응답 대기** for pending requests and **이전 보기** to return. In
  AskUser, choose one or more options, enter text where offered or select
  **건너뛰기** to record a skip. Respond to every question and press **답변 보내기**.
  Draft answers disappear when you leave the view or switch accounts.
- Use **결정** for answers, withdrawals, approvals, denials and timeouts.
  Expand **질문과 선택 보기** to see choices or skips. For typed answers, only
  the fact that text was entered is shown.
- Review the request arguments before approving a tool. For a verified
  connector request, check the destination and individual fields. Expand
  **Raw request** (`요청 원문`) to inspect the full masked input, including the tool schema.
  The server masks sensitive fields in Gate requests and shows a masking notice.
  Authorized deciders can click **Show sensitive values** (`민감값 표시`) to
  inspect the original input; other readers never receive the original.
  Authorized admins act on a Gate request. Rejection requires a reason.
  **Send preview** (`전송 전 미리보기`) for a Slack post shows the channel, message and
  explicit connection account if present. Named mentions keep their destination
  IDs. For blocks or attachments, review all the arguments.
  Check the tool call separately to verify execution.
- Open **조회 범위 보기** to check the Gate history window and omissions.
  Tool decision history starts when recording is enabled. A full queue or a
  failed write can leave gaps. Select **이전 도구 결정 더 보기** for an older page.

In columns, GitHub pull requests show the title, status, file count and lines
added and removed first. Select **세부 정보** for authors, reviewers, branches,
the description and code changes. An external link icon appears when the recorded
browser URL matches the repository and PR number. Select the title to open
GitHub in a new tab. **넓게 보기** also shows the full result.

When a result includes multiple states or log levels, the strip above the cards
shows counts and proportions for the received page. Select a state such as
Datadog **Warn** to open its rows in a table. Select **필터 해제** to restore
the full page. Keyboard focus moves to **필터 해제** when you filter, then
returns to **표** when you clear the filter. If only one item remains, focus
returns to its result.

#### When a connected tool asks for more input

1. Select **응답 대기** and find **MCP 입력** in the service column. Check the
   server and connected account. Expand **호출 내용** to inspect the call.
   The connected service supplies the questions. Keep passwords, payment
   details and tokens out of these forms.
2. Fill in the starred fields and press **응답 보내기**. **제외** omits an
   optional field. **빈 값** sends an empty string and **선택 없음** sends an
   empty list. Zero and **아니요** also send explicit values. For a group of
   questions, use **이 질문 거절** to decline one and send the rest together.
3. **거절 전달** sends a decline to the service. **여기서 중단** stops waiting
   without sending a reply. Earlier effects can remain. If the request asks
   only whether to continue, **이어서 실행** resumes that operation.
4. A receipt confirms that MASC recorded the answer. Look for the next question
   or check the tool call for the final outcome. If a receipt is missing,
   refresh the timeline and check the original record before starting another
   operation. Starting the same work again can duplicate its effects.

The host must be able to verify the attached account. This flow supports
[MCP forms](https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation)
and explicit [continuations](https://modelcontextprotocol.io/specification/2026-07-28/basic/patterns/mrtr).
SSH-delegated logins and URL mode are outside its scope. Drafts survive changes
of filters or columns in memory on this screen. The original deadline remains
in force. A restart, changed connection or answer from another tab can close
a request.

#### Check a connection without sending a message or running a tool

Open **Settings → Messengers & webhooks** (`#/settings/connectors`) and select a messenger.
The tiles show current status. Once the messenger has carried something,
**최근 수신** and **최근 발신 확인** show the recorded inbound messages and
confirmed outbound deliveries. Passive observations,
unconfirmed sends and past failures have separate labels. Refresh to read
the latest records. Administrators see the Keepers they may read. Members
see their own Keepers.

Select a receipt timestamp in Settings or the timeline to open that record
at the top. Choose **이전 수발신 더 보기** for older records from the same
source. Chat history uses the recorded Keeper, service, tenant and room
label. Webhook history follows the same installation and binding. MASC
leaves unknown labels unresolved and checks access on every page.

For CloudEvents this view uses receipt time even when the timeline shows
the event's occurrence time. **내 타임라인으로** restores your saved filters
and Webhook visibility.

When you follow a messenger's **타임라인** link or filter for a messenger,
MASC reads past a page of Webhooks to find earlier chat activity. This also
works for a saved Slack workspace or Discord server. Clear the filter to
resume the original list.

| Question | Where to look |
|---|---|
| Can the bot authenticate? | An administrator with write access can choose **봇 계정 점검** in Discord, Slack or Telegram. In Slack select the Keeper whose app to check first. Check the actual delivery history separately for a specific channel. |
| Can the Mac prepare to read iMessage? | **DB 점검** prepares the incoming query without reading message contents or checking sending permissions. For an access failure check the database path and Full Disk Access for the app running MASC. |
| Did a Webhook arrive? | Open **커넥터 타임라인** for its receipts, confirmed deliveries and problems. You can inspect them without replaying an event. |
| Which MCP account responds? | In the connector timeline's **서비스**, select a Keeper and search by service. Choose **계정별 점검** and press **목록 점검** on one account. The browser remembers an explicit Keeper filter per workspace and signed-in account. |

Administrators with write access can check operator Keepers and their own
Person Keepers. A Person Keeper shared by someone else for reading is excluded.

**켜짐** means the service is enabled. A check compares the saved tool names
at the time of the check with the complete list the server returns. Counts
can match even when the names differ. The check leaves credentials and the
saved list unchanged. Use **계정 설정** and **갱신** to update that account.
**실제 호출 기록** shows successes and failures for this service among the
Keeper's last 50 tool calls. Those records lack an account identifier, so
they cannot establish permission to run a tool under a particular login.

#### Subscribe to changes at a connected service

1. As an administrator, open **서버 전체** and choose **변경 구독**. Select an
   enabled operator Keeper, service and connected account. Each Keeper and
   service has its own account aliases.
2. To follow individual resources, expand **개별 리소스도 받기** and enter the
   URIs supplied by the service, one per line. Keep credentials out of these
   identifiers. Press **구독 시작** to send the selection to that service.
3. Check **수신 중** for the tool, prompt and resource lists the service
   accepted. Resource numbers refer to your nonblank lines in order. You can
   follow multiple accounts at the same time.
4. Close the dialog and select **변경 알림** to see changes by receipt time.
   Click an account to filter by Keeper, service and account. **중지** stops
   delivery. Use **지우기** on a stopped subscription to clear its history.
   Starting it again also clears that account’s previous observations.

Each subscription lasts only while this timeline is open. It keeps the latest
50 changes per account in memory. Reloading keeps the filters and drops the
subscriptions and observations. Use **구독 설정 열기** to confirm the account
and start again. The server must support notifications and the host must be
able to verify the login. A disconnected interval has no replay.

A notification reports that a list or resource changed. It never calls a tool
or reads the resource body. Open the service settings to refresh a tool list.
To trigger a Keeper for a new message or issue, set up a webhook from **연결 추가**.

#### Admin connections and coverage

Open **연결 추가** and search for a service or a device. From any screen,
press **⌘K** or **Ctrl+K** and search for `add connection` to reach the same
dialog. Its address is `#/keepers?view=connectors&setup=add`. For example, use
**메신저** to talk with a Keeper in Slack, **외부 도구** to let an operator
Keeper search messages, or **Webhook** to receive events or send results.
Choose the Keeper before opening tool settings. Read-only sessions cannot add
connections.

A Webhook or device choice takes you to **대상 설정** in Patchbay. Review the
installation, direction and target. For example, select GitHub, inbound and a
Keeper to preview the route and patch name before saving. **모듈만 저장** leaves
the cable for later. Device events also require a running bridge on the host.
Check key registration and wiring separately after saving. **테스트 신호 보내기**
can trigger real work on an enabled patch.

The timeline includes attached services on the workspace roster for Keepers
whose private tool history you may read. A switched-off service is marked
**현재 꺼짐**. Detaching it removes its calls from this view once the list of
connections refreshes.
Switching a service on or off keeps the current filters and history window.
The admin Dashboard reads the roster in pages of up to 200 names. If the
workspace or membership changes between pages, use **다시 불러오기** to start
again. **Keeper 목록 일부** means the server cannot provide the next page
or some rows were unreadable. The timeline then covers the returned Keepers.

- Select one or more **Keepers** and **services** together. Click a Keeper
  or service name on a result to narrow to that single choice. After picking
  several items, use **완료** to start at the first matching result. If one service
  has multiple operations, choose an operation to focus on it.
- Use **범위** to follow selected workspaces, projects, Webhook installations
  and Tasks together. A row matches any selected scope, then the other
  filters narrow it further. Click a scope on a row to isolate it. Project
  labels use explicit GitHub owner/repo, Sentry organization/project or
  Atlassian site and Jira project keys. For `OPEN-42` on `studio.atlassian.net`,
  choose `studio` for Jira and Confluence activity across that site or `OPEN`
  for just that site's project. A hostname, site prefix and site URL share
  a filter. Opaque cloud IDs stay separate. The timeline does not infer
  projects from search expressions or result previews.
  **Task 열기** follows the recorded Task ID.
- **목록** keeps results folded until you select **결과 보기**. **상세** brings
  the cards back. **기간** includes a local hour chart. Selecting 09 shows
  09:00 through 09:59 on each selected date. The bars cover loaded activity
  matching the other filters and exclude rows without a timestamp.
- Dates and ordering use the local time of the recorded tool call. Switch
  **최신순** to read oldest first. A document's edit date or message timestamp
  appears inside its card. A successful lookup can still report a failed
  deployment or test.
- Search Keeper, service or operation names. **대화 열기** opens that Keeper's
  chat. **필터 초기화** clears the search and filter selections.
- On narrow screens, open **필터** beside the search box to select dates and
  operations. **조회 범위 보기** shows how much history is loaded.
- This browser remembers filters, order, layout and Webhook visibility by
  workspace and account. It excludes search text and result bodies. Relative
  periods such as **최근 7일** are recalculated on the next visit. A link opens a
  temporary selection. Choose **내 보기로** to return to your saved filters.
- Switch **Webhook 모두** to **Webhook 문제만** to keep rejected inbound events,
  unsent deliveries and unconfirmed sends. **Webhook 숨김** omits Webhooks before
  the server selects the latest receipts. Both options leave trigger execution
  and delivery unchanged. Opening activity directly from a Webhook connection
  includes its successful receipts as well.
- The first read checks each Keeper's most recent 50 tool calls. Use
  **이전 호출 50건 더 확인** to extend the window up to 200 calls per Keeper.
  Date filters operate within that window. Expand the coverage notice to see
  Keepers with gaps or failed reads and choose **새로고침** to try again.
- Results load as they approach the viewport. Use **이어서 불러오기** for paged
  responses. Once complete, supported results get a dedicated view. Other
  operations keep the recorded output under **결과 원문**.
- If the same execution is pending or has no retained trace, **호출 기록 미리보기**
  shows the available log excerpt. **다시 확인** replaces it when the original
  becomes available. **저장 참조** reports the size of a separately stored
  response. Expanding it shows the recorded reference only.

### Reading webhooks and channel messages together

**전체** interleaves calls, receipts, patches and decisions by time. Choose
**수신** for inbound traffic or **발신** for outbound traffic, then choose a
service. For example, **발신 → Webhook** shows installation and binding names
and the HTTP status when available. Search a channel name under **수신 → Slack**.
Use **도구 호출** to return to just the tool result cards.

- Select **패치** to see three kinds of entries for each saved cable. Every
  entry shows the current wiring. Filter by patch ID in **범위** or follow
  **패치 열기** to the current patch.
  - **마지막 신호** sits at the cable's newest delivery.
  - **Keeper 큐에 남음** counts the events the cable put in Keeper queues that
    are still there, at the time the oldest one arrived. Once the turn that
    received them ends, they leave the queue and the next refresh drops the
    entry.
  - **전하지 않음** counts, for each fault, the events the cable could not
    deliver, at the time it last happened.
  - These entries do not establish receipt or completion.
- In **Settings → Messengers & webhooks**, **Timeline** (`타임라인`) in the service's messages card
  (`…에서 주고받은 글`) opens the history of the chosen service. **활동 보기** on a messenger
  in Keeper settings shows only that Keeper's records. Choose **도구 호출 기록** there to follow one
  Keeper's tool calls across services.
- From a Webhook binding, **활동 보기** shows records matching both its
  installation and binding ID. Use **이전 수발신 더 보기** to load older pages
  or **필터 초기화** to return to all activity.
- As an admin, follow **Webhook 설정** on a receipt to the installation's
  current declaration. You can also select an installation under **Lanes → Add-ons**
  before it has any activity. **Webhook 설정** shows the saved inbound and
  outbound binding counts, names, outputs and actions. Choose **TOML 열기**
  to edit `[[webhooks]]`. The server applies the file on its next configuration
  pass. Check delivery results in the timeline and worker status in Add-ons.
  See [Connect a webhook to Patchbay](guides/lane-webhooks.md).
- When Slack workspace or Discord server IDs were recorded on receipt or
  reply, search by ID to distinguish identically named channels. Earlier
  records and posts without a known origin have no ID. Changing a current
  binding never reassigns past activity.
- Slack and Discord messages, ambient observations, replies and posts can
  appear even for Keepers without attached tools. Supported Telegram and
  iMessage paths also record activity. Webhooks with no assigned Keeper
  appear under **공용** and drop out when you select a Keeper.
- **수신됨** means MASC admitted the event. **전송 확인** means the channel
  reported success or the webhook returned HTTP 2xx. Neither confirms that
  anyone read it or that downstream work finished. Check the destination
  before retrying **전송 미확인** to avoid duplicate sends. **발신 안 됨** means
  the attempt stopped before dispatch.
- The first page covers the latest 100 receipts. Choose **이전 수발신 더 보기**
  for older records or **새로고침** for the latest page. Filters and counts cover
  loaded records. **수발신 다시 시도** retries a failed read while keeping tool results.
- Capture begins on installation. The activity index omits bodies, headers
  and URLs. Shutdown, storage errors and a full queue can leave gaps. The
  timeline never replays deliveries.

### Exploring returned results

| Result | In the Dashboard |
| --- | --- |
| Jira, GitHub and Asana work, Slack messages, Gmail or Resend mail, Notion pages | Sort multiple items in **표** (table). When a grouping field such as status, assignee or channel is available, choose **차트** (chart). Select a bar to inspect that group in the table. **필터 해제** clears the filter. |
| Notion and Asana | Inspect property values and project sections. A date or a person can have a different meaning in each Notion database, so each keeps its field name. The reader marks partial Markdown pages. Asana notes preserve the supplied formatting. |
| Gmail, Outlook, Resend | Use **여기서 보기** to read the recorded message or a labeled snippet, recipients and attachment sizes. When both formats were returned, switch from plain text to **서식 보기**. Remote images stay unloaded. The button does not contact the mailbox or change read status. |
| Google Tasks | Browse lists and tasks, see completion, due dates, descriptions and whether another page exists. The default task list ID is `~default`. |
| Google Calendar | Read timed events in the displayed time zone. All-day cards show the last included date. **일정 상세** preserves the exclusive end, guest replies and the supplied description. Open a returned attachment or follow the Meet link on an active invitation. |
| Keeper file input and output | In a chat tool card, use **서식 보기** on Markdown and **소스 보기** to return. The **편집 입력** block compares the submitted strings for Edit. It does not establish which lines changed on disk or whether the call succeeded. |
| GitHub files, descriptions and comments | Switch between **소스 보기** (source) and **서식 보기** (formatted) for a Markdown file. Read tables, quotations, task lists and code blocks. A `diff` block supports side-by-side comparison. External images and workspace embeds do not load automatically. |
| GitHub code changes | Search either path of a renamed file with **파일 찾기**. Compare old and new lines with **나란히 보기**, wrap with **줄바꿈**, or copy the selected patch with **Diff 복사**. Files without a returned patch stay in the list. GitHub MCP `get_diff` supports structured patches and user-visible MCP text blocks. Failed calls, truncated previews and bare text without audience information stay in the original viewer. |
| Google Sheets ranges and Supabase SQL rows | For Sheets, select **첫 행을 열 이름으로** if row one contains headers. Choose category and numeric columns, then a bar or line chart. Page across wide ranges. |
| Datadog metrics and logs, Amplitude series | Choose a series and switch between table, bars and lines. Missing observations leave gaps in the line. Log rows include the message and level. |
| Datadog | Review returned metrics, monitors, events or aggregate tables. Check the notice for partial results. |
| Linear, PagerDuty, Vercel and Zendesk | Check the issue, incident, deployment or ticket status and open the source when a link is available. |
| GitHub Actions | Review workflow and job outcomes. Open the step list to see the returned steps in order. Durations require both start and completion timestamps. |
| Railway, Cloudflare, Sentry and Datadog logs | Compare service, branch, environment and status. Choose a Sentry interval with the slider or arrow keys. Its UTC count is separate from the issue total and affected users. When Sentry provides an owner ID, the table keeps the selected owner even if someone with the same name joins the list. |
| Google Docs, Slides, Drive, Dropbox, Figma | Page through extracted text, browse file lists or inspect frame dimensions and solid fills. |
| Images and Keeper attachments | Open a thumbnail. Use the arrow keys to navigate, `+` and `-` to zoom, `R` and `Shift+R` to rotate, `0` to reset and fit, and `Esc` to close. The original stays unchanged. |

Counts use only the rows in this result. A notice tells you when the service
reports another page or an incomplete search, even on an empty page. The viewer
does not request further pages. Cards, tables and charts use the same masking
rules as the original JSON viewer. Charts keep missing measurements
distinct from zero. The viewer can show recorded PNG, JPEG, GIF and WebP
data or a verified MASC attachment. Remote images never load automatically.

**Jira** cards put the issue key and summary alongside status, priority,
assignee and reporter. **Confluence** shows the space, last editor, version
and excerpt when present. A title opens its source when the site is known.
Choose **여기서 보기** for headings, lists, tables and links from the recorded
body. If the Jira response includes comments, read them with their authors
and timestamps. A partial thread shows both the number of comments returned
and the total when available. Click a thumbnail to enlarge it.

**Profile photos** embedded in a result appear in both cards and tables.
Click initials marked with a camera for one remote photo or choose
**프로필 사진 보기** to load the profile photos in that result.
If a photo fails, select **프로필 사진 다시 불러오기** on the initials to retry. **사진 숨기기**
returns to initials. Your choice follows the result between cards and tables
and does not carry over to other results. Use **이미지 불러오기** separately
for remote attachments. Initials or file names remain if an image is unavailable.

**File readers** for Docs, Google Docs and GitHub can also display
public text embedded in an MCP result when no structured record is present.
Use the page controls for multiple text resources. Markdown, supported code
types and complete patches use the same readers as repository files.
Drive readers use the returned file record and keep a revision separate from the current file.
A resource link, binary handle or flattened reference alone cannot load a document.

**Slack** messages show the sender, channel, local time and reactions.
Read supported rich text blocks, lists, quotes and inline code directly.
A complete unified patch in a code block offers side-by-side comparison.
The reader keeps literal markup as text and does not look up mentions.
Open **여기서 보기** for attachments beyond the first three. The table
retains file names, links and precise UTC timestamps. **GitHub** pull
requests show authors, requested reviewers, assignees and the share of
added and deleted lines. **Drive** cards distinguish the owner from the
last editor and keep exact byte counts in details. **Notion** authors and
editors and **Asana** assignees use names and photos from the response.

When a recorded [MCP tool result](https://modelcontextprotocol.io/specification/2026-07-28/server/tools)
contains both structured data and a text copy, the card uses the structured
value once. A compatible text response can supply a card when structured
data is absent. A completed result can also include user-visible images,
including embedded raster resources. The dashboard opens those images from
the record and never follows a resource URI to fetch them. Errors, requests
for more input and unrecognized formats stay in **결과 원문**.

**Native MCP images** also work for services without a dedicated view. As an
administrator, expand a successful call in chat or open the inspector and look
for **도구 이미지**. The gallery uses images recorded for that execution and
visible to both user and assistant. A text-only model works too. The server
checks the first eight candidates and keeps each image once, up to 20 MiB
combined. A lower local size limit takes precedence.

The execution record and original images must still be available. Older calls
and separate approval replays may have no gallery. **다시 시도** retries the
stored images without repeating the external action.

For service-specific views, the recorded tool name and response shape must both match. Separately configured
tools can also supply matching results. For example, `aws_ec2_describe_instances`
shows EC2 instances, `runpod_list_pods` shows desired states, `microsoft_list_messages`
shows mail, `icloud_list_files` shows files and `daw_list_tracks` shows clips in
seconds. Spotify and Apple Music cards show supplied covers, release dates,
artists and track details. Use **표지 보기** or **썸네일 보기** to load external
artwork. A YouTube player starts only on playback. Select a listed Figma layer
to locate it in the solid-fill diagram and inspect its bounds and opacity. Playwright, ego-lite, ADB, VS Code and Xcode can supply tab,
screenshot, device, test or diagnostic records. PPT, HWP and document readers
can supply extracted text. Binary document attachments use their own page viewer.
Displaying a result grants no permissions and connects no accounts.

The Keeper saves a tool list when you attach the service. If the service
changes its tools, compare the lists under **서비스** in the connector timeline, then press **갱신**
for the account you want to update.

Tokens renew before they expire, by the margin the declaration names.

A tool the service does not mark read-only lands in the approval queue. A
service that annotates nothing puts all of its tools there, so decide the
Keeper's approval posture alongside attaching it.

### Comparing the original result with its view

Check the tool name and **결과 원문** (original result) in the inspector.
These examples use simplified responses. The same tool can return different
shapes and produce different views.

| Tool name | Example response | What you see |
| --- | --- | --- |
| `atlassian_searchConfluence` | `{"results":[{"content":{"id":"42","title":"Release notes"}}]}` | Document card with its title |
| `slack_search_messages` | `{"messages":{"matches":[],"pagination":{"page":1,"page_count":2}}}` | Empty page with a notice that another page exists |
| `datadog_search_logs` | `{"logs":[{"content":{"service":"api","message":"Slow request"}}],"nextLogId":"more"}` | Log message and next page notice |
| `datadog_search_logs` | `{"data":[{"attributes":{"service":"api","message":"Ready","status":"info"}}]}` | Service name, log message and level |
| `sentry_search_issues` | `{"issues":[{"shortId":"APP-1","title":"Timeout","count":"8","userCount":0}]}` | Count of 8 and user count of 0 |
| `googlesheets_get_values` | `{"range":"A1:B3","values":[["Day","Runs"],["Mon",4],["Tue",7]]}` | Use the first row as headers to chart runs by day. |
| `datadog_get_datadog_metric` | `{"series":[{"metric":"rate","pointlist":[[0,0],[1000,null],[2000,3]]}]}` | A time series with a gap between 0 and 3 |
| `daw_list_tracks` | `{"tracks":[{"name":"Piano","clips":[{"name":"Intro","start":0,"duration":8}]}]}` | An eight-second clip on the piano track |
| `hwp_read_document` | `{"title":"Brief.hwp","pages":[{"text":"Intro"},{"text":"Notes"}]}` | Two pages of extracted text |

**다음 페이지가 있습니다** means the external service has another page.
Ask the Keeper for the next page of that search to see more. Clearing a table
filter restores the rows already received. Loading more of the stored record
or changing the filter does not run another search.

## Several accounts of one service

A Keeper can hold more than one account of a service, each under a name of
lowercase letters, digits and `-` (1–24 characters). The first login is the
`default` account. To add another, open the Keeper's settings → **서비스**,
pick the service, press **계정 추가**, name the account and press **로그인**. The name field offers first the names that have an app filed
but no login yet. A typed name shows which app it logs in with; a name already
held logs that account in again and replaces its connection. Google asks which
account to sign in as. Once a service has
an account besides `default`, each account is a chip on the row with its tool
count and its own **갱신** (list the tools again) and **해제** (detach).

Without the dashboard, send `POST /api/v1/keepers/<keeper>/oauth-login` with
`{"provider":"<service id>","account":"<name>"}` and open the URL it answers
with.

- **One account connected.** The Keeper sees the service's tools as listed,
  and every call goes to that account, whatever its name. A call that still
  names another account (one detached since an earlier turn) is refused.
- **Several connected.** Each tool is offered once with a required `account`
  argument naming one of the accounts that have it. masc removes the
  argument before the call is approved or sent; the service never sees it.
  A tool whose own schema already takes `account` is not offered and is
  listed as unusable. A tool whose schema differs between accounts is
  offered as the most recently listed account has it; a call is checked
  against what the service lists before it is sent.
- **Approvals.** A call to any account but `default` records the account in
  its approval, so "always allow" for one account does not cover another.
  Rules granted before accounts existed are the `default` account's and keep
  matching it. An approved call runs as the account it recorded; if that
  account was detached meanwhile, it fails rather than running as another.

masc does not learn which real account a browser signed in as: the name is
the operator's word for it.

## One login for several Keepers

Each Keeper has its own login. Logging in again on one Keeper leaves the ended
login of another Keeper ended, even for the same account. When several Keepers
use one login, you log in once, and once again when it ends. Only the
operator's Keepers can be chosen.

In the dashboard this is with the service, under **서비스** in a Keeper's settings.

- Press **같이 쓰기** and choose the Keepers. A group's name chooses all of its
  Keepers. A Keeper with its own login says that this one replaces it.
- For a service that is not connected yet, press **여러 Keeper로 로그인**.
  If named apps are ready, open **다른 계정·공유**, enter the intended account
  name (`default` for the default app) and turn on **다른 Keeper와 같이 쓰기**.
  To add an account to a connected service, use the same option under **계정 추가**.
- **같이 쓰는 로그인** lists who uses a login. There you can let this Keeper use
  it (**이 Keeper도 쓰기**), add others (**Keeper 더하기**) or delete it
  (**지우기**). **해제** takes only the Keeper you are looking at off.

The terminal UI shows how many Keepers share a login and which one ended. It
has no screen for choosing them.

You can also send the requests yourself. Each needs an admin token.

- **Share a login that was made already.** Send
  `POST /api/v1/keepers/oauth/share` with
  `{"keeper":"<the Keeper that logged in>","provider":"<service id>","account":"<name>","keepers":["<Keeper to add>"]}`.
  No browser opens. A chosen Keeper that had its own login of that name loses
  it and uses this one. Without `keeper`, the request adds `keepers` to a login
  that is shared already.
- **Log in for several.** Add `"keepers":["<Keeper to add>"]` to the body of
  `POST /api/v1/keepers/<keeper>/oauth-login`.
- **Log in again.** Log in under the same name on any Keeper that uses it. The
  login changes for all of them.
- **Take one Keeper off.** This is a detach; the others keep the login. With
  `"revoke":true` it is refused, because a revocation would end the login for
  the others.
- **Delete the login.** Send `POST /api/v1/keepers/oauth/logins/delete` with
  `{"provider":"<service id>","account":"<name>"}`. It takes every Keeper off
  and deletes the login. Add `"revoke":true` to ask the service to revoke it.

`GET /api/v1/keepers/oauth/share-choices?provider=<service id>&account=<name>`
lists the Keepers that can be chosen and what each has under that name now
(`none`, `its_own` or `shared`).

The answer of `share`:

- `keepers` use the login now, and `added` came to it by this request.
- `not_added` were chosen and could not be added; `stopped` says why. They keep
  the login they had. Fix the reason and add them with `share`.
- `without_tools` were added and got no tool list. With `tools_problem`, nobody
  got one. A refresh on that Keeper fetches it.

In the answer of `logins/delete`, `keepers` are the ones that were taken
**off**. If it stops before the last one, the login is not deleted: `stopped`
says why, and `still_used_by` names the Keepers that use it as before. Send the
request again to go on.

- One chosen Keeper that is not the operator's, or that is not there, refuses
  the whole request. When that happens while you are at the service's page, the
  login is not stored, and you have to log in again.
- masc does not know which account you logged in to. Logging in again with
  another account moves every Keeper of the login to it. The page at the end of
  a login names them and does not close by itself. For a login started in the
  dashboard, the dashboard closes that page and says under **서비스 로그인** who
  uses the login and who could not be added. `oauth/attempt-status` answers the
  same under `shared`.
- A shared login of the same name for the same service is a refusal: writing
  over it would move its Keepers to another account. Add to that login, or log
  in under another name.
- "Always allow" stays with each Keeper. An approval records only the account
  name, so an old one for that name covers the login that replaced it.
- The tokens of a shared login are not among a Keeper's secrets, so its shell
  does not have them. A Keeper that uses a token in its shell needs its own
  login.
- The login stays when the last Keeper is taken off. Delete it when nobody
  needs it.

## Detaching a service

Send `POST /api/v1/keepers/oauth/disconnect` with an admin token and the body
`{"keeper":"<keeper>","provider":"<service id>"}`. A Keeper that holds more
than one account of the service names one with `"account":"<name>"`; without
it the request detaches the `default` account, and the other accounts stay.
In the dashboard this is **해제** on the service's row in the Keeper's
settings, or on an account's chip when there are several. The answer says what was removed and whether the service was
asked to revoke what it still holds. The two are different facts:

- **Stored tokens.** The refresh-token file entry and the access-token and
  expiry environment entries are deleted, and the tool catalog for that
  Keeper and service goes with them, so the next turn stops being handed
  those tools.
- **Provider revoke.** masc asks the service to forget the token only when the
  request says `"revoke":true` (the check box beside the service in the
  dashboard). Google [ends every login of a project][google-revoke] when one
  of its tokens is revoked, so the request can cut off other Keepers that
  logged in with the same app. Without it `revocation.kind` is `not_asked`.
  With it, masc posts the refresh token to the service's revocation endpoint,
  best effort, and `revocation.kind`
  is `revoked` when the service answered; `failed` when it refused or could
  not be reached, and the local deletion still stands; `not_published` when
  there was nowhere to send it or nothing to send -- the service publishes no
  revocation endpoint, or masc held no refresh token -- so the token is gone
  from here but the service may keep honouring it until it expires or is
  revoked from the service's own settings; `not_sent` when no request went
  out, with the reason: masc could not name the client the token was issued
  to, could not read the service's metadata, or the revocation endpoint in it
  is not https.

Deleting locally and revoking at the service are not the same act. A detach
always deletes; it can only *ask* the service. If the answer says `not_asked`,
`failed`, `not_published` or `not_sent` and the service must forget the token now,
revoke it from the service's own account settings.

[google-revoke]: https://developers.google.com/identity/protocols/oauth2/web-server#tokenrevoke

A detach is not the switch. The switch (`끄기` / `켜기` on the dashboard) turns
a service off for a Keeper and keeps its token, so turning it back on needs no
new consent. Detaching forgets the token, and attaching the service again
means a new consent.

## When it does not work

The message names the cause.

| Message | Meaning | What to do |
|---|---|---|
| `offers no registration endpoint` | no usable app or metadata document | check HTTPS and the callback, or save an app |
| `offers registration at ..., which is not an https:// address` | the client secret would come back in the clear, so masc does not register there | save an app |
| `could not register a client ... (HTTP 403)` | the service restricts dynamic registration to pre-approved or allowlisted clients | confirm admission for that client name, or save an approved app in **앱 설정** / `POST /api/v1/keepers/oauth/client` |
| `could not register a client ... (HTTP 404/405/501)` | the service does not support RFC 7591 dynamic registration at that endpoint | create an OAuth app in the provider console and save it in **앱 설정** / `POST /api/v1/keepers/oauth/client` |
| `could not register a client ... (HTTP 401)` | the registration endpoint requires provider authentication (an initial access token) | save a pre-registered OAuth app in **앱 설정** / `POST /api/v1/keepers/oauth/client` |
| `could not register a client ... invalid_redirect_uri` | the provider rejected the callback URL | check `transport.http_base_url`, `keeper_oauth.callback_path` and HTTPS/loopback policy in `runtime.toml`, or save an app with that callback |
| `could not register a client ... invalid_client_metadata` | the provider rejected the registration metadata (`client_name`, `scope`, `token_endpoint_auth_method`) | check the provider declaration and `keeper_oauth.registration_name` in `runtime.toml`, or save an app |
| `could not register a client ... (HTTP 429 / 5xx)` | the registration endpoint rate-limited or failed temporarily | wait briefly and retry, or save a pre-registered app |
| `publishes no S256` | the server does not do PKCE | cannot be attached |
| `could not find out where authorization lives` | the service publishes no RFC 8414 or OIDC discovery metadata (or an issuer mismatch failed RFC 8414 §3.3, or its authorization or token endpoint is not https) | check the URL and provider discovery endpoints |
| `the provider refused the exchange` | the token endpoint refused the code/refresh (e.g. `invalid_client`, `invalid_grant`, `invalid_scope`, or HTTP 403 WAF block) | follow the error detail and guidance appended to the message |
| `the callback named issuer ... / omitted the iss parameter` | RFC 9207 `iss` check failed against the discovered authorization server | retry the login; if a provider advertises `authorization_response_iss_parameter_supported` without sending `iss`, set `oauth.allow_missing_callback_iss = true` in its declaration |
| `provider rejected MASC's public client metadata document` | the provider returned `invalid_client` for CIMD | start the login again; MASC automatically falls back to DCR |
| the provider's own page says it cannot identify the app (Atlassian: `failed to retrieve client`) | the provider could not fetch MASC's client document, so it stopped before redirecting back | while the login still waits, press **앱을 등록해 다시 로그인** in the dashboard login panel |
| `this keeper logged in with authorization server ...` | the discovered authorization server `issuer` changed since login | disconnect and re-attach so tokens are never sent to a different issuer |
| `returned no refresh token` | a warning, not a failure: the service is attached, but its token expires and cannot be renewed | attach it again when it expires |
| `callback echoed a state this exchange did not send` | the approval window sat too long, or the server restarted | press it again |

## Where things are kept

| What | Where |
|---|---|
| access token / expiry | environment entries in that Keeper's secrets (the declaration names them) |
| refresh token | a file entry in that Keeper's secrets |
| app you made (id / secret / scopes) | `.masc/identity/apps/<client_group>.json` -- shared by the whole masc |
| client a login used | `.masc/identity/clients/<keeper>/<service>.json` -- stores the client and bound authorization server `issuer`; renewal and detach verify the issuer before sending credentials |
| CIMD fallback marker | `.masc/identity/cimd-rejected/<service>.json` -- remembers that the current CIMD URL returned `invalid_client` so the next login skips to DCR (cleared on disconnect) |
| a login that several Keepers use | `.masc/identity/logins/<service>.json` -- tokens, expiry and client; which Keepers use it is in `.masc/identity/uses/<keeper>/<service>.json` |
| tool catalog | `.masc/identity/catalogs/<keeper>/<service>.json` |
| detach receipt | `.masc/identity/disconnects/<keeper>/<service>.json` |
| another account's | the same with `<account>/` before `<service>.json`; its env entries end in `__<ACCOUNT>` and its refresh token file in `.<account>` |
| synced provider declarations | `.masc/config/identity/` — auto-converged from the binary on every boot (stale pre-manifest copies are overwritten; retired providers are removed) |
| operator provider overrides | `.masc/config/identity-overrides/<service>.toml` — takes precedence over shipped declarations and survives upgrades without rebuilding |

## Adding one more service

To ship a service in the binary, drop a TOML into `config/identity/` and
rebuild. To override a shipped service or add a local custom service without
rebuilding, place `<id>.toml` in `.masc/config/identity-overrides/` (override)
or `.masc/config/identity/` (custom). If you edit a managed file in
`.masc/config/identity/`, the next server boot validates and promotes your edit
into `.masc/config/identity-overrides/<id>.toml` while resetting the managed
file to the distribution copy. The file name and `id` must match.

| Field | |
|---|---|
| `id` | one path component, same as the file name |
| `label` | what the screen calls it |
| `category` | the group that **서비스 추가** lists it in: `communication`, `planning`, `documents`, `design`, `development`, `monitoring`, `data`, `customers`, `payments` or `ai`; absent puts it in the last group |
| `keywords` | other words a search finds it by, such as `["캘린더", "일정"]` for Google Calendar; absent means only `id` and `label` match |
| `mcp_url` | the MCP endpoint, https only |
| `access_token_env` / `expires_at_env` | environment entry names for the token |
| `refresh_token_file` | absolute container path for the refresh token |
| `renew_before_sec` | how far before expiry to exchange again |
| `client_group` | which app to share; defaults to `id` |
| `oauth.pre_registered` | Set `true` for a provider that only accepts a saved app. The token endpoint method determines whether the app must have a secret. Supply scopes with the saved app and omit dynamic registration names and `oauth.scope`. Defaults to `false`. |
| `oauth.client_name` | Display name for dynamic registration. Defaults to `keeper_oauth.registration_name` in runtime.toml. A top-level `client_name` is also accepted. Specify only one. |
| `oauth.alternative_client_names` | Optional list of other names for an operator to choose for a single login. Requires a default name. |
| `oauth.scope` | Optional space-separated scopes for dynamic registration and consent. Without this key, consent uses the resource's published scopes. A filed app keeps its own scopes. |
| `oauth.token_endpoint_auth_method` | Defaults to `none`. Use `client_secret_post` or `client_secret_basic` (RFC 6749 §2.3.1 HTTP Basic) to require a secret from the registration server for token exchange, renewal, and revocation. Confidential saved apps automatically negotiate `client_secret_basic` when the server only advertises Basic auth. Keep secrets out of TOML. |
| `oauth.allow_missing_callback_iss` | Defaults to `false`. Set to `true` only for providers that advertise `authorization_response_iss_parameter_supported = true` (RFC 9207) in discovery metadata but omit `iss` from the authorization redirect. A present but mismatched `iss` is always rejected. |
| `callback` | `"loopback"` selects the RFC 8252 local callback. `"https"` requires HTTPS. `"https_or_loopback"` prefers HTTPS and allows local HTTP on `127.0.0.1` or `localhost`. Omit to follow the request origin. |
| `[authorize_params]` | anything the service asks for beyond the specs |
| `[[works_on]]` | the arguments that name what a call worked on. Each `{name}` in `id` is filled with that argument of the call, and two calls whose `label` and `id` agree are about the same thing. Example: `label = "PR·이슈"`, `id = "{owner}/{repo}#{pullNumber}"`. `url` is optional, starts with `https://host/` and holds only names that `id` holds. With `opaque = true` a screen shows `label` instead of `id` |
| `read_tools` | the tools that only read, under the service's own names. A Patchbay `[[outside_text]]` rule takes a tool listed here for `sends_to_network` and any other for `writes_outside`. What the service says of its tools while it runs does not count. Write it before the tables |
| `[rest]` | what `keeper_identity_rest` can read of this service's REST API. `base_url` is an https address, `token_env` the name of the secret that holds the key, and `token_header` the header that carries it (default `Authorization`). Each read is a `[[rest.reads]]` with `name`, `description` and `path`, and each argument a `[[rest.reads.params]]` with `name`, `in` (`path` or `query`) and `description`. A read's `fields` names what is kept of a JSON answer, at every depth, and an answer that is not JSON is then dropped; without it the answer is given as it is. Only GET. Never write the key's value here. Example: [figma.toml](../config/identity/figma.toml) |
| `client_setup = "group"` | Load the shared guide from `config/identity-client-setup/<client_group>.toml` with top-level `url`, `limits` and `[[steps]]`. |
| `[client_setup]` | for a service whose app you make yourself: `url` is the https page that makes it, `limits` what an app made there cannot do. What to do on that page goes in `[[client_setup.steps]]`, in order. `look` is `type_in` (a text field: `value` or `value_from = "callback_url"`, and an optional `button`), `tick` (a checkbox), `press` (a button) or `copy_back` (`fields` brought back to masc); `field` is the page's own label and `say` the instruction. The dashboard's app form draws each step as that control |

Put all top-level keys before table headers. For example, a provider can declare

```toml
[oauth]
client_name = "MASC"
alternative_client_names = ["MASC Work"]
scope = "read"
token_endpoint_auth_method = "client_secret_post"
```

A loopback callback registers with `application_type = "native"` and a remote
web callback with `"web"`. Both use PKCE S256. Rebuild and deploy after changing
an embedded provider file. Start a fresh login to use the new settings.

A key below a table header belongs to that table.
`callback` written under `[authorize_params]` is sent to the service as an
authorize parameter, and under `[client_setup]` the file is refused.

Discovery supplies the authorization, token and registration endpoints and
the list of scopes published by the service. masc sends nothing to an endpoint
that is not https.

## See also

| Document | For |
|---|---|
| [`docs/KEEPER-USER-MANUAL.md`](KEEPER-USER-MANUAL.md) | making and running Keepers |
| [`docs/guides/sign-in.md`](guides/sign-in.md) | dashboard sign-in and Admin requests |
