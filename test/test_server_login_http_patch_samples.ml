(** Can a client actually submit each reference route through the tool?
    The catalog comes solely from the fixture's declared inputs. Only the
    scripted client reads the answer. This is not a model quality score. *)

module Cases = Patch_assistant_cases
module Plan = Server_patch_plan
module Toml = Patchbay_toml
module Jacks = Masc.Patchbay_offered_in_jacks
module Offered = Masc.Patchbay_offered_jacks
module F = Patchbay_first_class
module Client = Test_server_login_http_patch_plan
module U = Yojson.Safe.Util

let catalog (case : Cases.case) =
  let rings = Offered.rings_outside_patch ~installed:[] in
  let at owner =
    let same = F.equal_module_addr owner in
    if not (List.exists same case.catalog) then None
    else
      let listed = List.filter_map (fun (jack : F.out_jack) ->
          if same jack.owner then Some {Offered.jack; produced = rings jack} else None)
          case.silent_outputs in
      let module_out_jacks = listed @ Offered.offered_out_jacks_of_owner ~rings owner in
      Some (Jacks.jacks_of_module {module_addr = owner; finished = false; module_out_jacks})
  in
  (* This script requests each module by address. The full index is
     exercised with the real personal catalog and two owners separately. *)
  let schedules = List.map (fun (key, name) -> key, Some name) case.schedule_targets in
  {Plan.at; schedules; members = Fun.const []; finished_goals = []; index = `Assoc []}

let add (c : Patchbay_signal.cable) =
  `Assoc [
    "from", `String (F.out_jack_to_string c.from_jack);
    "to", `String (F.in_jack_to_string c.to_jack);
    "when", `String (Toml.filter_to_string c.filter);
    "wake", `String (F.wake_mode_to_string c.wake);
    "exclude_actor", `Bool c.exclude_actor;
    "members", (match c.to_members with
      | Every_member -> `Null
      | These_members names -> `List (List.map (fun name -> `String name) names));
    "gate", (match c.gate with None -> `Null | Some g -> `String (Toml.gate_to_string g))
  ]

(* Drive the concrete examples through the producer. A supported output
   must actually hear the event, including a specific Goal and a schedule. *)
let exercise_example (case : Cases.case) (cable : Patchbay_signal.cable) =
  let jack = cable.from_jack in
  let worker, groups = match jack.owner with
    | F.Mod_keeper name -> name, []
    | Mod_group id -> "starter", [id]
    | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _ | Mod_board _
    | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _ | Mod_walk _ -> "starter", []
  in
  let event = match Patchbay_producer.example jack with
    | None -> Alcotest.failf "no example for %s" (F.out_jack_to_string jack)
    | Some (Fixed event) -> event
    | Some (For_goal make) -> make ~goal_id:"launch"
    | Some (For_task make) -> make ~actor:None ~goal:None
    | Some (For_verdict make) -> make ~producer:None ~goal:None
    | Some (For_check make) -> make ~keeper_name:"checker" ~goal:None
    | Some (For_work make) -> make ~keeper_name:worker ~goal:None
    | Some (For_member make) -> make ~keeper_name:worker
    | Some (For_approval make) -> make ~tool_name:None ~goal:None
    | Some (For_member_approval make) ->
        make ~keeper_name:worker ~tool_name:None ~goal:None
    | Some (For_schedule make) ->
        let id = Option.get (F.schedule_id_of_module_addr jack.owner) in
        make ~keeper_name:(List.assoc id case.schedule_targets)
  in
  let envelope = Patchbay_producer.envelope event in
  let groups_of_keeper name = if String.equal name worker then groups else [] in
  Alcotest.(check bool) "example actually rings the projected source" true
    (Patchbay_signal.out_port_matches_fact jack.port envelope.fact
     && List.exists (F.equal_module_addr jack.owner)
          (Patchbay_signal.heard_at ~groups_of_keeper envelope))

(* Reproduce the reference edit through the tools. Only this scripted client
   knows the answer. The next turn starts from the actual checked result,
   including its assigned cable ids, never the reference document. *)
let replay (case : Cases.case) history (active : Toml.patch_doc) (step : Cases.turn) ~prompt ~tools =
  let input = Yojson.Safe.from_string prompt in
  let lines = U.member "plan" input in
  Alcotest.(check string) "the current request" step.request (Client.request_text lines);
  Alcotest.(check (list (pair string string))) "continue through clarifications"
    (List.map (fun (e : Plan.exchange) -> e.request, e.answer) history) (Client.previous_turns input);
  let current = U.member "current_cables" input |> U.to_list |> List.map (fun row ->
      U.member "id" row |> U.to_string, U.to_assoc row)
  in
  Alcotest.(check (slist string String.compare)) "address the last checked connections"
    (List.map (fun (c : Patchbay_signal.cable) -> c.id) active.cables) (List.map fst current);
  List.iter (fun (c : Patchbay_signal.cable) ->
    let sent = List.assoc c.id current in
    List.iter (fun (key, value) ->
      if List.assoc_opt key sent <> Some value then
        Alcotest.failf "the model cannot recover %s of %s from the current draft" key c.id)
      (U.to_assoc (add c))) active.cables;
  List.iter (fun address ->
    let module_ = F.module_addr_to_string address in
    Client.expect module_ true (Client.call tools "patchbay_catalog" (`Assoc ["module", `String module_])))
    case.catalog;
  match step.expected with
  | Wiring patch ->
      List.iter (exercise_example case) patch.cables;
      let change = Patchbay_cable_changes.between ~before:active.cables ~after:patch.cables in
      let ids cables = List.map (fun (c : Patchbay_signal.cable) -> `String c.id) cables in
      let original (c : Patchbay_signal.cable) =
        List.exists (fun (old : Patchbay_signal.cable) ->
            String.equal c.id old.id && Patchbay_cable_changes.same_route old c) case.initial.cables
      in
      let restore, fresh = List.partition original change.added in
      let sources = [U.member "id" (U.index 0 lines) |> U.to_string] in
      Client.expect "reference edit" true
        (Client.propose tools ~sources ~remove:(ids change.removed) ~restore:(ids restore)
           (List.map add fresh));
      Ok ""
  | Reply_only _ ->
      List.iter (fun jack ->
        List.iter (fun address ->
          match address with
          | F.Mod_keeper name ->
              Client.expect "silent port is ineligible" false
                (Client.propose tools [Client.addition ~source:(F.out_jack_to_string jack) name])
          | _ -> ()) case.catalog) case.silent_outputs;
      Ok "answer pending human review"

let scenario suite name () =
  let case = Cases.read suite name in
  let offer = catalog case in
  let read () = Ok offer in
  let check draft = Toml.parse_toml ~id:case.initial.id (Toml.to_toml_string draft)
    |> Result.map_error Toml.parse_error_to_string in
  let unwrap = function Ok value -> value | Error reason -> Alcotest.fail reason in
  let rec play history preview = function
    | [] -> []
    | (step : Cases.turn) :: rest ->
        let edit = match history with
          | [] -> Plan.start case.initial
          | _ :: _ ->
              let cables = Option.map (fun (p : Toml.patch_doc) -> p.cables) preview in
              unwrap (Plan.resume ~read ~check ~history ~preview:cables case.initial)
        in
        let active = Option.value ~default:case.initial preview in
        let turn = replay case history active step in
        let answer, shown, next =
          match unwrap (Plan.ask ~read ~check ~turn ~plan:step.request edit) with
          | Proposed {proposal; _} -> Cases.Proposed proposal.draft, proposal.explanation, Some proposal.draft
          | Replied text -> Cases.Replied (text, Unreviewed), text, preview
          | Restored text -> Cases.Proposed case.initial, text, None
        in
        let history = history @ [{Plan.request = step.request; answer = shown}] in
        answer :: play history next rest
  in
  let answers = play [] None case.turns in
  let pending = List.mapi (fun index (step : Cases.turn) ->
      match step.expected with
      | Wiring _ -> None
      | Reply_only why -> Some (index + 1, Cases.Needs_review why)
    ) case.turns |> List.filter_map Fun.id in
  Alcotest.(check bool) "all edits match and no unreviewed reply gets credit"
    true (Cases.problems case answers = pending)

let suites =
  let tests suite = List.map (fun name ->
      Alcotest.test_case name `Quick (scenario suite name)) (Cases.names suite)
  in
  ["Patch plan reference replay", tests Single;
   "Patch plan edit replay", tests Edits]
