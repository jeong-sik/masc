(* These routes answer files to anyone who reaches the
   listener of the account server, before any login. A file that is answered
   here is public, and the policy of the page decides what a browser runs on
   the origin where a person signs in. *)

(** The unified dashboard SPA and the [/accounts/console] redirect served by
    the account server in multi-account mode.

    All routes registered here are [Always_public]: the HTML frame and static
    assets carry no user or workspace data. Every operational JSON and SSE
    route called by the dashboard authenticates the request itself against the
    authorization zone ({!Server_account_dashboard_bridge},
    {!Server_login_http}).

    - [GET /dashboard/page-frame]: {!Server_page_frame}, a static sandboxed
      document with no user data, in which a page with scripts runs.
    - [GET /dashboard] and [GET /dashboard/<spa-deep-link>]: the unified
      dashboard [index.html] from the dashboard bundle, never stored or
      transformed, under {!policy} with the answer's own nonce added to
      [style-src], and {!Server_page_frame.path} and the Excel editor that is
      set up ({!Server_routes_http_routes_office_editor.editor_for_dashboard})
      in [frame-src]. The same nonce
      is in [<meta property="csp-nonce">] at the
      end of the page's head: the dashboard puts it on the [<style>] elements
      of an artifact preview, an iframe [srcdoc] that runs under the page's
      policy. When the bundle cannot give [index.html], answers 503 with an
      {!Account_page} fallback that discloses no server paths or reasons.
    - [GET /dashboard/assets/<path>]: static files under [assets/] in the
      dashboard bundle, served via {!Server_routes_http_pages.serve_dashboard_asset}
      with {!policy} and strict relative-path traversal validation.
    - [GET /favicon.ico] and [GET /favicon.svg]: {!Server_routes_http_pages.favicon_svg}
      with [content-security-policy: default-src 'none'].
    - [GET /accounts/console]: redirects [303 See Other] to
      [/dashboard#/account] with [cache-control: no-store] and
      [referrer-policy: same-origin], keeping bookmarked console links working.
      No other path under [/accounts/console/] is registered here. *)

(** [/accounts/console]. Kept for backwards-compatible redirects and callers. *)
val page_path : string

(** [/dashboard#/account], the redirect target of {!page_path}. *)
val console_redirect_target : string

(** Strict zero-inline-script content security policy of the served
    dashboard assets, and of the dashboard page apart from the page's style
    nonce and the addresses it may frame: scripts, stylesheets,
    fonts, images (plus [data:] URIs), and
    same-origin connections only, with WebAssembly but no [eval]
    (['wasm-unsafe-eval'], for the music player), [script-src-attr 'none'],
    [object-src 'none'], [style-src-attr 'unsafe-inline'] (for dynamic chart
    and virtualized row positioning), no inline scripts, no forms, and no
    framing of the dashboard. *)
val policy : string

(** Why the bundle cannot give the dashboard page ([index.html]) now, in words
    for the log of the server; [None] when it can. *)
val unreadable : unit -> string option

(** Registers the unified dashboard SPA, asset, favicon, and [/accounts/console]
    redirect routes on [router]. *)
val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
