(** A request's start in the history in hand, as the turn path holds it.
    Empty transmission is a witnessed boundary, distinct from a missing
    observation. Positions that go with it are atoms of that history; a
    turn record stores the start as {!Stored.t} instead. *)
type t =
  | At_atom of Agent_core_sha256.t
      (** Opening-message digest of the oldest carried atom. *)
  | After_history of Agent_core_sha256.t
      (** No atom was carried. Digest of the last atom of the offered history;
          the next request may start after it while that atom still matches. *)
  | Empty_history
      (** No atom was carried and the offered history itself held no atoms. *)

val equal : t -> t -> bool
(** Same kind with the same digest. *)

val to_json : t -> Yojson.Safe.t
val permits_empty : t -> bool

(** A request's start as a turn record stores it. Each witness names the
    message it digests by its message number: the count of checkpoint
    messages before it. A message number holds on any tail of the history
    that contains the message, where an atom index does not (RFC
    keeper-checkpoint-cost-follows-what-a-turn-touches §4 S3). *)
module Stored : sig
  type witness =
    { message : int
    ; digest : Agent_core_sha256.t
        (** SHA-256 of the checkpoint encoding of the message at [message],
            the message that opens an atom. *)
    }

  type t =
    | At_atom of witness
        (** The oldest carried atom, with atoms of the history before it. *)
    | From_first_atom of witness
        (** The request carried every atom of the history; [witness] is the
            first. It names no start a later request should keep. *)
    | After_history of witness
        (** No atom was carried; [witness] is the last atom of the offered
            history. *)
    | Empty_history
        (** No atom was carried and the offered history held no atoms. *)
    | Floor
        (** The response reached the floor (#39013): it carried no atom of a
            history that held some, and that history is untenable as a
            start. *)
    | Handoff_list
        (** The request was cut from an ACP session's handoff list, not from
            the history, so its start is no place a later request can keep. *)

  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, string) result

  val validate : transmitted_atoms:int -> t -> (unit, string) result
  (** [At_atom] and [From_first_atom] carry atoms, and [Handoff_list] any
      number of its own list's; the other kinds carry none. *)
end
