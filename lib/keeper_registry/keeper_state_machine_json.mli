(** Keeper state-machine JSON wire encoders.

    No reverse alias in [Keeper_state_machine] (wrapped-library cycle). *)

open Keeper_state_machine

val phase_to_json : phase -> Yojson.Safe.t
val conditions_to_json : conditions -> Yojson.Safe.t
val event_to_json : event -> Yojson.Safe.t
