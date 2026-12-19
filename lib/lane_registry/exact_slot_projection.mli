(** Pure join over a bounded retained window. Missing observations do not prove
    that a slot was never attempted. Historical endpoint/time stay on their
    original run and binding; current declarations cannot supply them. [last_*]
    selects only actual dated events. Success/failure require an observed
    finish. An outcome without a finish time stays on its run and is not listed
    here. Run registration time never substitutes for a slot event.
    [declared] is the lane's [slots] in file order with each slot's kind;
    rows follow it, then historical keys in first-seen order. *)
val slots_json :
  owner:Runtime_schema.exact_lane_owner ->
  current_http:(string * Agent_core.Exact_output.binding_observation) list ->
  declared:(Runtime_schema.exact_slot_kind * string) list ->
  runs:Exact_lane_run_registry.run list -> Yojson.Safe.t
