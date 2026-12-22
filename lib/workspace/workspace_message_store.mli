(** Workspace message documents and the earlier durable commit of an
    addressed message. Readers agree on which outbox entries can be replayed.
    Inspection alone neither wakes a Keeper nor moves an invalid entry. *)

open Workspace_utils_backend_setup

type decode_error = Malformed of string | Incompatible of string

val decode : context:string -> string -> (Masc_domain.message, decode_error) result
(** Reject repaired text and repeated top-level fields. The same bytes
    must identify the message, its age and its delivery obligation. *)

val read : config -> string -> (string option, string) result
(** Read from the selected store. Only absence yields [Ok None]. *)

val outbox_dirname : string
val outbox_dir : config -> string
val filename : string -> string
val file : config -> string -> string

type rejection =
  | Malformed_filename
  | Malformed_json
  | Invalid_current_schema
  | Request_identity_mismatch

type entry = (Masc_domain.message, rejection * string) result

val read_outbox : config -> request_id:string -> (Masc_domain.message option, string) result
(** Use the identical filename, schema and sequence checks for a retry. *)

val fold_outbox :
  config -> init:'a ->
  f:('a -> name:string -> raw:string -> entry -> ('a, string) result) ->
  ('a, string) result
(** Visit every visible marker in listing order. A marker that cannot be
    read fails the observation. Invalid bytes are given to the caller for
    quarantine by the delivery process. *)

val reserved_sequence : config -> (int, string) result
(** Highest sequence already accepted by the outbox, including any
    surviving local markers in Memory mode as a number floor only. Read this before
    scanning completed messages as delivery can turn a marker into a row. *)
