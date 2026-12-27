(** One assignment as it was observed on air. Prefer the playout
    sequence over a displaced host's clock in the same slot. *)

type edge = Entire | After of float | From_start

type t = private {
  slot : Radio_shifts_laws.shift;
  key : string;
  observed : bool;
  range : (int * int) option;
  edge : edge;
  changes : float array;
}

val read : Radio_store_database.t -> Radio_store_shifts.kept -> (t, string) result

val live_interruption :
  Radio_store_database.t -> channel:string -> programme:string -> now:float -> (float option, string) result
(** The most recent interruption up to and including a live reading. *)

val parameters : t -> Addon_database.value list
(** Bind channel, start, end, programme, exclusive lower and inclusive
    upper start numbers, prior interruption and restart at the cut. *)

val since : t -> float -> bool
val next_change : t -> float -> int option
(** The first change on or after an instant, in station clock units. *)

val continuous : t -> float -> float -> bool
