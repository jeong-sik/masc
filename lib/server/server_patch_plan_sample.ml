module FC = Patchbay_first_class
module Producer = Patchbay_producer
module Engine = Patchbay_engine
module Plan = Server_patch_plan
open Result.Syntax

type t = { source : FC.out_jack; actor : string option; goal : string option }

let read (value : Yojson.Safe.t) =
  let bad = Error "Supply an example source, actor and Goal." in
  let name = function
    | `Null -> Ok None
    | `String text when String.trim text <> "" -> Ok (Some text)
    | _ -> bad
  in
  match value with
  | `Assoc fields ->
      (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
       | ["actor", actor; "from", `String address; "goal_id", goal] ->
           let* source = FC.parse_out_jack address in
           let* actor = name actor in
           let* goal = name goal in
           Ok {source; actor; goal}
       | _ -> bad)
  | _ -> bad

let choices (draft : Patchbay_toml.patch_doc) (changes : Patchbay_cable_changes.t) =
  let module Seen = Set.Make (String) in
  let collect (seen, rows) (c : Patchbay_signal.cable) =
    let address = FC.out_jack_to_string c.from_jack in
    if Seen.mem address seen then seen, rows
    else
      let seen = Seen.add address seen in
      match Producer.example c.from_jack with
      | None -> seen, rows
      | Some example ->
          let context = match example with
            | Fixed _ | For_schedule _ -> "fixed"
            | For_task _ -> "task"
            | For_goal _ -> "goal"
            | For_check _ -> "check"
          in
          seen, `Assoc ["from", `String address; "context", `String context] :: rows
  in
  let _, rows = List.fold_left collect (Seen.empty, []) (draft.cables @ changes.removed) in
  `List (List.rev rows)

let event (catalog : Plan.catalog) {source; actor; goal} =
  let* () = Plan.require_source catalog source in
  let visible = function
    | None -> Ok ()
    | Some address when Option.is_some (catalog.at address) -> Ok ()
    | Some _ -> Error "Choose an available Keeper or Goal."
  in
  let* () = visible (Option.map (fun name -> FC.Mod_keeper name) actor) in
  let* () = visible (Option.map (fun id -> FC.Mod_goal (Specific_goal id)) goal) in
  match Producer.example source, actor, goal with
  | Some (Fixed event), None, None -> Ok event
  | Some (For_task make), _, _ -> Ok (make ~actor ~goal)
  | Some (For_goal make), None, Some goal_id -> Ok (make ~goal_id)
  | Some (For_check make), Some keeper_name, None -> Ok (make ~keeper_name)
  | Some (For_schedule make), None, None ->
      (match Option.bind (FC.schedule_id_of_module_addr source.owner)
               (fun id -> Option.join (List.assoc_opt id catalog.schedules)) with
       | Some keeper_name when Option.is_some (catalog.at (FC.Mod_keeper keeper_name)) ->
           Ok (make ~keeper_name)
       | _ -> Error "The schedule has no available recipient.")
  | (Some (Fixed _ | For_goal _ | For_check _ | For_schedule _) | None), _, _ ->
      Error "Choose a concrete event and its required inputs."

let projected (decision : Engine.dispatched_effect) =
  let kind = match decision with
    | Wake_keeper _ -> "wake"
    | Passed_on _ -> "forward"
    | Trigger_addon_refresh _ -> "refresh"
    | Trigger_addon_act _ -> "act"
    | Trigger_fusion_deliberate _ -> "panel"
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

let preview ~config ~(caller : Server_patch_plan_runtime.caller) ~catalog ~draft input =
  let* event = event catalog input in
  let reading = Runtime_account_access.reading_of_trusted caller.trusted in
  let effects = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Patchbay_routing.preview_draft ~config ~reading ~caller:caller.who ~patch:draft event)
  in
  let optional = function None -> `Null | Some value -> `String value in
  Ok (`Assoc ["from", `String (FC.out_jack_to_string input.source);
              "actor", optional input.actor; "goal_id", optional input.goal;
              "effects", `List (List.map projected effects)])
