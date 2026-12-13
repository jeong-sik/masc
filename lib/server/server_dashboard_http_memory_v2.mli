(** Contract 3 — World Memory & Temporal Memory Diff HTTP API
    ([GET /api/v1/memory/world] and [GET /api/v1/memory/diff]).

    Projects {!World_memory_store}, {!Keeper_memory_os_current},
    {!Keeper_memory_os_events}, and {!Keeper_memory_writer_health} without
    duplicating store formats or inference logic. *)

type diff_scope =
  | Scope_world
  | Scope_keeper of string

type diff_window =
  | Window_24h
  | Window_7d
  | Window_30d

type diff_range =
  | Range_window of diff_window
  | Range_revs of
      { from_rev : int
      ; to_rev : int option
      }

type retrieval_heat =
  | Heat_hot
  | Heat_warm
  | Heat_cold
  | Heat_never

val retrieval_heat_to_string : retrieval_heat -> string

val classify_retrieval_heat :
  now:float -> retrieved_count:int -> last_retrieved_at:float option -> retrieval_heat
(** Pure retrieval heat tier derived from actual {!Keeper_memory_os_events}
    timestamps and counts. *)

val parse_diff_query :
  scope:string option ->
  keeper:string option ->
  window:string option ->
  from_rev:string option ->
  to_rev:string option ->
  (diff_scope * diff_range, string * string) result
(** Strict query parser returning [Error (field, message)] for missing, unknown,
    or conflicting query parameters. *)

val world_json :
  ?now:float ->
  config:Workspace.config ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Projection for [GET /api/v1/memory/world]. *)

val diff_json :
  ?now:float ->
  config:Workspace.config ->
  scope:diff_scope ->
  range:diff_range ->
  unit ->
  (Yojson.Safe.t, Httpun.Status.t * Yojson.Safe.t) result
(** Projection for [GET /api/v1/memory/diff]. A database-backed World
    diff reports [observed_rev], the latest ledger revision at its read
    snapshot, independent of the requested range. A revision can carry
    a public [replacement] when its recorded edge and both endpoint
    claims are visible at that snapshot. [range.end_total] counts ordinary
    Keeper facts or active public World claims at the end of the requested
    window. It is null without complete history linked to the captured
    snapshot, including changes since that window. *)

val add_routes : Http_server_eio.Router.t -> Http_server_eio.Router.t
(** Register [/api/v1/memory/world] and [/api/v1/memory/diff]. *)
