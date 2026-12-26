(** Server IDE LSP Proxy — WebSocket bridge for Language Server Protocol. *)

val upgrade_permission : Masc_domain.permission
(** What the upgrade needs: [CanAdmin], the operator's. A language server's
    answers carry a Keeper's files, and every connection starts servers in
    that Keeper's sandbox (RFC keeper-lsp-runs-inside-the-sandbox D5). *)

(** Add LSP proxy routes to the router.
    Exposes [/api/v1/ide/lsp] WebSocket endpoint for LSP traffic.

    A WebSocket handler runs on its connection's domain, and each connection
    forks its writer, its dispatch workers and its language servers under
    [transport_sw], so [transport_sw] is a switch of the domain that runs
    the connections.

    The upgrade request is judged again for every message in and every frame
    out ({!Server_keeper_event_readers.still_admitted}), and once every
    {!Server_mcp_transport_http_headers.sse_ping_interval_s} by [clock]. Once
    it is no longer admitted, the message is not dispatched, the frame is not
    sent, and the server closes the socket and stops its language servers. *)
val add_routes :
  transport_sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t

module For_testing : sig
  val resolve_relative : base:string -> string -> string option
  val workspace_root_for_initialize : base_path:string -> string -> string

  (** Who fixes a connection's document root: its URL ([Anchor_declared],
      from [codebase] or [repo_id]) or the client's [rootUri]. *)
  type anchor_authority =
    | Anchor_declared
    | Anchor_from_root_uri

  (** The anchor authority for a connection's resolved workspace source. A
      workspace the URL named that does not resolve is an [Error] naming the
      reason, never a silent fallback to the project root. So is a Keeper's
      folder: an endpoint Keeper's language server runs in its sandbox, and a
      Docker Keeper has none. *)
  val anchor_authority_of_source :
    scope:Server_ide_scope.ide_scope option ->
    Server_routes_http_routes_workspace.source ->
    (anchor_authority, Server_ide_scope.ide_error) result

  (** The document root after [initialize] with these params. A declared
      anchor stands; otherwise a non-empty [rootUri] inside the base path
      decides, and a missing, null or empty one keeps [anchor]. *)
  val workspace_root_after_initialize :
    authority:anchor_authority ->
    base_path:string ->
    anchor:string ->
    Yojson.Safe.t ->
    string
  val initialize_result_json : workspace_root:string -> unit -> Yojson.Safe.t
  val language_server_initialize_params : workspace_root:string -> Yojson.Safe.t
  (** Fixed size of the inbound LSP dispatch worker pool
      ([Lsp_proxy_limits.inbound_dispatch_worker_count]); >1 keeps slow LSP
      init off the socket read path. *)
  val inbound_dispatch_worker_count : int

  (** Await an LSP initialize answer under a deadline. An answer that arrived
      as the window closed stands (see [Watched_work]); only a wait that never
      answered is the timeout [Error]. *)
  val await_initialize_under_deadline :
    clock:float Eio.Time.clock_ty Eio.Resource.t ->
    timeout_sec:float ->
    lang_id:string ->
    'a Eio.Promise.t ->
    ('a, string) result

  type resolved_lang =
    | Known_lang of string
    | Unknown_lang

  (** [resolve_lang relative] classifies a workspace-relative path into a typed
      language verdict; unknown extensions are [Unknown_lang] rather than a
      permissive default. *)
  val resolve_lang : string -> resolved_lang

  type document_request_error =
    | Missing_document_uri
    | Document_uri_outside_workspace
    | Document_in_a_keepers_folder

  type resolved_document_request =
    { uri : string
    ; relative_path : string
    ; line : int option
    ; language : resolved_lang
    }

  (** Decode the document URI, workspace-relative path, optional non-negative
      line, and language verdict once. Missing/out-of-workspace documents stay
      typed errors rather than becoming [""] paths, and malformed/negative
      positions stay [None] rather than [-1]. No server on this host opens a
      document in a Keeper's folder under [base_path], or one whose address
      leads through such a folder, whatever the [anchor]. *)
  val resolve_document_request :
    base_path:string ->
    anchor:string ->
    Yojson.Safe.t ->
    (resolved_document_request, document_request_error) result

  (** Per-language LSP health (task-1691). [Unavailable] carries the last
      error that left the language without a server. What a request gets
      then depends on the method: the ones the proxy answers itself return
      that method's empty result, while a relayed method returns a JSON-RPC
      error. *)
  type health =
    | Connected
    | Unavailable of string

  (** [lang_status_json ~lang_id health] projects one language's health into
      the [masc/lspStatus] wire object: [lang] / [connected] / [command] (the
      configured LSP executable, [null] when none is mapped) / [last_error].
      [connected] carries the health whole and [last_error] says why when it
      is false. *)
  val lang_status_json : lang_id:string -> health -> Yojson.Safe.t

  (** [status_snapshot_json healths] renders the full per-language snapshot
      (the [masc/lspStatus] response/notification payload), languages sorted
      by id for a stable wire order. *)
  val status_snapshot_json : (string * health) list -> Yojson.Safe.t

  (** Disposition of a catch-all forwarded LSP method (task-1692).
      [Forward_read_only] methods are proxied to the language server;
      [Reject_write_adjacent] (rename / formatting / executeCommand /
      applyEdit) are refused so the observation plane stays read-only;
      [Unknown_forwarded_method] preserves unclassified wire methods for
      diagnostics before the caller rejects them. *)
  type disposition =
    | Forward_read_only
    | Reject_write_adjacent
    | Unknown_forwarded_method of string

  (** [classify_forwarded_method m] is the read-only allowlist decision for a
      method reaching the catch-all forwarder. Default-deny: only listed read
      methods forward, while unknown wire strings remain visible. *)
  val classify_forwarded_method : string -> disposition

  (** Classification for methods handled directly by the proxy command catalog
      (task-1694). [Mutation] covers document-sync notifications forwarded by
      the proxy; write-adjacent request methods remain outside this catalog and
      are denied by {!classify_forwarded_method}. *)
  type method_class =
    | Read_only
    | Mutation
    | Lifecycle
    | Status

  (** Canonical handled LSP method catalog as [(wire_method, class)]. *)
  val handled_lsp_methods : unit -> (string * method_class) list

  (** Methods the proxy does not answer itself, and what happens to them.
      Disjoint from {!handled_lsp_methods} by construction: a method the
      catalog knows is classified from the catalog, so naming it here too
      would be two tables deciding the same thing (#28686). *)
  val relayed_lsp_methods : unit -> (string * disposition) list

  (** Classify a handled method by wire name, or [None] when the method is not
      in the direct proxy catalog. *)
  val classify_handled_lsp_method : string -> method_class option
end
