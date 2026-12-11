(** The original Patchbay request whose worker committed a named observation. *)
type origin = Action of string | Refresh of string

type t = {
  previous : int option;
  sequence : int;
  observed_at : float;
  run_id : string;
  installation_id : string;
  output_ids : string list;
  origin : origin;
}

val to_yojson : t -> Yojson.Safe.t
val binding_fields : t list -> (string * Yojson.Safe.t) list
val of_binding : Yojson.Safe.t -> (string * t list, string) result
(** The pending rows in commit order. The binding's observation sequence is the
    publication boundary. A missing extension denotes a binding with no such work. *)
