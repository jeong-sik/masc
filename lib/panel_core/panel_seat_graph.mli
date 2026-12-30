(** Operator wiring for the seats of a panel preset. *)
type node = Input | Seat of Panel_types.seat | Output
type cable = { source : node; target : node }
type t = cable list

val node_to_yojson : node -> Yojson.Safe.t
val equal_node : node -> node -> bool
val node_to_string : node -> string

val nodes : Panel_policy.Validated_preset.t -> node list

type error =
  | Invalid_declaration of string
  | Unknown_seat of Panel_types.seat
  | Invalid_cable of cable
  | Duplicate_cable of cable
  | Cycle of node
  | Missing_output
  | Multiple_outputs
  | Unreachable_output
  | Panel_results_mismatch of { expected : string list; actual : string list }

val error_to_string : error -> string

type judge_step = private {
  role : Panel_types.judge_role;
  identity : string;
  spec : Panel_policy.judge_spec;
  panel_inputs : string list;
  judge_inputs : Panel_types.judge_role list;
}

type plan = private {
  preset : Panel_policy.Validated_preset.t;
  panels : Panel_policy.panel_group list;
  judge_waves : judge_step list list;
  terminal : Panel_types.judge_role;
}

val validate_preset : Panel_policy.Validated_preset.t -> t -> (plan, error) result
(** Every cable is checked. A seat runs only if it lies on a path from Input
    to Output. Each judge receives its own wired inputs in cable order. *)
