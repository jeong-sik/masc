(** Which dispatch of a routed run an official client's report came from. *)

type t =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  }

val to_json : t -> Yojson.Safe.t

val of_json : Yojson.Safe.t -> (t, string) result
(** Takes exactly the three fields {!to_json} writes. *)
