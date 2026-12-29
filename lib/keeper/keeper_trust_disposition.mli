(** The disposition a Keeper's runtime trust projection shows: the one-word
    verdict next to its reason. *)

type t =
  | Pass
  | Alert
  | Blocked
  | Degraded
      (** The row was built without reading the Keeper, because its own row
          could not be built. *)

val all : t list
(** Every disposition, in declaration order. *)

val to_wire : t -> string
(** ["Pass"], ["Alert"], ["Blocked"], ["Degraded"]: the [disposition] field of
    the trust JSON. {!all} is checked against
    [dashboard/src/api/fixtures/trust-dispositions.json] in
    [test_keeper_trust_disposition.ml], so a value added, renamed or removed
    here fails the test until the fixture changes with it. *)

val requires_attention : t -> bool
(** [Pass] alone does not. *)
