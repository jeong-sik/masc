module FC = Patchbay_first_class
module Producer = Patchbay_producer
module Engine = Patchbay_engine
module Plan = Server_patch_plan
open Result.Syntax

type t = {
  source : FC.out_jack;
  actor : string option;
  tool_name : string option;
  goal : string option;
  (* Only the workspace verdict stream accepts this optional Keeper.
     The same verdict can also ring the producer's narrower outputs. *)
  producer : string option;
}

let uses_source (draft : Patchbay_toml.patch_doc) input =
  List.exists (fun (c : Patchbay_signal.cable) ->
    FC.equal_module_addr c.from_jack.owner input.source.owner
    && (FC.equal_out_port c.from_jack.port input.source.port
        (* A verdict Switch listens to all verdicts, but an example has
           to specify the concrete decision. Never synthesize Out_all. *)
        || (FC.equal_out_port c.from_jack.port FC.Out_all
            && FC.equal_module_addr input.source.owner FC.Mod_verifier))) draft.cables

let read (value : Yojson.Safe.t) =
  let bad = Error "Supply an example source, actor and Goal." in
  let name = function
    | `Null -> Ok None
    | `String text when String.trim text <> "" -> Ok (Some text)
    | _ -> bad
  in
  match value with
  | `Assoc fields ->
      let tools, fields = List.partition (fun (key, _) -> String.equal key "tool_name") fields in
      let work, fields = List.partition (fun (name, _) -> String.equal name "producer") fields in
      (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
       | ["actor", actor; "from", `String address; "goal_id", goal] ->
           let* source = FC.parse_out_jack address in
           let* actor = name actor in
           let* goal = name goal in
           let* producer = match work with
             | [] -> Ok None
             | [_, (`String _ as who)] when FC.equal_module_addr source.owner FC.Mod_verifier -> name who
             | _ -> Error "Only a workspace verdict accepts the Keeper whose work was judged."
           in
           let* tool_name = match tools with
             | [] -> Ok None
             | [_, (`String _ as selected)] -> name selected
             | _ -> bad
           in
           Ok {source; actor; goal; producer; tool_name}
       | _ -> bad)
  | _ -> bad

(* The chooser and the run resolve a port through the same catalogue rules.
   At run time the catalogue is fresh, so a revoked recipient stays hidden.
   Never send the event or the schedule's recipient to the browser. *)
let choice (catalog : Plan.catalog) (source : FC.out_jack) =
  let* () = Plan.require_source catalog source in
  match Producer.example source with
  | None -> Error "Choose a concrete event."
  | Some (For_schedule make) ->
      (match Option.bind (FC.schedule_id_of_module_addr source.owner)
               (fun id -> Option.join (List.assoc_opt id catalog.schedules)) with
       | Some keeper_name when Option.is_some (catalog.at (FC.Mod_keeper keeper_name)) ->
           Ok (Producer.Fixed (make ~keeper_name))
       | _ -> Error "The schedule has no available recipient.")
  | Some ((Fixed _ | For_task _ | For_verdict _ | For_work _ | For_goal _
          | For_check _ | For_member _ | For_approval _ | For_member_approval _) as example) ->
      Ok example

(* A sample describes an event only. No tool arguments or permission to
   invoke a tool are accepted. A Keeper's own approval has a fixed sender. *)
let build (example : Producer.example) {actor; goal; producer; tool_name; _} =
  let invalid = Error "Choose the inputs required by this event." in
  match example, actor, goal, producer, tool_name with
  | Producer.Fixed signal, None, None, None, None -> Ok signal
  | For_task make, _, _, None, None -> Ok (make ~actor ~goal)
  | For_verdict make, None, _, _, None -> Ok (make ~producer ~goal)
  | (For_work make | For_check make), Some keeper_name, _, None, None ->
      Ok (make ~keeper_name ~goal)
  | For_goal make, None, Some goal_id, None, None -> Ok (make ~goal_id)
  | For_member make, Some keeper_name, None, None, None -> Ok (make ~keeper_name)
  | For_approval make, None, _, None, _ -> Ok (make ~tool_name ~goal)
  | For_member_approval make, Some keeper_name, _, None, _ ->
      Ok (make ~keeper_name ~tool_name ~goal)
  | (Fixed _ | For_schedule _ | For_task _ | For_verdict _ | For_work _
    | For_goal _ | For_check _ | For_member _ | For_approval _
    | For_member_approval _), _, _, _, _ -> invalid

let choices ~catalog (draft : Patchbay_toml.patch_doc) (changes : Patchbay_cable_changes.t) =
  let module Seen = Set.Make (String) in
  let collect (seen, rows) (c : Patchbay_signal.cable) =
    let address = FC.out_jack_to_string c.from_jack in
    if Seen.mem address seen then seen, rows
    else
      let seen = Seen.add address seen in
      match choice catalog c.from_jack with
      | Error _ -> seen, rows
      | Ok example ->
          let context = Producer.example_input_name (Producer.example_input example) in
          seen, `Assoc ["from", `String address; "context", `String context] :: rows
  in
  (* A removed source is useful for checking that it no longer delivers. *)
  let _, rows = List.fold_left collect (Seen.empty, []) (draft.cables @ changes.removed) in
  `List (List.rev rows)

let event (catalog : Plan.catalog) input =
  let* example = choice catalog input.source in
  let visible = function
    | None -> Ok ()
    | Some address when Option.is_some (catalog.at address) -> Ok ()
    | Some _ -> Error "Choose an available Keeper, Goal or tool."
  in
  let* () = visible (Option.map (fun name -> FC.Mod_keeper name) input.actor) in
  let* () = visible (Option.map (fun name -> FC.Mod_keeper name) input.producer) in
  let* () = visible (Option.map (fun id -> FC.Mod_goal (Specific_goal id)) input.goal) in
  let* () = visible (Option.map (fun name -> FC.Mod_tool name) input.tool_name) in
  build example input

let projected (decision : Engine.dispatched_effect) =
  let kind = match decision with
    | Wake_keeper _ -> "wake"
    | Passed_on _ -> "forward"
    | Trigger_addon_refresh _ -> "refresh"
    | Trigger_addon_act _ -> "act"
    | Trigger_panel_deliberate _ -> "panel"
    | Trigger_patch_walk _ -> "walk"
    | Withheld_gate_shut _ -> "gate_shut"
    | Withheld_gate_unread _ -> "gate_unread"
    | Withheld_goal_links_unread _ -> "links_unread"
    | Withheld_no_member _ -> "no_member"
    | Withheld_quorum_short _ -> "quorum_short"
    | Withheld_from_keeper {held = Awaits_reading; _}
    | Withheld_delivery_unread _ -> "unread"
    | Withheld_from_keeper {held = Withheld _; _} -> "withheld"
    | Withheld_loop _ -> "loop"
  in
  let ids = Engine.effect_cables decision in
  `Assoc ["kind", `String kind; "cables", `List (List.map (fun id -> `String id) ids)]

let skipped (cable, (reason : Engine.skip_reason)) =
  let code = match reason with
    | Actor_excluded -> "actor_excluded"
    | Goal_mismatch -> "goal_mismatch"
    | Tool_mismatch -> "tool_mismatch"
    | Reference_missing -> "reference_missing"
    | Filter_mismatch -> "filter_mismatch"
    | Branch_mismatch -> "branch_mismatch"
  in
  `Assoc ["cable", `String cable; "reason", `String code]

let report input ({effects; skipped = stops} : Engine.preview) =
  let optional = function None -> `Null | Some value -> `String value in
  let producer = match input.producer with
    | None -> []
    | Some name -> ["producer", `String name]
  in
  let tool = match input.tool_name with
    | None -> []
    | Some name -> ["tool_name", `String name]
  in
  let explanation = match stops with
    | [] -> []
    | _ :: _ -> ["skipped", `List (List.map skipped stops)]
  in
  `Assoc (explanation @ tool @ producer @ ["from", `String (FC.out_jack_to_string input.source);
          "actor", optional input.actor; "goal_id", optional input.goal;
          "effects", `List (List.map projected effects)])

type trial = Selection | Rehearsal | Compare of Patchbay_toml.patch_doc option

(* Mirror the owner committed by Patchbay_kept_sources for these examples.
   In a fresh example the performer of the move is the Keeper supplied.
   A check starter or a Task creator makes no claim of ownership. *)
let example_owner : Producer.t -> string option = function
  | Verdict_given {producer; _} -> producer
  | Task_moved {move = (Submitted _ | Transitioned (Task_claimed | Task_started | Task_done));
                actor; _} -> actor
  | Task_moved {move = (Created | Transitioned (Task_cancelled | Task_released)); _}
  | Check_finished _ | Tool_settled _ | Keeper_turn_closed _ | Approval_moved _
  | Schedule_due _ | Addon_output_committed _ | Addon_exact_requested _
  | Addon_action_completed _
  | Group_all_idle _ | Goal_recorded _ | Board_moved _ | Panel_finished _ | Walk_finished _ -> None

(* Keep every other field, including the producer of the work. The Goal
   of a Goal event is its subject and cannot be removed. *)
let without_goal : Producer.t -> Producer.t option = function
  | Task_moved move -> Some (Task_moved {move with goals = Goals_linked []})
  | Verdict_given verdict -> Some (Verdict_given {verdict with goals = Goals_linked []})
  | Check_finished check -> Some (Check_finished {check with goals = Goals_linked []})
  | Approval_moved ({task = Some (task_id, _); _} as approval) ->
      Some (Approval_moved {approval with task = Some (task_id, Goals_linked [])})
  | Tool_settled _ | Keeper_turn_closed _ | Approval_moved {task = None; _} | Schedule_due _
  | Addon_output_committed _ | Addon_exact_requested _
  | Addon_action_completed _ | Group_all_idle _
  | Goal_recorded _ | Board_moved _ | Panel_finished _ | Walk_finished _ -> None

let preview ~config ~(caller : Server_patch_plan_runtime.caller) ~catalog ~draft ~trial input =
  let* first = event catalog input in
  let reading = Runtime_account_access.reading_of_trusted caller.trusted in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let decide = Patchbay_routing.preview_draft ~config ~reading ~caller:caller.who
      ~source:input.source.owner ~owner:(example_owner first) in
    let run patch sample producer =
      match decide ~patch producer with
      | None -> Error "The example does not originate at this source. Check its group membership."
      | Some decision -> Ok (report sample decision)
    in
    let* primary = run draft input first in
    let* other = match trial, input.goal with
      | Compare (Some previous), _ -> run previous input first
      | Compare None, _ -> Ok (report input {effects = []; skipped = []})
      | Rehearsal, Some _ ->
          (match without_goal first with
           | None -> Ok `Null
           | Some second -> run draft {input with goal = None} second)
      | Selection, _ | Rehearsal, None -> Ok `Null
    in
    Ok (primary, other))
