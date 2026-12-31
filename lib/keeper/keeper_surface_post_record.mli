(** What a recorded [keeper_surface_post] call says about the message it sent.

    The connector's message identifier and the message itself are never part of
    the answer. *)

type service =
  | Slack
  | Discord
[@@deriving enumerate]

val service_label : service -> string
(** The name {!Keeper_surface_post} writes for the service. *)

type posted =
  { service : service
  ; has_receipt : bool  (** The service answered with an identifier of the message. *)
  ; approval_ref : Agent_core_sha256.t option
        (** The digest of the one-shot approval that let this call through. *)
  }

type t =
  | Posted of posted
  | Failed of Tool_result.failure_effect_disposition
      (** The call failed. The disposition says whether the message went out. *)

val posted_of_row : Yojson.Safe.t -> posted option
(** A completed Slack or Discord send. A reply the ledger cut, or one that is
    not exactly what the producer writes, is [None]. *)

val of_row : Yojson.Safe.t -> t option
(** [None] for every other tool, and for a call whose row does not say. *)
