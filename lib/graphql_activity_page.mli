(** Typed identities and cursor order for the merged activity feed. *)

type source =
  | Mas_connector
  | Mas_fork_walk
  | Mas_patchbay_addon
  | Mas_hitl
  | Mas_system_log
[@@deriving enumerate]

val source_name : source -> string

type severity =
  | Mal_debug
  | Mal_info
  | Mal_warn
  | Mal_error
[@@deriving enumerate]

val severity_name : severity -> string

type identity =
  | Connector_receipt of string
  | Fork_id of string
  | Webhook_receipt of string
  | Settlement_id of string
  | Log_sequence of int

type entry =
  { mae_identity : identity
  ; mae_severity : severity
  ; mae_observed_at : float
  ; mae_keeper : string option
  ; mae_title : string
  ; mae_detail_code : string option
  ; mae_correlation_id : string option
  ; mae_route_href : string option
  ; mae_fields_json : string
  }

type ordering = Sequence | Lexical_v1

type cursor =
  { c_observed_at : float
  ; c_identity : identity
  ; c_ordering : ordering
  }

val source : identity -> source
val entry_id : identity -> string

val encode_cursor : entry -> string
val decode_cursor : string -> (cursor, string) result

val compare_entry_desc : entry -> entry -> int
(** Order of a new snapshot. Within one timestamp, log sequence numbers are
    compared as integers. Other source IDs remain opaque. *)

val prepare_page :
  ?first:int -> ?after:string -> unit ->
  (entry list -> entry Graphql_relay_connection.connection, string) result
(** Validate before opening stores. The function sorts the snapshot using
    the anchor's order, then slices it. Entries need a unique (timestamp,
    identity) pair. Existing v1 readers retain lexical order on every page. *)
