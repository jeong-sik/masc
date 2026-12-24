(** Optional file-delivery observations owned by a single activity row.
    This table is written in the activity transaction and pruned by the same
    foreign key. It does not contain message text or downloadable URLs. *)

val count_table : string
val ddl : string
val insert : string
val select_suffix : present:bool -> string
(** Extend the visible activity query with one optional column. *)

val encode : Connector_upload.provider -> Connector_upload.t list -> string option
(** Preserve order, omit absent reports and reject mixed providers. *)

val fields :
  service:string -> kind:string -> Sqlite3.Data.t -> (string * Yojson.Safe.t) list
(** Decode the optional column for a visible outbound connector row.
    Old rows add no field. A damaged report adds only [uploads_unreadable],
    with no groups or identifiers, even if some groups could be read. *)
