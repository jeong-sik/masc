(** REST projection of a typed fleet observation. Storage is measured for
    every response and must not enter the cached fields. *)
open Sandbox_fleet_types

val probe_state_to_string : probe_phase -> string
val fields : fleet_snapshot -> (string * Yojson.Safe.t) list
val keeper : keeper:string -> probe_state -> keeper_sandbox_detail -> Yojson.Safe.t
