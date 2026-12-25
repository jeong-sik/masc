(** Why a walk receipt or answer store call did not do what it was asked.

    Every case names the file or receipt it is about, so a caller can leave
    that one receipt as it is and go on with the others. *)

type t =
  | Bad_input of string
      (** An argument refused before any file is read: a blank id or
          revision, a duplicate recipient, a time that is not a finite
          number, a retention under one day. *)
  | Io of { path : string; detail : string }
  | Corrupt of { path : string; detail : string }
      (** A file that is not JSON, names a key or value its reader does not
          know, misses a field, or carries another schema version. *)
  | Identity_mismatch of { path : string; detail : string }
      (** A stored record names another key than the one it is stored under
          or was asked for. The record is left as it is. *)
  | Answer_missing of { path : string }
      (** An answer ref names a file that does not exist. *)
  | Digest_mismatch of
      { path : string
      ; expected : Agent_core_sha256.t
      ; actual : Agent_core_sha256.t
      }
      (** The bytes of an answer file do not hash to the digest that names
          it. *)
  | Answer_conflict of { path : string }
      (** The file named by an answer's digest holds other bytes. *)
  | Answer_off_claim of { receipt_id : string }
      (** The answer was written for another input revision or policy than
          the receipt's claim. *)
  | Receipt_missing of { receipt_id : string }
  | Step_refused of
      { receipt_id : string
      ; at : Patch_walk_laws.receipt
      ; step : Patch_walk_laws.receipt_step
      }
      (** [Patch_walk_laws.receipt_next at step] is [None]. *)
  | Not_settled of { receipt_id : string; at : Patch_walk_laws.receipt }
      (** A recipient step on a receipt that is not [Settled]. *)
  | Unknown_recipient of { receipt_id : string; recipient : string }
      (** The recipient is not in the list the receipt settled with. *)
  | Recipient_not_pending of
      { receipt_id : string
      ; recipient : string
      ; status : Patch_walk_laws.recipient_status
      }
      (** A send result for a recipient no send was decided for. *)
  | Law_disagrees of { receipt_id : string; detail : string }
      (** The extracted law answered a stage the store did not ask for. The
          store writes nothing. *)

val to_string : t -> string

(** Runs a file step and turns the [Sys_error] and [Unix.Unix_error] the
    file calls raise into [Io] for [path]. Other exceptions, cancellation
    among them, pass through. *)
val guard_io : path:string -> (unit -> ('a, t) result) -> ('a, t) result

(** The sorted names in [path]; none when it does not exist. A path that is
    not a directory is [Corrupt]. *)
val list_dir : path:string -> (string list, t) result
