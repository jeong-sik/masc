(** Operator wiring for the seats of an effective Fusion preset. *)
type node = Input | Seat of Fusion_types.seat | Output
type cable = { source : node; target : node }
type t = cable list

val node_to_yojson : node -> Yojson.Safe.t
val node_of_yojson : Yojson.Safe.t -> (node, string) result
val to_yojson : t -> Yojson.Safe.t
val of_yojson : Yojson.Safe.t -> (t, string) result
val equal_node : node -> node -> bool
val node_to_string : node -> string

val nodes : Fusion_policy.Validated_preset.t -> node list
val default : Fusion_policy.Validated_preset.t -> t
(** Without first judges each panel feeds the preset judge. With first judges
    each receives all panels, and their syntheses feed the preset judge. *)

type error =
  | Policy_denied of Fusion_types.deny_reason
  | Profile_unavailable of string
  | Unknown_seat of Fusion_types.seat
  | Invalid_cable of cable
  | Duplicate_cable of cable
  | Cycle of node
  | Missing_output
  | Multiple_outputs
  | Unreachable_output
  | Panel_results_mismatch of { expected : string list; actual : string list }

val error_to_string : error -> string

type judge_step = private {
  role : Fusion_types.judge_role;
  identity : string;
  spec : Fusion_policy.judge_spec;
  panel_inputs : string list;
  judge_inputs : Fusion_types.judge_role list;
}

type plan = private {
  preset : Fusion_policy.Validated_preset.t;
  panels : Fusion_policy.panel_group list;
  judge_waves : judge_step list list;
  terminal : Fusion_types.judge_role;
}

val validate_preset : Fusion_policy.Validated_preset.t -> t -> (plan, error) result
val validate : ?roster:Fusion_types.roster -> policy:Fusion_policy.t -> preset:string -> t -> (plan, error) result
(** Every cable is checked. A seat runs only if it lies on a path from Input
    to Output. Each judge receives its own wired inputs in cable order. *)
