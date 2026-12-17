(* The example patches under docs/examples/patches are the first thing a person
   copies into the rack. The dashboard test reads them with its own copy of the
   server's rules. This test reads them with the server's own parser and the
   server's answer to whether a jack rings ([Patchbay_jack_rings.can_ring]).

   The office scenarios under fixtures/patchbay_scenarios are patches written
   for work that people do in an office: a complaint, a document that needs
   approvals, a month-end close, a notice page. They go through the same checks,
   plus one more:
   from the group where the work starts, the cables reach the group where it
   ends. *)

module Toml = Patchbay_toml
module FC = Patchbay_first_class

let examples_dir = "../docs/examples/patches"
let scenarios_dir = "fixtures/patchbay_scenarios"
let slack_guest_example = "slack-guest-answer-patch.toml"

let patch_names dir =
  Sys.readdir dir |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name ".toml")
  |> List.sort String.compare

let read_file path = In_channel.with_open_bin path In_channel.input_all

let parse_patch dir name =
  let id = Filename.remove_extension name in
  match Toml.parse_toml ~id (read_file (Filename.concat dir name)) with
  | Ok doc -> doc
  | Error error ->
      Alcotest.failf "%s does not parse: %s" name
        (Toml.parse_error_to_string error)

let test_the_directory_holds_patches dir () =
  Alcotest.(check bool)
    "a missing directory or an empty one would let every other test pass"
    true
    (patch_names dir <> [])

let test_every_patch_parses_with_the_server_parser dir () =
  List.iter (fun name -> ignore (parse_patch dir name)) (patch_names dir)

let test_a_patch_written_out_and_read_back_is_the_same_patch dir () =
  List.iter
    (fun name ->
      let doc = parse_patch dir name in
      let rendered = Toml.to_toml_string doc in
      match Toml.parse_toml ~id:doc.Toml.id rendered with
      | Error error ->
          Alcotest.failf "%s: the written patch does not parse: %s" name
            (Toml.parse_error_to_string error)
      | Ok reparsed ->
          Alcotest.(check string)
            (name ^ " writes the same text twice")
            rendered
            (Toml.to_toml_string reparsed);
          Alcotest.(check bool)
            (name ^ " reads back as the same patch")
            true (reparsed = doc))
    (patch_names dir)

(* The add-on a module address names, if it names one. *)
let addon_named (addr : FC.module_addr) =
  match addr with
  | FC.Mod_addon { run_id; installation_id } -> Some (run_id, installation_id)
  | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_tool _
  | FC.Mod_utility _
  | FC.Mod_walk _ ->
      None

(* An example names add-ons that a person installs before using it. Each
   add-on the patch names is taken as installed the way the patch expects:
   announcing every output a cable of the patch starts from, and taking
   actions. What is left to decide whether a cable rings is the patch's own
   wiring. *)
let addons_the_patch_expects (doc : Toml.patch_doc) :
    Patchbay_jack_rings.installed_addon list =
  let cables = doc.Toml.cables in
  List.concat_map
    (fun (cable : Patchbay_signal.cable) ->
      List.filter_map addon_named [ cable.from_jack.FC.owner; cable.to_jack.FC.target ])
    cables
  |> List.sort_uniq compare
  |> List.map (fun (run_id, installation_id) ->
         let outputs =
           List.filter_map
             (fun (cable : Patchbay_signal.cable) ->
               if
                 addon_named cable.from_jack.FC.owner
                 = Some (run_id, installation_id)
               then
                 match Patchbay_jack_rings.source cable.from_jack with
                 | Patchbay_jack_rings.Addon_output output_id -> Some output_id
                 | Patchbay_jack_rings.Observer
                 | Patchbay_jack_rings.Guest_inbox
                 | Patchbay_jack_rings.Utility_output
                 | Patchbay_jack_rings.Addon_action _
                 | Patchbay_jack_rings.Addon_any ->
                     None
               else None)
             cables
         in
         { Patchbay_jack_rings.run_id; installation_id; outputs; actions = Package_actions })

let test_every_cable_starts_from_a_jack_something_rings dir () =
  let docs = List.map (fun name -> (name, parse_patch dir name)) (patch_names dir) in
  let others = List.map snd docs in
  let silent =
    List.concat_map
      (fun (name, doc) ->
        let rings =
          Patchbay_jack_rings.can_ring
            ~installed:(addons_the_patch_expects doc)
            (Patchbay_jack_rings.In_patch { patch = doc; others })
        in
        List.filter_map
          (fun (cable : Patchbay_signal.cable) ->
            if rings cable.from_jack then None
            else
              Some
                (Printf.sprintf "%s: cable %s starts from %s" name cable.id
                   (FC.out_jack_to_string cable.from_jack)))
          doc.Toml.cables)
      docs
  in
  Alcotest.(check (list string))
    "cables that start from a jack nothing rings" [] silent

(* Each scenario names the group where the work starts and the group where it
   ends. A new fixture has to add its row, so a scenario never goes untested
   by being forgotten here. *)
let scenarios =
  [ ("01-civil-complaint.toml", "group:complaint-inbox", "group:reply-desk")
  ; ( "02-approval-document.toml"
    , "group:drafters"
    , "group:records-office" )
  ; ("03-month-end-close.toml", "group:finance-office", "group:reporters")
  ; ("04-notice-page-check.toml", "group:notice-writers", "group:publishers")
  ]

let test_every_scenario_has_its_start_and_end_named () =
  Alcotest.(check (list string))
    "the fixtures and the table list the same files"
    (patch_names scenarios_dir)
    (List.sort String.compare (List.map (fun (file, _, _) -> file) scenarios))

(* A rework cable (a rejected verdict, a rejection whose flaws did not
   shrink, or carry) does not carry the work toward its end, so it is left
   out when asking whether the end is reached. Every cable, those included,
   still has to start at a module the work reaches. *)
let moves_the_work_on (cable : Patchbay_signal.cable) =
  (not (FC.equal_wake_mode cable.wake FC.Wake_carry))
  && not (FC.equal_out_port cable.from_jack.FC.port FC.Out_verdict_rejected)
  && not (FC.equal_out_port cable.from_jack.FC.port FC.Out_verdict_stopped)

(* Modules the work can reach from [start], following each forward cable from
   the module that rings to the module it plugs into. *)
let reached_from start (doc : Toml.patch_doc) =
  let edges =
    List.filter_map
      (fun (cable : Patchbay_signal.cable) ->
        if moves_the_work_on cable then
          Some
            ( FC.module_addr_to_string cable.from_jack.FC.owner
            , FC.module_addr_to_string cable.to_jack.FC.target )
        else None)
      doc.Toml.cables
  in
  let rec grow reached =
    let grown =
      List.fold_left
        (fun acc (source, target) ->
          if List.mem source acc && not (List.mem target acc) then
            target :: acc
          else acc)
        reached edges
    in
    if List.length grown = List.length reached then reached else grow grown
  in
  grow [ start ]

let test_the_work_reaches_its_end_and_no_cable_is_cut_off () =
  List.iter
    (fun (file, start, finish) ->
      let doc = parse_patch scenarios_dir file in
      let reached = reached_from start doc in
      Alcotest.(check bool)
        (file ^ ": the work started at " ^ start ^ " reaches " ^ finish)
        true
        (List.mem finish reached);
      let cut_off =
        List.filter_map
          (fun (cable : Patchbay_signal.cable) ->
            let source = FC.module_addr_to_string cable.from_jack.FC.owner in
            if List.mem source reached then None
            else
              Some
                (Printf.sprintf "%s: cable %s starts at %s" file cable.id
                   source))
          doc.Toml.cables
      in
      Alcotest.(check (list string))
        (file ^ ": cables that nothing reaches") [] cut_off)
    scenarios

(* The Slack guide hands this patch to an operator who changes the Keeper's
   name and turns it on. The walk laws take it as it then stands, and it
   names its walk for that Keeper's guests. *)
let test_the_slack_guest_example_answers_once_turned_on () =
  let keeper = "concierge" in
  let doc = parse_patch "../docs/examples" slack_guest_example in
  Alcotest.(check bool) "handed out turned off" false doc.Toml.enabled;
  let turned_on = { doc with Toml.enabled = true } in
  Alcotest.(check (list string))
    "refusals" []
    (Patchbay_walks.check
       ~is_operator_keeper:(String.equal keeper)
       [ (turned_on.id, turned_on.walks, turned_on.cables) ]
     |> List.map Patchbay_walks.refusal_to_string);
  (match Toml.parse_toml ~id:doc.Toml.id (Toml.to_toml_string turned_on) with
   | Ok reparsed ->
       Alcotest.(check bool) "reads back as written" true (reparsed = turned_on)
   | Error error ->
       Alcotest.failf "the written patch does not parse: %s"
         (Toml.parse_error_to_string error));
  Alcotest.(check (option string))
    "the walk that answers" (Some "answer")
    (Patchbay_walks.guest_walk ~keeper turned_on.walks turned_on.cables
     |> Option.map (fun (walk : Patchbay_walks.walk) ->
            FC.slug_to_string walk.Patchbay_walks.id))

let suite_for label dir =
  ( label
  , [ Alcotest.test_case "the directory holds patches" `Quick
        (test_the_directory_holds_patches dir)
    ; Alcotest.test_case "every patch parses with the server parser" `Quick
        (test_every_patch_parses_with_the_server_parser dir)
    ; Alcotest.test_case "a patch written out and read back is the same patch"
        `Quick
        (test_a_patch_written_out_and_read_back_is_the_same_patch dir)
    ; Alcotest.test_case "every cable starts from a jack something rings"
        `Quick
        (test_every_cable_starts_from_a_jack_something_rings dir)
    ] )

let () =
  Alcotest.run "patchbay_example_patches"
    [ suite_for "docs/examples/patches" examples_dir
    ; suite_for "fixtures/patchbay_scenarios" scenarios_dir
    ; ( "office scenarios"
      , [ Alcotest.test_case "every scenario has its start and end named"
            `Quick test_every_scenario_has_its_start_and_end_named
        ; Alcotest.test_case
            "the work reaches its end and no cable is cut off" `Quick
            test_the_work_reaches_its_end_and_no_cable_is_cut_off
        ] )
    ; ( "Slack guests"
      , [ Alcotest.test_case "the guide's patch answers once turned on" `Quick
            test_the_slack_guest_example_answers_once_turned_on
        ] )
    ]
