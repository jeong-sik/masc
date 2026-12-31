(** What a route says about who may call it, as data.

    [Server_route] derives a value from the typed auth kind of a registration and
    stores it on the route, so the route table can be read without running a
    handler. *)

(** Why a route authenticates the request itself instead of using one of the
    other kinds. Each reason is a route family whose handler answers a missing
    credential on its own; the A1 baseline (2026-10-28) measured how these
    families answer without one. *)
type self_authenticated_reason =
  | Mcp_transport
      (** [/mcp] and its profiles, and the observer streams [/ag-ui/events] and
          [/events/presence]: the handler asks [Auth_gate.decide] itself and
          answers a refusal with a 401 or 403 JSON body. *)
  | Signed_addon_webhook
      (** A configured Add-on inbound binding checks its own signed delivery. *)
  | Signed_office_editor
      (** What the ONLYOFFICE server asks for one edit: the handler checks that
          server's signature over the document or the save
          ({!Office_editor.admit_read}, {!Office_editor.news}), or finds the
          trial that runs under the secret name in the address
          ({!Office_editor.Trial}). *)
  | External_oauth_callback
      (** Third-party external OAuth client callbacks
          ([/api/v1/keepers/oauth/callback], [/addons/oauth/callback]):
          browser redirects back from an external provider carrying a single-use
          state nonce bound to an earlier authenticated Admin initiation. *)
  | Websocket_upgrade
      (** An upgrade route, the sandbox terminal: the handler checks the
          credential on every request before it upgrades. *)
  | Browser_session
      (** The multi-account login routes and the routes a browser session calls
          ([/auth/...], [/api/v1/auth/allowlist], [/api/v1/auth/invites],
          [/api/v1/auth/members], [/api/v1/auth/access], [/api/v1/auth/changes],
          [/api/v1/auth/pats], [/api/v1/auth/sessions] and
          [/api/v1/auth/credentials]): the
          start and the callback of a login run before the browser has a
          session, and the others check the session cookie, the origin and,
          for a request that changes something, the CSRF token in their own
          code ([Authz_browser_request.check]), answering 401 or 403. *)
  | Person_mcp
      (** The MCP endpoint of a person on the account server ([POST /mcp],
          plan S1b): the handler judges the credential of every request by
          [Auth_gate.decide], a browser session or a scoped PAT, for the
          method or the tool that the request names. It keeps no MCP session
          and takes no caller name from the request. *)
  | Multi_account_dashboard
      (** Operational dashboard API routes and the cookie-authenticated
          observer SSE stream on the multi-account account server
          ([Server_account_dashboard_bridge]): each handler judges the request
          itself via [Auth_gate.decide] against one trusted snapshot of the
          authorization zone (Read_auth for workspace reads, Admin permission
          with CSRF for admin operations, same-origin browser session with no
          query-string token for observer SSE). *)
  | Subpath_dispatch
      (** A prefix route whose handler picks the authentication by the part of
          the path after the prefix ([/api/v1/keepers/]). The kinds of its
          sub-routes are not in the route table. *)

(** Who may call a [Ready_read] route. *)
type reader =
  | Signed_in  (** A caller with a read credential, as [Read_auth] asks for. *)
  | Anyone  (** Any caller, with or without a credential. *)

type t =
  | Always_public  (** Open to anyone, before the server is ready too. *)
  | Ready_read of reader
      (** A read that needs the server state: it answers 503 until the server
          is ready and checks the workspace precondition, then lets in the
          callers [reader] names. *)
  | Read_auth
  | Permission of Masc_domain.permission
  | Token_permission of Masc_domain.permission
  | Private_token_permission of Masc_domain.permission
  | Tool of { tool_name : string }
  | Tool_actor of { tool_name : string }
  | Manage_own_provider
      (** A person manages their own provider accounts: they link a
          subscription and follow, answer, or end its login (design 5.4, plan
          D1-3). In multi-account mode every active person may, an Admin and
          a Member alike, and a PAT needs [Manage_own_provider] in its scope;
          a service may not. *)
  | Manage_own_keeper
      (** A person manages their own Keepers: they make one, give it one of
          their Runtimes (design 4.3, plan D1-5), and send it a message that
          it answers on that Runtime (plan D2-8). It is open as
          [Manage_own_provider] is, with [Manage_own_keeper] in the scope of a
          PAT. *)
  | Self_authenticated of self_authenticated_reason
