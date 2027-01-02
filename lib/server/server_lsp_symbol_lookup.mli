(** [GET /api/v1/lsp/symbol-lookup]: the operator looks up a symbol's
    definitions and occurrences inside a Keeper's sandbox using ripgrep and
    Universal Ctags ({!Keeper_code_lookup.by_name_structured}).

    Query: [keeper] (required), [symbol] (required), [path] (optional,
    relative to the Keeper root), [cwd] (optional, relative directory under the
    Keeper root). A [repo_id], an [endpoint], or a missing/invalid [keeper],
    [symbol], [path], or [cwd] is refused with 400 before reading Keeper
    metadata or touching the sandbox.

    Runs strictly inside the Keeper's sandbox via
    {!Keeper_sandbox_code_lookup.run_in_sandbox} with
    [~turn_sandbox_factory:None] — a stopped microVM guest is never booted and
    answers HTTP 503 with refusal code [workspace_sandbox_not_running]. Every
    response carries private, non-cacheable headers
    ([cache-control: private, no-store], [vary: Cookie, Authorization]). *)

(** Validated query parameters for {!handle}. *)
type query =
  { keeper : string
  ; symbol : string
  ; path : string option
      (** Normalized slash-separated path relative to the Keeper root,
          combining [cwd] and [path] when present; [None] searches the whole
          Keeper root. *)
  }

val query_of_uri : Uri.t -> (query, string) result
(** Parse and strictly validate [keeper], [symbol], [path], and [cwd] from
    [uri]'s query parameters, refusing [repo_id], [endpoint], traversal,
    absolute paths, confidential components, control characters, and blank
    values with an explanatory 400 message. *)

(** Safe HTTP error projection of a lookup failure. Internal diagnostics are
    carried only in [log_detail] so raw stderr and host paths are never echoed
    to callers. *)
type error_response =
  { status : Httpun.Status.t
  ; code : Server_refusal.Code.t option
  ; message : string
  ; log_detail : string option
  }

val error_of_failure : Keeper_code_lookup.failure -> error_response
(** Map a {!Keeper_code_lookup.failure} to a safe HTTP status, optional typed
    refusal code, fixed human-readable message, and optional internal log
    detail. *)

val result_to_json : path:string option -> Keeper_code_lookup.by_name_result -> Yojson.Safe.t
(** Encode a structured lookup result into the [data] JSON payload, filtering
    any confidential path components out of [definitions] and [other_places]. *)

val lookup :
  run:Keeper_sandbox_code_lookup.run ->
  budget_sec:float ->
  root:string ->
  sandbox_path:string ->
  query:query ->
  (Yojson.Safe.t, error_response) result
(** Run {!Keeper_code_lookup.by_name_structured} with [run] and project the
    outcome to either the [data] JSON payload or a safe {!error_response}. *)

val handle :
  Server_route.state -> string -> Httpun.Request.t -> Http_reqd.t -> unit
(** The route handler for [GET /api/v1/lsp/symbol-lookup]. *)
