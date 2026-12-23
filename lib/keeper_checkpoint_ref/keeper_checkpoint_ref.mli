(** Exact identity of one Keeper checkpoint: its trace, its turn and its
    content digest, which a value and every head written for it
    share. The Keeper checkpoint store computes the digest. *)
type t = private
  { trace_id : Keeper_id.Trace_id.t
  ; turn_count : int
  ; sha256 : string
  }

type create_error =
  | Negative_turn_count of int
  | Invalid_sha256 of string

val of_persisted
  :  trace_id:Keeper_id.Trace_id.t
  -> turn_count:int
  -> sha256:string
  -> (t, create_error) result
(** Builds an identity from a lowercase SHA-256. Non-canonical or malformed
    digests are rejected. *)

val equal : t -> t -> bool
