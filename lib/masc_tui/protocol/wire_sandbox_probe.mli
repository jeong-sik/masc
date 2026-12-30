(** A named measurement and a fleet refresh have separate routes and results. *)
type target = Fleet | Keeper of string

type request = {
  target : target;
  expected_workspace : Wire_common.expected_workspace;
}

type receipt =
  | Fleet_started
  | Fleet_in_progress
  | Keeper_observed of { keeper : string; measured_at : float }

val path : target -> string
val encode : request -> Yojson.Safe.t
val decode : target -> Yojson.Safe.t -> (receipt, string) result
