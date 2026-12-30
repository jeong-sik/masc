(** A model listing from a named account in one revision of runtime.toml. *)

type identity =
  { account : string
  ; listing_id : string
  ; source_revision : string
  }

type model =
  { model : string
  ; window : int option
  ; takes_tools : bool option
  ; takes_images : bool option
  ; efforts : string list option
  ; thinking_switch : bool
  }

val request : identity -> Yojson.Safe.t
(** Send the selected revision and a fresh UUIDv7 for this read. *)

val receipt : identity -> (string * Yojson.Safe.t) list
(** Fields beside [models] on success. *)

val read : identity -> Yojson.Safe.t -> (model list, string) result
(** Require the same request, account and revision. An empty list is valid.
    Unknown capabilities are explicit nulls. Missing or contradictory fields
    and duplicate model names cannot identify a choice. *)
