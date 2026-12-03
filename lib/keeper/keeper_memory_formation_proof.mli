(** Private evidence from a successful exact-version replay. It contains only
    what the reply evidence view can show after authorization. Source transcript
    bodies and provider inputs are never part of the proof. *)

type coverage = Complete | Partial
type kind = Materialized | Revised | Merged | Reobserved

type event =
  { kind : kind
  ; at : float
  ; turn_refs : Ids.Turn_ref.t list
  }

type t =
  { claim : string
  ; coverage : coverage
  ; events : event list
  }

val coverage_to_string : coverage -> string
val event_to_json : event -> Yojson.Safe.t
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, Keeper_memory_os_types.wire_error) result
