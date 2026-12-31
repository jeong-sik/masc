(* A manual cross-language test. The Dashboard supplies TOML and the
   concrete outputs the user chose. Only the Dashboard side knows the
   intended recipients. No installed workspace, dispatcher or model. *)
module Engine = Patchbay_engine
module F = Patchbay_first_class
module P = Patchbay_producer
module Roles = Patchbay_loop_laws.Roles
module T = Patchbay_toml
module U = Yojson.Safe.Util

let or_fail context = function
  | Ok x -> x
  | Error why -> failwith (context ^ ": " ^ why)

let member = "sender"

let group id members : Engine.group_roster =
  { group_id = or_fail "group" (F.validate_slug id); members }

(* A course uses a different roster and Goal from the role-by-role controls.
   Supply a fact about availability, never the result of a cable or a Switch. *)
type scene = {
  goal_id : string;
  rosters : Engine.group_roster list;
  pending : Engine.group_roster option;
  eval_gate : assuming:(F.slug * string) option ->
              Patchbay_signal.gate_condition -> Engine.gate_reading;
}

let baseline = {
  goal_id = "pilot";
  rosters = [group "builders" [member, Engine.Member_busy;
                 "ready", Engine.Member_idle; "busy", Engine.Member_busy]];
  pending = None;
  eval_gate = (fun ~assuming:_ _ -> failwith "Unexpected Gate in a baseline recipe");
}

(* A missing group file still has the Keeper declarations naming that
   group. As in Patchbay_group_rosters.group_scan, these declarations
   are possible seats, not a readable list from which to assign one. *)
let scan rosters pending gid =
  let same (row : Engine.group_roster) = F.equal_slug row.group_id gid in
  match pending with
  | Some row when same row -> Roles.Pending (List.map fst row.members)
  | None | Some _ -> if List.exists same rosters then Roles.Listed else Roles.Absent

let course ~idle =
  let team id =
    let desk = if idle = Some false then Engine.Member_busy else Engine.Member_idle in
    group id [id ^ "-desk", desk; id ^ "-lead", Engine.Member_busy]
  in
  let others = [team "finance"; team "qa"; team "ops"] in
  let rosters, pending = match idle with
    | Some _ -> team "legal" :: others, None
    | None -> others, Some (team "legal")
  in
  let rec eval_gate ~assuming = function
    | Patchbay_signal.Gate_group_has_idle id ->
        let visible = List.exists (fun (row : Engine.group_roster) ->
          F.equal_slug row.group_id id &&
          List.exists (fun (_, status) -> Roles.resting status) row.members) rosters in
        let reserved = Roles.reserve F.equal_slug id assuming in
        Roles.idle String.equal visible reserved (scan rosters pending id) []
    | Gate_not condition -> Patchbay_loop_laws.Cable.invert (eval_gate ~assuming condition)
    | Gate_const _ | Gate_approval_clear
    | Gate_goal_phase_is _ | Gate_all _ -> failwith "Unexpected Gate in the course"
  in
  { goal_id = "rollout"; rosters; pending; eval_gate }

let example scene (source : F.out_jack) =
  let goal = Some scene.goal_id in
  let sender =
    let from_group (row : Engine.group_roster) =
      match row.members with
      | (first, _) :: _ when F.equal_module_addr source.owner (F.Mod_group row.group_id) ->
          Some first
      | [] | _ :: _ -> None
    in
    Option.value (List.find_map from_group scene.rosters) ~default:member
  in
  match P.example source with
  | Some (Fixed event) -> event
  | Some (For_goal make) -> make ~goal_id:scene.goal_id
  | Some (For_task make) -> make ~actor:(Some member) ~goal
  | Some (For_verdict make) -> make ~producer:(Some member) ~goal
  | Some (For_work make | For_check make) -> make ~keeper_name:sender ~goal
  | Some (For_member make) -> make ~keeper_name:sender
  | Some (For_approval make) -> make ~tool_name:None ~goal
  | Some (For_member_approval make) -> make ~keeper_name:sender ~tool_name:None ~goal
  | Some (For_schedule _) | None ->
      failwith ("No independent example for " ^ F.out_jack_to_string source)

(* Touch only the Goal links on the very same event. A Goal event cannot
   lose its subject, and other facts do not carry Task links. *)
let relink : P.t -> (P.task_goals -> P.t) option = function
  | Task_moved row -> Some (fun goals -> P.Task_moved {row with goals})
  | Verdict_given row -> Some (fun goals -> P.Verdict_given {row with goals})
  | Check_finished row -> Some (fun goals -> P.Check_finished {row with goals})
  | Approval_moved ({task = Some (id, _); _} as row) ->
      Some (fun goals -> P.Approval_moved {row with task = Some (id, goals)})
  | Tool_settled _ | Keeper_turn_closed _ | Approval_moved {task = None; _} | Schedule_due _
  | Addon_output_committed _ | Addon_exact_requested _
  | Addon_action_completed _ | Group_all_idle _
  | Goal_recorded _ | Board_moved _ | Panel_finished _ | Walk_finished _ -> None

let observation (decision : Engine.dispatched_effect) =
  let kind, receiver = match decision with
    | Wake_keeper {keeper_name; _} -> "wake", [ "receiver", `String keeper_name ]
    | Passed_on _ -> "forward", []
    | Withheld_goal_links_unread _ -> "links_unread", []
    | Withheld_quorum_short {required; available; _} ->
        "quorum_short", ["required", `Int required; "available", `Int available]
    | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_panel_deliberate _
    | Trigger_patch_walk _
    | Withheld_no_member _ | Withheld_from_keeper _
    | Withheld_delivery_unread _ | Withheld_loop _ ->
        failwith ("Unexpected routing outcome on " ^ String.concat ", " (Engine.effect_cables decision))
    | Withheld_gate_shut _ -> "closed", []
    | Withheld_gate_unread _ -> "unread", []
  in
  let cables = List.map (fun id -> `String id) (Engine.effect_cables decision) in
  `Assoc (("kind", `String kind) :: ("cables", `List cables) :: receiver)

let decide ~source ~owner {rosters; pending; eval_gate; goal_id = _} (patch : T.patch_doc) event =
  let run (type answer) (step : answer Engine.routing_step) : answer =
    step ~patches:[patch] ~rosters ~owner_of_subject:(fun ~subject_key:_ -> owner)
      ~eval_gate ~group_scan:(scan rosters pending)
      ~goal_links:(P.goal_links event) (P.envelope event)
  in
  let decisions = run Engine.step_trigger in
  let preview = run (Engine.preview_step ~source) in
  let observed = List.map observation decisions in
  if not (List.equal Yojson.Safe.equal observed (List.map observation preview.effects)) then
    failwith ("Explaining the trial changed delivery in " ^ patch.id);
  let affected = List.concat_map Engine.effect_cables decisions in
  List.iter (fun (id, (_ : Engine.skip_reason)) ->
    if not patch.enabled || List.mem id affected
       || not (List.exists (fun (c : Patchbay_signal.cable) -> String.equal id c.id) patch.cables)
    then failwith ("Invalid skip in " ^ patch.id ^ " on " ^ id)) preview.skipped;
  `List observed

let trial ~owner scene (draft : T.patch_doc) address =
  let source = or_fail address (F.parse_out_jack address) in
  let decide = decide ~source:source.owner ~owner scene in
  let event = example scene source in
  let envelope = P.envelope event in
  if not (Patchbay_signal.out_port_matches_fact source.port envelope.fact
          && List.exists (F.equal_module_addr source.owner) (Engine.heard_at ~rosters:scene.rosters envelope)) then
    failwith ("Example did not ring " ^ address);
  let enabled = {draft with enabled = true} in
  let controls = match relink event with
    | None -> []
    | Some replace ->
        [ "withoutGoal", decide enabled (replace (Goals_linked []));
          "otherGoal", decide enabled (replace (Goals_linked ["elsewhere"]));
          "unreadGoal", decide enabled (replace Goals_unread) ]
  in
  `Assoc (["from", `String address; "disabled", decide draft event;
           "enabled", decide enabled event] @ controls)

let replay row =
  let id = U.member "id" row |> U.to_string in
  let toml = U.member "toml" row |> U.to_string in
  let draft = T.parse_toml ~id toml |> Result.map_error T.parse_error_to_string |> or_fail id in
  if draft.enabled || T.has_operator_authority draft then failwith ("Unsafe default in " ^ id);
  let inputs = U.member "sources" row |> U.to_list |> List.map U.to_string in
  let owner = U.member "owner" row |> U.to_string_option in
  let scene = match U.member "course" row with
    | `Null -> baseline
    | facts -> course ~idle:(U.member "idle" facts |> U.to_bool_option)
  in
  let results = List.map (trial ~owner scene draft) inputs in
  `Assoc ["id", `String id; "trials", `List results]

(* This is the separate, explicit operator path. A request stops at the host.
   Supply each possible ending independently without running a model. *)
let panel_trial row =
  let id = U.member "id" row |> U.to_string in
  let toml = U.member "toml" row |> U.to_string in
  let draft = T.parse_toml ~id toml |> Result.map_error T.parse_error_to_string |> or_fail id in
  if draft.enabled || not (T.has_operator_authority draft) then
    failwith ("Expected a disabled operator draft: " ^ id);
  let source = U.member "source" row |> U.to_string |> F.parse_out_jack |> or_fail id in
  let event = example baseline source in
  let run (step : Engine.step) patches fact =
    step ~patches ~rosters:baseline.rosters ~eval_gate:baseline.eval_gate
      ~owner_of_subject:(fun ~subject_key:_ -> None)
      ~goal_links:(P.goal_links fact) (P.envelope fact)
  in
  let inactive = run Engine.step_trigger [draft] event in
  if not (List.is_empty inactive) then failwith ("Inactive panel ran: " ^ id);
  let active = {draft with enabled = true} in
  match run Engine.step_trigger [active] event with
  | [Trigger_panel_deliberate { patch_id; wiring; subject_key; cable_id; _ }]
    when String.equal patch_id id ->
      let preset = Patchbay_panel_wiring.preset wiring in
      (* A second patch has the very same preset and result ports. Only the
         patch whose request finished may receive the event. *)
      let other = {active with id = id ^ "-peer"} in
      let finish ending =
        let result = P.Panel_finished {
          event_id = "ended"; preset; subject_key; ending;
          run_id = "example"; evidence_digest = "example";
        } in
        let step = Engine.step_panel_end ~patch_id in
        if not (List.is_empty (run step [other; draft] result)) then
          failwith ("Result escaped its disabled patch: " ^ id);
        match run step [other; active] result with
        | [Wake_keeper {patch_id = owner; keeper_name; also_via = []; _}]
          when String.equal id owner -> `String keeper_name
        | _ -> failwith ("Expected one receiver in the requesting patch: " ^ id)
      in
      `Assoc [ "id", `String id; "preset", `String (F.slug_to_string preset);
               "request", `String cable_id;
               "settled", finish P.Settled; "degraded", finish P.Degraded ]
  | _ -> failwith ("Expected a single request for the selected panel: " ^ id)

let () =
  let input = Yojson.Safe.from_channel stdin in
  let run name f = `List (U.member name input |> U.to_list |> List.map f) in
  Yojson.Safe.to_channel stdout
    (`Assoc ["recipes", run "recipes" replay; "panels", run "panels" panel_trial])
