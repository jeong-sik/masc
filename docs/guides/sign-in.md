# Signing in

Every MASC server is a multi-account server. Each kind of client has one way
in, and the server refuses anything else with `401`: a token from an old
`masc login --agent` or an `admin.token` file.

## Which way in

| Who and where | Run | What you get |
|---|---|---|
| You started the server; a browser on the same computer | `masc dashboard` | A browser session for 7 days |
| You, in the terminal UI | `masc` or `masc-tui` | The TUI signs in by itself |
| You, in an MCP client (Claude Code, Codex, Claude Desktop) | `masc mcp-config --client …` | A personal access token (PAT) |
| You, in scripts and `curl` | `masc login` | A session that works, in `.masc/auth/local-operator.session` |
| Someone on another computer | An invitation link, then GitHub or Google | A browser session |

You are the *local operator*: the Admin that the first start of a workspace
creates on this computer. People on other computers join through an
invitation that an Admin makes.

## The browser on this computer

```bash
masc dashboard
```

Add `--base-path` and `--port` when the workspace or the port is not the
default one. `--page patchbay` opens the Patchbay instead of the first page.

1. The command asks the kernel which server owns the workspace. It sends the
   key only to that server.
2. The server answers with a sign-in link that works once, for two minutes.
3. The command prints the link and opens it in your browser. The page signs
   the browser in and moves on to `/dashboard`, or to the Patchbay with
   `--page patchbay`.

If no dashboard appears, open the printed link yourself in Chrome or Firefox
on this computer. After two minutes, run `masc dashboard` again.

- **Safari** keeps no sign-in on a plain `http://` address. The page says so;
  use Chrome or Firefox.
- **Only from this computer.** The link works on `127.0.0.1` or `localhost`.
  Through a tunnel or another host name the server refuses it; sign in with an
  invitation there.
- **Without the command.** Open `http://127.0.0.1:8935/dashboard#/account` and
  paste the contents of `.masc/auth/local-operator.key` into the Local operator key field.

## The terminal UI

`masc` (in a terminal, with no subcommand) and `masc-tui` sign in by
themselves. They use the first of these that is set:

1. `--token <token>` on `masc-tui`
2. the `MASC_TOKEN` environment variable
3. `.masc/auth/local-operator.session`
4. `.masc/auth/local-operator.pat`

The TUI reads the local files only for a loopback address. If you pass
`--url` explicitly, also pass `--base-path` to use the workspace's files.
When the server refuses the saved session, the TUI reads the file again, since
another terminal may have signed in meanwhile. If there is no newer session and
the local server offers sign-in, the TUI gets one with
`.masc/auth/local-operator.key`.

For a remote server, sign in to its dashboard and issue your own PAT. Pass
it with `MASC_TOKEN` or `masc-tui --token`. Observer events require a
session cookie, so the TUI uses the reads available to your PAT.

## MCP clients

```bash
masc mcp-config --client codex           # or claude-desktop, env
```

The command issues a PAT to you, saves it in `.masc/auth/local-operator.pat`
and prints the configuration for the client. A PAT reads and uses tools; it
never holds Admin. The configuration for each client, including a
`.mcp.json` entry for Claude Code, is in [MCP templates](../MCP-TEMPLATE.md).

The PAT works for 90 days. `--expiring` (24 hours), `--expiry-hours N` and
`--no-expiry` change that, and `--name NAME` says what it is called. When an
earlier PAT of the same name is still open, the command says so; with
`--replace` it revokes that one once the new one is saved.

```bash
masc auth pat list            # each PAT with its status, its expiry and its last use
masc auth pat revoke PAT_ID   # the client that sends it stops working at once
```

The dashboard does the same under Account, Personal Access Tokens.

## Scripts and `curl`

**Reads** take a PAT:

```bash
curl -fsS -H "Authorization: Bearer $MASC_TOKEN" \
  http://127.0.0.1:8935/health | jq '.paths'
```

Without a credential, `/health` answers only `server`, `version`,
`account_mode` and `auth_methods`.

**Admin requests** (`/health?full=1`, Keeper directives, voice setup, settings)
take the local operator's session, as the CLI does. Send the session cookie,
the `Origin` of the server and the CSRF token of the session:

```bash
MASC=http://127.0.0.1:8935
BASE=/path/to/workspace
masc login --base-path "$BASE"   # with the server running: keeps a saved session that works, or signs in with the key
COOKIE="__Host-masc_session=$(cat "$BASE/.masc/auth/local-operator.session")"
CSRF=$(curl -fsS -H "Cookie: $COOKIE" "$MASC/auth/session" | jq -er .csrf_token)
admin_curl() {
  curl -fsS -H "Cookie: $COOKIE" -H "Origin: $MASC" -H "x-masc-csrf-token: $CSRF" "$@"
}

admin_curl "$MASC/health?full=1" | jq '.paths'
```

A session lasts 7 days. `masc login` makes another only when the saved one no
longer works. It prints no secret.

## Someone on another computer

An Admin makes an invitation in the dashboard under Account, Invites, and
sends the link. The person opens it and signs in with GitHub or Google. The
server needs an https address and a GitHub or Google login client first; see
[Setting up the account server](account-server-setup.md) and
[Invitations](account-server-invitations.md).

## Files under `.masc/auth/`

All of them are mode `0600`, in a directory only you can read. None of them
belongs in Git or in a message.

| File | What it is |
|---|---|
| `local-operator.key` | The secret that signs the local operator in. The first start of the workspace writes it, and `masc auth rotate-local-key` replaces it. |
| `local-operator.session` | The local operator's current session. The TUI and the CLI send it. |
| `local-operator.pat` | The last PAT that `masc mcp-config` issued. |
| `local-operator-link.html` | The page that `masc dashboard` opened last. Its link is dead once used or two minutes old. |
| `credential-use.json` | When each session and token last worked, and the name the program gave itself. It holds no secret and lets nobody in. |
| `slack-guest-codes.json` | The Slack guest codes that nobody has used yet: a digest of each, who issued it and for which Keeper. The codes themselves are not in it. |

## When a key, a session or a token leaks

`local-operator.key` signs an Admin in, only from this computer, and never
expires. A session works from anywhere for up to seven days. With the server
running:

```bash
masc auth rotate-local-key    # a new key; every other sign-in of the local operator ends
masc auth pat list            # the tokens stay: programs hold them
masc auth pat revoke PAT_ID   # end each one you do not know
```

Then look at what was done since the leak: Account, Access Changes in the
dashboard. An Admin can invite people and make tokens, and those stay until you
end them. For another person, an Admin ends every sign-in and token at once
under Account, Members.

## When the accounts keep the server from starting

The accounts of a workspace are in two files: the authorization log inside
`.masc`, and a store outside it, in `~/.config/masc/authz-stores/`. A server
starts only when the two agree, so nobody brings an ended sign-in back by
putting an old `.masc` in place. They stop agreeing after a move, a copy or a
restore. This says what the two hold and prints the next command:

```bash
masc auth status --base-path /path/to/workspace
```

It changes nothing, and it also answers while a server runs. The commands below
take the same `--base-path`, and need the server stopped.

| What happened | Do this |
|---|---|
| The workspace moved on this computer | `masc auth recover`. To begin a new workspace at the old path, make that folder again and run `masc auth forget --base-path OLD_PATH` first. |
| It was copied to another computer | Copy `~/.config/masc/authz-stores/` there too, then `masc auth recover`. Do not go on with both copies: a token that ends in one still works in the other. |
| `.masc` was restored from a backup | `masc auth recover --accept-head HASH`, with the hash that `masc auth status` shows. What was done after the backup is gone. Whoever you stopped or gave a permission set after it stays blocked, when the store knows of it, until you do the same again. Once you are signed in, look through the people, the invitations and the tokens. |
| `.masc` was deleted, and you want a new workspace there | `masc auth forget` |

## When it does not work

| You see | Why | Do this |
|---|---|---|
| `401` `multi-account mode refuses a legacy bearer` | An old token: `masc login --agent`, `admin.token` | Use one of the ways above. For an MCP client, run `masc mcp-config` again. |
| `401` `the PAT of the token has expired` | A PAT of `masc mcp-config` ends after 90 days, unless a flag said otherwise | Run `masc mcp-config` again and copy the new configuration into the client. |
| `401` `multi-account mode reads no credential from a query string` on `/mcp` | The address contains a token (`?token=`) | Send the PAT in the `Authorization` header. |
| `401` for `?token=` or `403` for a PAT on `/api/v1/auth/events` | Observer events require a session cookie | Sign in to the dashboard on the same origin and let the browser send the session cookie. |
| The home page `/` has no 「이 컴퓨터에서 로그인」 (sign in on this computer) card | The request did not come from this computer, the workspace has no `local-operator.key`, or the local operator is disabled or not an Admin | Open `http://127.0.0.1:8935/` on the computer that runs the server. Elsewhere, use an invitation. |
| `masc dashboard`: `no local operator key is installed`, or `the server has no local operator sign-in` | The key file is gone | `masc auth rotate-local-key`, with the server running, writes a new one. If the server then refuses the local operator, sign in with an invitation from another Admin. |
| The server stops as it starts, and names `masc auth status` | The two files of the accounts do not agree | See [When the accounts keep the server from starting](#when-the-accounts-keep-the-server-from-starting). |
| `masc dashboard`: `refused the local operator: it is disabled or no longer an Admin` | The local operator is disabled or lost its Admin role | Another Admin enables it or grants Admin again under Account, Members. |
| `masc dashboard` ends with `Nothing was sent.` | The kernel names no server of this workspace on that port | Start the server, or pass the `--base-path` and `--port` it runs with. |
| The link page: the link expired or was already used | A link works once, for two minutes | Run `masc dashboard` again. |
| The link page: the browser kept no sign-in | Safari on `http://` | Open the link in Chrome or Firefox. |
| `403` with a PAT on an Admin route | PATs never hold Admin | Send the session, as in [Scripts and `curl`](#scripts-and-curl). |
