(** The JSON of the two records of a background run, and their strict decoding. *)
open Keeper_msg_async_types

val record_schema_version : int
val opened_to_string : opened -> string
val ending_to_string : ending -> string
val access_rejection_to_json : access_rejection -> Yojson.Safe.t
val submit_error_to_json : submit_error -> Yojson.Safe.t
val opened_to_json : opened record -> Yojson.Safe.t
val ended_to_json : ended record -> Yojson.Safe.t

val opened_of_json
  :  base_path:string
  -> request_id:string
  -> Yojson.Safe.t
  -> (opened record, string) result
(** Refuses a record of another request, another store or another schema, a
    field that does not belong to the status, and the status of an ended run. *)

val ended_of_json
  :  base_path:string
  -> request_id:string
  -> Yojson.Safe.t
  -> (ended record, string) result
(** Refuses the same, and the status of an open run. *)

val normalize_request_context
  :  (string * Yojson.Safe.t) list option
  -> ((string * Yojson.Safe.t) list option, string) result

val same_run : _ record -> _ record -> bool
(** Whether two records are of one submission: all they hold but the state. *)

(** Shared with the background Execute producer. The record keeps the exact
    origin. *)
val background_context_key : string

val background_origin_field : string
