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
  {Plan.at; schedules; finished_goals = []; index = `Assoc []}

let add (c : Patchbay_signal.cable) =
  `Assoc [
    "from", `String (F.out_jack_to_string c.from_jack);
    "to", `String (F.in_jack_to_string c.to_jack);
    "when", `String (Toml.filter_to_string c.filter);
    "wake", `String (F.wake_mode_to_string c.wake);
    "exclude_actor", `Bool c.exclude_actor;
    "gate", (match c.gate with None -> `Null | Some g -> `String (Toml.gate_to_string g))
  ]

(* Drive the concrete examples through the producer. A supported output
   must actually hear the event, including a specific Goal and a schedule. *)
let exercise_example (case : Cases.case) (cable : Patchbay_signal.cable) =
  let jack = cable.from_jack in
  let event = match Patchbay_producer.example jack with
    | None -> Alcotest.failf "no example for %s" (F.out_jack_to_string jack)
    | Some (Fixed event) -> event
    | Some (For_goal make) -> make ~goal_id:"launch"
    | Some (For_task make) -> make ~actor:None ~goal:None
    | Some (For_check make) -> make ~keeper_name:"starter"
    | Some (For_schedule make) ->
        let id = Option.get (F.schedule_id_of_module_addr jack.owner) in
        make ~keeper_name:(List.assoc id case.schedule_targets)
  in
  let envelope = Patchbay_producer.envelope event in
  Alcotest.(check bool) "example actually rings the projected source" true
    (Patchbay_signal.out_port_matches_fact jack.port envelope.fact
     && List.exists (F.equal_module_addr jack.owner)
          (Patchbay_signal.heard_at ~groups_of_keeper:(fun _ -> []) envelope))

let scenario name () =
  let case = Cases.read name in
  let offer = catalog case in
  let read () = Ok offer in
  let parse text = Toml.parse_toml ~id:"example" text |> Result.map_error Toml.parse_error_to_string in
  let validate draft = parse (Toml.to_toml_string draft) in
  let initial = Test_server_login_http_fixture.get_ok (parse "[patch]\nname = \"Example\"\nenabled = false\n") in
  let turn ~prompt ~tools =
    let input = Yojson.Safe.from_string prompt in
    Alcotest.(check string) "the case's request" case.request (U.member "plan" input |> Client.request_text);
    List.iter (fun address ->
      let module_ = F.module_addr_to_string address in
      Client.expect module_ true (Client.call tools "patchbay_catalog" (`Assoc ["module", `String module_])))
      case.catalog;
    match case.expected with
    | Wiring patch ->
        List.iter (exercise_example case) patch.cables;
        Client.expect "reference proposal" true (Client.propose tools (List.map add patch.cables));
        Ok "checked"
    | Reply_only _ ->
        List.iter (fun jack ->
          List.iter (fun address ->
            match address with
            | F.Mod_keeper name ->
                Client.expect "silent port is ineligible" false
                  (Client.propose tools [Client.addition ~source:(F.out_jack_to_string jack) name])
            | _ -> ()) case.catalog) case.silent_outputs;
        Ok "answer pending human review"
  in
  match Plan.ask ~read ~check:validate ~turn ~plan:case.request (Plan.start initial) with
  | Error why -> Alcotest.fail why
  | Ok (Proposed {proposal; _}) ->
      Alcotest.(check bool) "same routes after validation" true
        (Cases.correct case.expected (Cases.Proposed proposal.draft))
  | Ok (Replied text) ->
      (match case.expected with
       | Wiring _ -> Alcotest.fail "the proposed route was lost"
       | Reply_only _ ->
           Alcotest.(check bool) "no automatic credit for an unreviewed answer" false
             (Cases.correct case.expected (Cases.Replied (text, Unreviewed))))

let suites =
  ["Patch plan reference replay", List.map (fun name ->
       Alcotest.test_case name `Quick (scenario name)) (Cases.names ())]
