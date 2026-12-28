type target = { id : string; revision : int }
val target : Radio_store_fields.fields -> (target, string) result

val optional :
  (string -> Yojson.Safe.t -> ('a, string) result) -> Radio_store_fields.fields ->
  string -> ('a option, string) result
(** A supplied value, even null, must pass its reader. *)

val spoken : Radio_store_copy.t -> string -> (string, string) result
(** Limit the input before folding lines, then check the spoken words
    against the role of the original script. *)
