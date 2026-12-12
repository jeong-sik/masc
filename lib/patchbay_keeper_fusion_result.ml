module FC = Patchbay_first_class
module R = Patchbay_fusion_receipt
module Evidence = Fusion_evidence_store
module S = Patchbay_signal

let ( let* ) = Result.bind
let is_result (pointer : FC.payload_ref) = FC.equal_payload_ref_kind pointer.kind FC.Fusion_run_ref
let has_result (event : S.trigger_envelope) = List.exists is_result event.refs

let selected_schedule receipt ~schedule_id =
  let digest = Patchbay_engine.wake_receipt_to_yojson receipt |> Yojson.Safe.to_string |> Evidence.sha256_hex in
  `Assoc ["id", `String schedule_id; "receipt_digest", `String digest]

type workspace_authority = Active_workspace of Yojson.Safe.t | Inactive_workspace | Workspace_unknown

let workspace_authority config =
  match Runtime_account_access.keeper_access_environment () with
  | No_keeper_access -> Workspace_unknown
  | Test_operator_access -> Active_workspace (`Assoc ["test_workspace", `String (Workspace.masc_dir config)])
  | Multi_account_zone zone ->
      (match Authz_zone.read zone with
       | Error _ -> Workspace_unknown
       | Ok trusted ->
           match (trusted :> Authz_zone.snapshot).state.mode with
           | Authz_mode_state.Multi_account id -> Active_workspace (`Assoc ["workspace", `String (Authz_types.Workspace_id.to_string id)])
           | Off _ -> Inactive_workspace
           | Not_bootstrapped -> Workspace_unknown)

let ref_json (pointer : FC.payload_ref) =
  `Assoc ["run_id", `String pointer.id; "revision_digest", `String pointer.revision_digest]

let terminal_port = function
  | S.Fusion_settled -> R.Emit_settled
  | S.Fusion_degraded -> R.Emit_degraded

let verified_result ~masc_dir (event : S.trigger_envelope) (pointer : FC.payload_ref) =
  let* original = R.read_receipt ~masc_dir ~request_id:pointer.id
    |> Result.map_error (fun _ -> "the selected Fusion receipt is unavailable") in
  let terminal_id = R.terminal_event_id pointer.id in
  let related = List.exists (fun (root : S.causal_root) ->
    String.equal root.root_event_id terminal_id && String.equal root.revision_digest pointer.revision_digest) event.causes in
  let verify (row : R.receipt) port digest =
    let direct = match event.fact with
      | S.Fusion_finished {result;_} ->
          String.equal event.event_id terminal_id && String.equal event.subject_key row.subject_key &&
          R.equal_emit_port (terminal_port result) port &&
          Result.fold ~error:(fun _ -> false)
            ~ok:(fun preset -> FC.equal_module_addr event.source (FC.Mod_fusion preset)) (FC.validate_slug row.preset_slug)
      | Group_all_idle | Turn_closed | Task_created | Task_submitted | Task_transitioned _ | Tool_called _
      | Tool_succeeded _ | Tool_failed _ | Verification_verdict _ | Goal_phase_changed _ | Goal_criterion_reviewed
      | Addon_output_committed _ | Addon_action_completed _ | Schedule_tick _
      | Patch_stalled _ | Barrier_released _ -> related in
    if not (direct && String.equal digest pointer.revision_digest) then Error "Fusion result differs from its original terminal"
    else
      let* result = Evidence.read_delivery_result ~masc_dir ~run_id:pointer.id ~expected_digest:digest
        |> Result.map_error (fun _ -> "the selected Fusion evidence is unavailable or has changed") in
      Ok (`Assoc ["ref", ref_json pointer; "result", result]) in
  match original with
  | Some ({phase=R.Terminal_pending_emit {port;evidence_revision_digest};_} as row)
  | Some ({phase=R.Emitted {port;evidence_revision_digest};_} as row) -> verify row port evidence_revision_digest
  | Some {phase=R.Dispatched | R.Queued _;_} | None -> Error "the selected Fusion result has no original terminal"

let grant ~config ~keeper ~principal ~schedule_id (receipt : Patchbay_engine.wake_receipt) =
  match Lane_webhook_binding.keeper_subject keeper with
  | Error _ -> Error "the selected Keeper identity is unavailable"
  | Ok current when not (String.equal current principal) -> Error "the selected Keeper identity changed"
  | Ok _ ->
      let masc_dir = Workspace.masc_dir config in
      let* workspace = match workspace_authority config with
        | Active_workspace id -> Ok id
        | Inactive_workspace | Workspace_unknown -> Error "the selected Keeper workspace is unavailable" in
      let rec read acc = function
        | [] -> Ok (`List (List.rev acc))
        | pointer::rest ->
            let* value = verified_result ~masc_dir receipt.event pointer in
            read (value::acc) rest in
      let* results = read [] (List.filter is_result receipt.event.refs) in
      let selection = Option.fold ~none:`Null ~some:(fun id -> selected_schedule receipt ~schedule_id:id) schedule_id in
      Ok (`Assoc ["keeper",`String keeper; "principal",`String principal; "workspace",workspace;
                  "selection",selection; "results",results])

let render_result value =
  let ( let* ) = Option.bind in
  let text key json = match Json_util.assoc_member_opt key json with
    | Some (`String text) -> Some text | Some _ | None -> None in
  let* outcome = text "outcome" value in
  match outcome with
  | "settled" ->
      let* answer = text "resolved_answer" value in
      let* decision = Json_util.assoc_member_opt "decision" value in
      let* kind = text "kind" decision in
      let* detail = match kind with
        | "answer" -> text "answer" decision
        | "recommend" ->
            let* action = text "action" decision in
            let* rationale = text "rationale" decision in
            Some ("Recommendation: " ^ action ^ "\n" ^ rationale)
        | "insufficient" ->
            (match Json_util.assoc_member_opt "missing" decision with
             | Some (`List rows) ->
                 let missing = List.filter_map (function `String s -> Some s | _ -> None) rows in
                 if List.compare_lengths rows missing = 0 then Some ("Missing: " ^ String.concat ", " missing)
                 else None
             | Some _ | None -> None)
        | _ -> None in
      Some (if answer = "" || answer = detail then detail else answer ^ "\n" ^ detail)
  | "degraded" ->
      let* reason = Json_util.assoc_member_opt "reason" value in
      let* kind = text "kind" reason in
      let details = List.filter_map (fun key -> match Json_util.assoc_member_opt key reason with
        | Some (`String v) -> Some (key ^ "=" ^ v)
        | Some (`Int v) -> Some (key ^ "=" ^ string_of_int v)
        | Some _ | None -> None) ["cause";"ref_kind";"answered";"required";"total"] in
      Some (String.concat " " (("Degraded: " ^ kind)::details))
  | _ -> None

type recipient = Current | Changed | Uncertain

let recipient ~config ~keeper grant =
  let field key = Json_util.assoc_member_opt key grant in
  let saved =
    let ( let* ) = Option.bind in
    let string key = match field key with Some (`String s) -> Some s | Some _ | None -> None in
    let* owner = string "keeper" in
    let* fingerprint = string "principal" in
    let* _ = Agent_core_sha256.consistent_of_hex_opt fingerprint in
    match field "workspace" with
    | Some (`Assoc [("workspace" | "test_workspace"), `String id] as original)
      when owner = keeper && id <> "" -> Some (original, fingerprint)
    | Some _ | None -> None in
  match workspace_authority config with
  | Workspace_unknown -> Uncertain
  | Inactive_workspace -> Changed
  | Active_workspace current ->
    match saved with
    | Some (original,fingerprint) ->
      if original <> current then Changed else
        (match Lane_webhook_binding.keeper_subject keeper with
         | Ok principal -> if principal = fingerprint then Current else Changed
         | Error _ ->
             (match Runtime_account_access.engine_keeper_admission keeper with
              | Owner_disabled _ | Unregistered_keeper -> Changed
              | Authz_uncertain | Registered_operator_keeper | Active_person_keeper _ -> Uncertain))
    | None -> Uncertain

let render_grant ~selected ~refs grant =
  let ( let* ) = Option.bind in
  let field key = Json_util.assoc_member_opt key grant in
  let* selection = field "selection" in
  if selection <> `Null && not (List.mem selection selected) then None else
  match field "results" with
  | Some (`List results) ->
      let rec render acc expected supplied = match expected,supplied with
        | [],[] when acc <> [] -> Some (List.rev acc)
        | pointer::left, row::right when Json_util.assoc_member_opt "ref" row = Some (ref_json pointer) ->
            let* result = Json_util.assoc_member_opt "result" row in
            let* summary = render_result result in
            let message = "Fusion result " ^ pointer.id ^ "\n" ^ summary in
            render (message::acc) left right
        | ([],_ | _::_,_) -> None in
      render [] (List.filter is_result refs) results
  | Some _ | None -> None

type view = Visible of string list | Recipient_changed | Unavailable

let view ~config ~keeper ~selected ~refs grant =
  match recipient ~config ~keeper grant with
  | Changed -> Recipient_changed
  | Uncertain -> Unavailable
  | Current ->
      match render_grant ~selected ~refs grant with
      | Some lines -> Visible lines
      | None -> Unavailable
