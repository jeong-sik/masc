(* See the interface. *)

let failure_class (refusal : Keeper_gate.refusal) =
  match refusal.stop with
  | Tool_cable_laws.Stop_unjudged _
  | Tool_cable_laws.Stop_path_changed
  | Tool_cable_laws.Stop_path_unread -> Tool_result.Dependency_unavailable
  | Tool_cable_laws.Stop_closed _
  | Tool_cable_laws.Stop_judged _ -> Tool_result.Workflow_rejection
;;

let gate_json refusal = Keeper_gate.decision_to_yojson (Keeper_gate.Refused refusal)

(* A template that does not render is logged and the answer goes out as bare
   data, never as prose written here. *)
let rendered refusal key vars =
  match Prompt_registry.render_prompt_template key vars with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.error
      "gate refusal prompt %s did not render, falling back to the bare data: %s"
      key
      detail;
    Yojson.Safe.to_string (gate_json refusal)
;;

let unjudged_prompt = function
  | Patchbay_judges.Nobody_to_ask -> Prompt_names.keeper_gate_cable_unjudged_nobody_to_ask
  | Patchbay_judges.Every_model_resting ->
    Prompt_names.keeper_gate_cable_unjudged_every_model_resting
  | Patchbay_judges.No_verdict -> Prompt_names.keeper_gate_cable_unjudged_no_verdict
  | Patchbay_judges.Call_withdrawn ->
    Prompt_names.keeper_gate_cable_unjudged_call_withdrawn
;;

let message (refusal : Keeper_gate.refusal) =
  let { Keeper_gate.patch_id; cable_id; judge_id; call_id = _ } = refusal.taken in
  let rendered = rendered refusal in
  match refusal.stop with
  | Tool_cable_laws.Stop_closed reason ->
    rendered
      Prompt_names.keeper_gate_cable_closed
      [ "patch", patch_id
      ; "cable", cable_id
      ; "reason", Patchbay_passage.not_delivered_to_string reason
      ]
  | Tool_cable_laws.Stop_judged (reason, note) ->
    rendered
      Prompt_names.keeper_gate_cable_stopped
      [ "patch", patch_id
      ; "judge", judge_id
      ; "reason", Patch_walk_names.block_reason_name reason
      ; "note", note
      ]
  | Tool_cable_laws.Stop_unjudged silence ->
    rendered (unjudged_prompt silence) [ "patch", patch_id; "judge", judge_id ]
  | Tool_cable_laws.Stop_path_changed ->
    rendered
      Prompt_names.keeper_gate_cable_changed
      [ "patch", patch_id; "cable", cable_id ]
  | Tool_cable_laws.Stop_path_unread ->
    rendered
      Prompt_names.keeper_gate_cable_unread
      [ "patch", patch_id; "cable", cable_id ]
;;

let fields refusal = [ "gate", gate_json refusal ]

let payload refusal =
  Yojson.Safe.to_string
    (`Assoc
       (("error", `String "gate_refused")
        :: ("message", `String (message refusal))
        :: fields refusal))
;;

let to_execution refusal =
  Keeper_tool_execution.failure
    ~class_:(failure_class refusal)
    ~effect_disposition:Tool_result.Proven_pre_effect
    (payload refusal)
;;
