(** A palette carries display data only. Both surfaces must pass every
    contrast check in dashboard/src/lib/palette-format.ts. *)
type t = private {
  id : string;
  name : string;
  base : string;
  background : string;
  panel : string;
  text : string;
  accent : string;
  action : string;
}

type bases
val bases : schema:Yojson.Safe.t -> Yojson.Safe.t -> (bases, string) result
(** Read the worker's dark and light groups, checking that each base of
    the declared Exact output belongs to exactly one group. *)

val identifier : string Argument_shape.t
val of_json : bases -> Yojson.Safe.t -> (t, string) result
val to_json : t -> Yojson.Safe.t
