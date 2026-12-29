(* A manual cross-language test. The Dashboard supplies TOML and the
   concrete outputs the user chose. Only the Dashboard side knows the
   intended recipients. No installed workspace, dispatcher or model. *)
module Engine = Patchbay_engine
module F = Patchbay_first_class
module P = Patchbay_producer
module T = Patchbay_toml
module U = Yojson.Safe.Util

let or_fail context = function
  | Ok x -> x
  | Error why -> failwith (context ^ ": " ^ why)

let member = "sender"

let rosters : Engine.group_roster list =
  [{ group_id = or_fail "group" (F.validate_slug "builders");
     members = [member, Engine.Member_busy; "ready", Engine.Member_idle; "busy", Engine.Member_busy] }]

let example (source : F.out_jack) =
  let goal = Some "pilot" in
  match P.example source with
  | Some (Fixed event) -> event
  | Some (For_goal make) -> make ~goal_id:"pilot"
  | Some (For_task make) -> make ~actor:(Some member) ~goal
  | Some (For_verdict make) -> make ~producer:(Some member) ~goal
  | Some (For_work make | For_check make) -> make ~keeper_name:member ~goal
  | Some (For_member make) -> make ~keeper_name:member
  | Some (For_schedule _) | None ->
      failwith ("No independent example for " ^ F.out_jack_to_string source)

(* Touch only the Goal links on the very same event. A Goal event cannot
   lose its subject, and other facts do not carry Task links. *)
let relink : P.t -> (P.task_goals -> P.t) option = function
  | Task_moved row -> Some (fun goals -> P.Task_moved {row with goals})
  | Verdict_given row -> Some (fun goals -> P.Verdict_given {row with goals})
  | Check_finished row -> Some (fun goals -> P.Check_finished {row with goals})
  | Tool_settled _ | Keeper_turn_closed _ | Approval_moved _ | Schedule_due _
  | Addon_output_committed _ | Addon_action_completed _ | Group_all_idle _
  | Goal_recorded _ | Board_moved _ | Fusion_finished _ | Walk_finished _ -> None

let observation (decision : Engine.dispatched_effect) =
  let kind, receiver = match decision with
    | Wake_keeper {keeper_name; _} -> "wake", [ "receiver", `String keeper_name ]
    | Passed_on _ -> "forward", []
    | Withheld_goal_links_unread _ -> "links_unread", []
    | Withheld_quorum_short {required; available; _} ->
        "quorum_short", ["required", `Int required; "available", `Int available]
    | Trigger_addon_refresh _ | Trigger_addon_act _ | Trigger_fusion_deliberate _
    | Trigger_patch_walk _ | Withheld_gate_shut _ | Withheld_gate_unread _
    | Withheld_no_member _ | Withheld_from_keeper _
    | Withheld_delivery_unread _ | Withheld_loop _ ->
        failwith ("Unexpected routing outcome on " ^ String.concat ", " (Engine.effect_cables decision))
  in
  let cables = List.map (fun id -> `String id) (Engine.effect_cables decision) in
  `Assoc (("kind", `String kind) :: ("cables", `List cables) :: receiver)

let decide ~owner patch event =
  let decisions = Engine.step_trigger ~patches:[patch] ~rosters
    ~owner_of_subject:(fun ~subject_key:_ -> owner)
    ~eval_gate:(fun ~assuming:_ _ -> failwith "Unexpected Gate in a baseline recipe")
    ~goal_links:(P.goal_links event) (P.envelope event)
  in
  `List (List.map observation decisions)

let trial ~owner (draft : T.patch_doc) address =
  let decide = decide ~owner in
  let source = or_fail address (F.parse_out_jack address) in
  let event = example source in
  let envelope = P.envelope event in
  if not (Patchbay_signal.out_port_matches_fact source.port envelope.fact
          && List.exists (F.equal_module_addr source.owner) (Engine.heard_at ~rosters envelope)) then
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
  let results = List.map (trial ~owner draft) inputs in
  `Assoc ["id", `String id; "trials", `List results]

let () =
  let inputs = Yojson.Safe.from_channel stdin |> U.to_list in
  Yojson.Safe.to_channel stdout (`List (List.map replay inputs))
