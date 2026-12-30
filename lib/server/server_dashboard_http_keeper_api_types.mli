(** Server_dashboard_http_keeper_api_types — routing types + shared helpers
    extracted from Server_dashboard_http_keeper_api (3136 LoC godfile).

    Holds the [keeper_post_route_kind] ADT + path classification helpers
    + URL prefix/suffix string constants + the error envelope
    ([error_json], [respond_error]) that the dashboard handlers share.
    State-touching HTTP handlers remain in
    Server_dashboard_http_keeper_api. Re-included by that module
    so existing callers continue to use
    [Server_dashboard_http_keeper_api.classify_keeper_post_route] etc.
    unchanged. *)

(** Path prefix shared by all keeper API endpoints. *)
val keeper_api_prefix : string

(** Per-route URL suffixes for the keeper API. *)
val keeper_suffix_config : string
val keeper_suffix_secrets : string
val keeper_suffix_github_identity : string
val keeper_suffix_github_login : string
val keeper_suffix_github_token : string

val keeper_suffix_oauth_login : string

val keeper_suffix_identity_refresh : string
val keeper_suffix_identity_switch : string
(** Ask an attached service again what tools it has. An operator action
    rather than a timer: a stale catalog is visible and fixable, while a
    timer is a network call nobody asked for. *)
(** Attaching a Keeper to a declared work service. Beside github-login
    because it is the same act -- an operator granting one Keeper the right
    to act somewhere -- reached a different way. *)
val keeper_suffix_boot : string
val keeper_suffix_up : string
val keeper_suffix_shutdown : string
val keeper_suffix_reset : string
val keeper_suffix_clear : string
val keeper_suffix_checkpoints : string
val keeper_suffix_provider_input : string
val keeper_suffix_provider_input_part : string
val keeper_suffix_prompt_captures : string
val keeper_suffix_prompt_capture : string
val keeper_suffix_prompt_diff : string
val keeper_suffix_cache_outcome : string
val keeper_suffix_runtime_trace : string
val keeper_suffix_directive : string
val keeper_suffix_operator_note : string

val keeper_suffix_working_context : string
(** [GET /api/v1/keepers/<name>/working-context] — the exact derived context
    snapshot and its stored-byte SHA-256 for Admin cleanup planning. *)

type keeper_post_route_kind =
  | Keeper_post_config
  | Keeper_post_secrets
  | Keeper_post_github_login
  | Keeper_post_github_token
  | Keeper_post_oauth_login
  | Keeper_post_identity_refresh
  | Keeper_post_identity_switch
  | Keeper_post_boot
  | Keeper_post_up
  | Keeper_post_shutdown
  | Keeper_post_reset
  | Keeper_post_clear
  | Keeper_post_checkpoints
  | Keeper_post_directive
  | Keeper_post_operator_note
  | Keeper_post_unknown
(** Sub-route kind for a [POST /api/v1/keepers/<name>/...] path. *)

val classify_keeper_post_route : string -> keeper_post_route_kind
(** Map a request path to its [keeper_post_route_kind]. *)

val extract_keeper_name_for_suffix :
  string -> string -> (Keeper_id.Keeper_name.t, string) result
(** [extract_keeper_name_for_suffix path suffix] is the Keeper that a path of
    shape [/api/v1/keepers/<name>/<suffix>] names, with the percent escapes of
    [<name>] decoded. [Error] is the sentence to answer the caller with: why
    the name is refused ({!Keeper_config.invalid_name_error}), or, for a path
    of any other shape, including one with no name segment between the prefix
    and [suffix], that it names none. It does not raise. *)

val trace_identity_matches :
  ?turn_id:int -> string -> string -> Keeper_runtime_manifest.row_identity -> bool

val manifest_row_matches :
  ?turn_id:int ->
  string ->
  string ->
    Keeper_runtime_manifest.t ->
  bool
(** Pure: true when the runtime-manifest row matches the given keeper_name +
    trace_id (and optionally turn_id). *)

val unique_present_paths : string option list -> string list
(** Pure: dedupe + trim filtered string list. *)

type public_execution_receipt
(** Typed closed-schema public projection of a persisted keeper execution
    receipt. Decodes only explicitly declared public fields and drops every
    other key without substring matching. It leaves out
    [runtime.selected_model] and, inside [runtime.lane_evidence], the
    [provider] and [model] fields of a failure. Runtime IDs and error text are
    returned as recorded and may name a provider. A declared field whose value
    has an unexpected shape is left out with a warning in the log. *)

val execution_receipt_public_of_json :
  Yojson.Safe.t -> public_execution_receipt option

val execution_receipt_public_to_json :
  public_execution_receipt -> Yojson.Safe.t

(** {1 Tool-call JSON inspectors}

    Pure helpers for extracting fields out of trajectory tool-call JSON
    records. Used by the runtime-lens response builders. *)

(** {1 Option list + string utilities} *)

(** Pure constant: JSON record returned when no matching claim was
    observed. *)

val runtime_manifest_public_json :
  Keeper_runtime_manifest.t -> Yojson.Safe.t
(** Pure: convert a manifest row to its public JSON, with provider/model
    identity redaction applied. *)

(** {1 Error envelope} *)

val error_json : ?ok:bool -> string -> Yojson.Safe.t
(** [error_json ?ok message] builds [`Assoc] with an ["error"] field holding
    [message], prefixed by an ["ok"] boolean field when [ok] is supplied. *)

val respond_error :
  ?status:Httpun.Status.t ->
  ?request:Httpun.Request.t ->
  ?ok:bool ->
  Http_reqd.t ->
  string ->
  unit
(** [respond_error ?status ?request ?ok reqd message] answers [reqd] with
    {!error_json} as the JSON body. [status] defaults to [`Bad_request]. *)

type keeper_body_error

val parse_keeper_workspace_body :
  config:Workspace.config ->
  allow_empty:bool ->
  (Yojson.Safe.t -> ('a, string) result) ->
  string -> ('a, keeper_body_error) result
(** Validate and remove the optional workspace identity before decoding
    tool arguments. The caller dispatches with this same captured config. *)

val respond_keeper_body_error :
  ?clear_keeper:string -> request:Httpun.Request.t -> Http_reqd.t -> keeper_body_error -> unit
