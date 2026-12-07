(** Closed-sum signal algebra, jack addressing, and static graph validation
    for the unified MASC modular patchbay
    ([RFC-a-patch-cable-connects-named-jacks-across-modules]). *)

type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Artifact_ref
  | Addon_output_ref
  | Board_post_ref
  | Turn_receipt_ref

val all_payload_ref_kinds : payload_ref_kind list
val equal_payload_ref_kind : payload_ref_kind -> payload_ref_kind -> bool
val payload_ref_kind_to_string : payload_ref_kind -> string
val payload_ref_kind_of_string : string -> payload_ref_kind option

type payload_ref = {
  kind : payload_ref_kind;
  id : string;
  revision_digest : string;
}

val equal_payload_ref : payload_ref -> payload_ref -> bool

type verdict =
  | Verdict_approved
  | Verdict_rejected

val equal_verdict : verdict -> verdict -> bool
val verdict_to_string : verdict -> string
val verdict_of_string : string -> verdict option

type domain_source =
  | Domain_tasks
  | Domain_goals
  | Domain_verifier
  | Domain_artifacts
  | Domain_board

val equal_domain_source : domain_source -> domain_source -> bool
val domain_source_to_string : domain_source -> string
val domain_source_of_string : string -> domain_source option

type module_addr =
  | Mod_keeper of string
  | Mod_group of Keeper_group_config.id
  | Mod_addon of { run_id : string; installation_id : string }
  | Mod_tool of string
  | Mod_domain of domain_source
  | Mod_utility of string

val equal_module_addr : module_addr -> module_addr -> bool
val module_addr_to_string : module_addr -> string

type trigger_fact =
  | Turn_opened
  | Tool_called of { tool_name : string }
  | Tool_succeeded of { tool_name : string }
  | Tool_failed of { tool_name : string }
  | Turn_closed
  | Task_submitted
  | Task_transitioned of { to_status : string }
  | Goal_phase_changed of { to_phase : string }
  | Verification_verdict of verdict
  | Artifact_published
  | Addon_output_committed of { output_id : string }
  | Addon_action_completed of { action_id : string }
  | Group_all_idle
  | Patch_stalled
  | Barrier_released
  | Quorum_settled

type trigger_envelope = {
  event_id : string;
  source : module_addr;
  subject_key : string;
  fact : trigger_fact;
  refs : payload_ref list;
  actor : string option;
}

type gate_condition =
  | Gate_const of bool
  | Gate_goal_phase_is of { goal_id : string; phase : string }
  | Gate_group_has_idle of Keeper_group_config.id
  | Gate_approval_clear
  | Gate_all of gate_condition list
  | Gate_not of gate_condition

type wake_mode =
  | Wake_now
  | Wake_at_tick
  | Wake_carry

val equal_wake_mode : wake_mode -> wake_mode -> bool
val wake_mode_to_string : wake_mode -> string
val wake_mode_of_string : string -> wake_mode option

type insert_point =
  | Before_turn
  | Before_tool of { tool_filter : string option }
  | After_tool of { tool_filter : string option }
  | Before_transition

type insert_decision =
  | Insert_continue
  | Insert_inject_context of payload_ref list
  | Insert_refuse of { reason : string }
  | Insert_require_approval of { reason : string }

type out_port =
  | Out_trigger_all
  | Out_task_submitted
  | Out_verdict_approved
  | Out_verdict_rejected
  | Out_artifact_published
  | Out_turn_closed
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_addon_output of string
  | Out_addon_action_completed of string
  | Out_group_all_idle
  | Out_stalled
  | Out_utility_fire
  | Out_switch_branch of string

val equal_out_port : out_port -> out_port -> bool
val out_port_to_string : out_port -> string

type out_jack = {
  owner : module_addr;
  port : out_port;
}

type in_port =
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum of int
  | In_addon_refresh
  | In_addon_act of string
  | In_utility_slot of string
  | In_utility_trigger

val equal_in_port : in_port -> in_port -> bool
val in_port_to_string : in_port -> string

type in_jack = {
  target : module_addr;
  port : in_port;
}

type cable_filter =
  | Filter_any
  | Filter_verdict of verdict
  | Filter_tool_name of string
  | Filter_goal_id of string
  | Filter_has_ref of payload_ref_kind

type cable = {
  id : string;
  from_jack : out_jack;
  to_jack : in_jack;
  wake : wake_mode;
  filter : cable_filter;
  exclude_actor : bool;
  gate : gate_condition option;
}

type addon_tool_ref = {
  run_id : string;
  installation_id : string;
  tool_name : string;
}

type insert_scope =
  [ `All_keepers
  | `Group of Keeper_group_config.id
  | `Keeper of string
  ]

type insert_binding = {
  id : string;
  target_scope : insert_scope;
  point : insert_point;
  handler_addon : addon_tool_ref option;
  gate : gate_condition option;
}

type utility_spec =
  [ `Join of string list
  | `Gate of gate_condition
  | `Switch of (string * cable_filter) list
  ]

val produced_ref_kinds : out_port -> payload_ref_kind list
val required_ref_kinds : in_port -> payload_ref_kind list

val out_port_matches_fact : out_port -> trigger_fact -> bool
(** Match an incoming [trigger_fact] against an [out_port]. [Out_trigger_all]
    matches every non-stall fact and returns [false] for [Patch_stalled], which
    matches [Out_stalled] exclusively. [Out_utility_fire] matches
    [Barrier_released]; [Gate] utilities are forwarded internally by
    [Patchbay_engine] via {!equal_out_port} without rewriting [fact]. *)
val filter_matches_envelope : cable_filter -> trigger_envelope -> bool
val envelope_revision_digest : trigger_envelope -> string
(** Deterministic, length-prefixed digest representing the committed revisions
    referenced by an envelope (collision-free across [':'], ['@'], and ['|']),
    used for Sample & Hold feedback loop progression. *)

type validation_error =
  | Empty_cable_id
  | Duplicate_cable_id of string
  | Empty_utility_id
  | Duplicate_utility_id of string
  | Invalid_join_slots of { utility_id : string; reason : string }
  | Invalid_switch_branches of { utility_id : string; reason : string }
  | Invalid_quorum of { cable_id : string; required : int }
  | Empty_port_identifier of { cable_id : string; detail : string }
  | Incompatible_module_port of { cable_id : string; detail : string }
  | Undeclared_utility of { cable_id : string; utility_id : string }
  | Undeclared_join_slot of {
      cable_id : string;
      utility_id : string;
      slot : string;
    }
  | Undeclared_switch_branch of {
      cable_id : string;
      utility_id : string;
      branch : string;
    }
  | Incompatible_payload_ref of {
      cable_id : string;
      required : payload_ref_kind;
      produced : payload_ref_kind list;
    }
  | Combinational_utility_cycle of string list
  | Turnless_addon_cycle of string list
  | Conflicting_tool_filter of {
      cable_id : string;
      source_tool : string;
      filter_tool : string;
    }

val validation_error_to_string : validation_error -> string

val validate_graph :
  utilities:(string * utility_spec) list ->
  cables:cable list ->
  (unit, validation_error list) result
(** Validate utility declarations, jack/module compatibility, quorum bounds,
    slot/branch references, guaranteed-disjoint payload ref requirements,
    [Mod_tool] vs [Filter_tool_name] consistency, absence of 0-delay
    combinational [Utility -> ... -> Utility] cycles, and absence of turnless
    cycles composed solely of [Mod_addon] and/or [Mod_utility] via deterministic
    Tarjan SCC. Every feedback cycle must traverse at least one turn-bearing
    actor ([Mod_keeper] or [Mod_group]). *)

type cross_patch_cycle = {
  patch_ids : string list;
  path : string list;
}

val cross_patch_cycle_to_string :
  ?for_patch_id:string -> cross_patch_cycle -> string
(** Format a turnless cycle from {!validate_patch_union}. When [for_patch_id]
    is supplied, explicitly names the conflicting peer patch ID(s). *)

val validate_patch_union :
  (string * (string * utility_spec) list * cable list) list ->
  (unit, cross_patch_cycle list) result
(** Validate the union graph of [(patch_id, utilities, cables)] entries using
    deterministic Tarjan SCC over turnless nodes: utility vertices are scoped by
    [(patch_id, utility_id)] (preventing cross-patch name collisions), add-on
    vertices [{ run_id; installation_id }] are shared across patches, and edges
    break at turn-bearing actors ([Mod_keeper], [Mod_group]). Each non-trivial
    SCC returns sorted unique participating [patch_ids] and a deterministic
    witness cycle [path] ([v0; ...; v0]). *)
