module FC = Patchbay_first_class
module Dock = Patchbay_dock

let unwrap = function Ok value -> value | Error detail -> Alcotest.fail detail

let patch_of body =
  let toml =
    "[patch]\nname = \"Dock\"\ndescription = \"\"\nenabled = true\n" ^ body
  in
  match Patchbay_toml.parse_toml ~id:"dock" toml with
  | Ok doc -> doc
  | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)

let plain body = patch_of ("operator_authority = false\n" ^ body)
let addr raw = unwrap (FC.parse_module_addr raw)
let out_jack raw = unwrap (FC.parse_out_jack raw)
let in_jack raw = unwrap (FC.parse_in_jack raw)
let slug raw = unwrap (FC.validate_slug raw)

let catalog : Dock.catalog =
  { addons =
      [ { run_id = "desk"
        ; installation_id = "composer"
        ; outputs = [ "rows" ]
        ; actions = [ "compose" ]
        ; supports_refresh = true
        }
      ]
  ; keepers = [ "scout"; "reader"; "writer" ]
  ; groups = [ slug "reviewers" ]
  ; goals = []
  ; sub_boards = []
  ; schedules = []
  ; tools = [ "masc_transition" ]
  }

let dock ?(is_admin = false) ?(answers = []) doc subject target =
  unwrap (Dock.dock ~is_admin ~catalog ~peers:[] ~subject ~target ~answers doc)

let docked = function
  | Dock.Docked { doc; focus = _ } -> doc
  | Dock.Needs_answers { questions; rejected } ->
      Alcotest.failf "expected a docked patch, got %d question(s)%s"
        (List.length questions)
        (match rejected with
         | None -> ""
         | Some rejection -> ": " ^ Patchbay_drop.rejection_to_string rejection)
  | Dock.Refused reason ->
      Alcotest.failf "expected a docked patch, refused: %s"
        (Patchbay_drop_board.refusal_reason_to_string reason)

let asked = function
  | Dock.Needs_answers { questions; rejected } ->
      ( List.map (fun (question : Patchbay_drop_intake.intake_question) -> question.field_id) questions
      , Option.is_some rejected )
  | Dock.Docked _ -> Alcotest.fail "expected questions, got a docked patch"
  | Dock.Refused reason ->
      Alcotest.failf "expected questions, refused: %s"
        (Patchbay_drop_board.refusal_reason_to_string reason)

(* The cables of a document as its TOML would name them. *)
let wires (doc : Patchbay_toml.patch_doc) =
  List.map
    (fun (cable : Patchbay_signal.cable) ->
      ( FC.out_jack_to_string cable.from_jack ^ " -> "
        ^ FC.in_jack_to_string cable.to_jack
      , Patchbay_toml.filter_to_string cable.filter ))
    doc.cables

let stored (doc : Patchbay_toml.patch_doc) =
  match Patchbay_toml.parse_toml ~id:doc.id (Patchbay_toml.to_toml_string doc) with
  | Ok again -> again
  | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)

let unwrap_checks checks = List.map Result.is_ok checks
let strings = Alcotest.(list string)
let wire_list = Alcotest.(list (pair string string))

let test_a_cable_dropped_on_a_jack_is_added_with_its_default_wake () =
  let doc =
    docked
      (dock (plain "")
         (Patchbay_drop_board.Drag_cable_from_jack (out_jack "keeper:scout.out.turn_closed"))
         (Patchbay_drop_board.Snap_in_jack (in_jack "keeper:reader.in.inbox")))
  in
  Alcotest.check wire_list "one cable, firing on any signal"
    [ ("keeper:scout.out.turn_closed -> keeper:reader.in.inbox", "any") ]
    (wires doc);
  Alcotest.check wire_list "and the document reads back the same" (wires doc)
    (wires (stored doc))

let test_a_module_dropped_on_a_gap_is_mounted_in_its_own_bay () =
  let doc =
    docked
      (dock (plain "")
         (Patchbay_drop_board.Drag_module_bound (addr "keeper:scout"))
         (Patchbay_drop_board.Snap_bay_gap { insert_index = 0 }))
  in
  Alcotest.check strings "the card is kept on the rack" [ "keeper:scout" ]
    (List.map FC.module_addr_to_string doc.mounted);
  Alcotest.check
    Alcotest.(list (list string))
    "in a pinned bay of its own"
    [ [ "keeper:scout" ] ]
    (List.map
       (fun (bay : Patchbay_bay_layout.bay_pin) ->
         List.map FC.module_addr_to_string bay.modules)
       doc.bays)

let test_a_template_waits_for_its_name_and_then_docks () =
  let subject = Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_keeper in
  let target = Patchbay_drop_board.Snap_bay_gap { insert_index = 0 } in
  Alcotest.check
    Alcotest.(pair strings bool)
    "with no answer it asks which keeper"
    ([ "keeper_name" ], false)
    (asked (dock (plain "") subject target));
  let doc =
    docked
      (dock (plain "") subject target
         ~answers:[ ("keeper_name", Patchbay_drop_intake.Ans_string "writer") ])
  in
  Alcotest.check strings "the named keeper is mounted" [ "keeper:writer" ]
    (List.map FC.module_addr_to_string doc.mounted)

let test_a_card_that_only_sends_refuses_a_cable () =
  match
    dock (plain "")
      (Patchbay_drop_board.Drag_cable_from_jack (out_jack "keeper:scout.out.turn_closed"))
      (Patchbay_drop_board.Snap_in_card (addr "tool:masc_transition"))
  with
  | Dock.Refused (Patchbay_drop_board.Refuse_output_only_target _) -> ()
  | Dock.Refused reason ->
      Alcotest.failf "refused for another reason: %s"
        (Patchbay_drop_board.refusal_reason_to_string reason)
  | Dock.Docked _ | Dock.Needs_answers _ ->
      Alcotest.fail "a tool card took a cable"

let test_a_drag_is_told_which_targets_take_it () =
  let taken =
    unwrap_checks
      (Dock.check_targets ~is_admin:false ~catalog ~peers:[]
         ~subject:
           (Patchbay_drop_board.Drag_cable_from_jack (out_jack "keeper:scout.out.turn_closed"))
         ~targets:
           [ Patchbay_drop_board.Snap_in_jack (in_jack "keeper:reader.in.inbox")
           ; Patchbay_drop_board.Snap_in_card (addr "tool:masc_transition")
           ; Patchbay_drop_board.Snap_bay_gap { insert_index = 0 }
           ]
         (plain ""))
  in
  Alcotest.check
    Alcotest.(list bool)
    "a jack takes the cable; a tool card and a stage gap do not"
    [ true; false; false ] taken

let spliced_patch =
  {|
[[utilities]]
id = "hold"
kind = "gate"
gate = "true"

[[cables]]
id = "task-to-reader"
from = "domain:tasks.out.task_submitted"
to = "keeper:reader.in.inbox"
wake = "carry"
when = "has_ref:task"
exclude_actor = false
|}

let test_a_splice_keeps_the_old_filter_on_the_half_that_leaves_the_same_jack ()
    =
  let doc =
    docked
      (dock (plain spliced_patch)
         (Patchbay_drop_board.Drag_module_bound (addr "utility:hold"))
         (Patchbay_drop_board.Snap_cable_splice { cable_id = "task-to-reader" }))
  in
  Alcotest.check wire_list
    "the task filter stays where the task leaves; the new half fires on any \
     signal"
    [ ("domain:tasks.out.task_submitted -> utility:hold.in.trigger", "has_ref:task")
    ; ("utility:hold.out.fire -> keeper:reader.in.inbox", "any")
    ]
    (List.sort compare (wires doc))

let test_a_splice_keeps_the_named_members_on_the_half_that_reaches_the_group () =
  let patch =
    {|
[[utilities]]
id = "hold"
kind = "gate"
gate = "true"

[[cables]]
id = "task-to-makers"
from = "domain:tasks.out.task_submitted"
to = "group:makers.in.dispatch_one"
members = ["build", "design"]
wake = "carry"
|}
  in
  let doc =
    docked
      (dock (plain patch)
         (Patchbay_drop_board.Drag_module_bound (addr "utility:hold"))
         (Patchbay_drop_board.Snap_cable_splice { cable_id = "task-to-makers" }))
  in
  let named (cable : Patchbay_signal.cable) =
    ( FC.in_jack_to_string cable.to_jack
    , match cable.to_members with
      | Patchbay_signal.Every_member -> []
      | Patchbay_signal.These_members names -> names )
  in
  Alcotest.(check (list (pair string (list string))))
    "the gate takes the signal, and the same two Keepers stay the ones it can reach"
    [ ("group:makers.in.dispatch_one", [ "build"; "design" ]); ("utility:hold.in.trigger", []) ]
    (List.sort compare (List.map named doc.cables))

let looped_patch =
  {|
[[cables]]
id = "scout-to-reader"
from = "keeper:scout.out.turn_closed"
to = "keeper:reader.in.inbox"
wake = "now"
when = "any"
exclude_actor = false
|}

let wake_of (doc : Patchbay_toml.patch_doc) wire =
  List.filter_map
    (fun (cable : Patchbay_signal.cable) ->
      if
        String.equal wire
          (FC.out_jack_to_string cable.from_jack ^ " -> "
          ^ FC.in_jack_to_string cable.to_jack)
      then Some (FC.wake_mode_to_string cable.wake, cable.exclude_actor)
      else None)
    doc.cables

let test_a_cable_that_closes_a_loop_asks_how_the_loop_wakes () =
  let subject =
    Patchbay_drop_board.Drag_cable_from_jack (out_jack "keeper:reader.out.turn_closed")
  in
  let target = Patchbay_drop_board.Snap_in_jack (in_jack "keeper:scout.in.inbox") in
  Alcotest.check
    Alcotest.(pair strings bool)
    "the drop waits on the loop's questions"
    ([ "exclude_actor"; "wake_mode" ], false)
    (asked (dock (plain looped_patch) subject target));
  let doc =
    docked
      (dock (plain looped_patch) subject target
         ~answers:
           [ ("exclude_actor", Patchbay_drop_intake.Ans_bool true)
           ; ("wake_mode", Patchbay_drop_intake.Ans_string "at_tick")
           ])
  in
  Alcotest.check
    Alcotest.(list (pair string bool))
    "the new cable wakes as answered"
    [ ("at_tick", true) ]
    (wake_of doc "keeper:reader.out.turn_closed -> keeper:scout.in.inbox")

let test_a_name_that_closes_a_loop_adds_the_loop_questions () =
  let subject = Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_keeper in
  let target = Patchbay_drop_board.Snap_cable_splice { cable_id = "scout-to-reader" } in
  let questions, rejected =
    asked
      (dock (plain looped_patch) subject target
         ~answers:[ ("keeper_name", Patchbay_drop_intake.Ans_string "scout") ])
  in
  Alcotest.check Alcotest.bool
    "naming the keeper the cable leaves from is answered with more questions"
    true
    (rejected
    && List.mem "keeper_name" questions
    && List.mem "exclude_actor" questions
    && List.mem "wake_mode" questions);
  let doc =
    docked
      (dock (plain looped_patch) subject target
         ~answers:
           [ ("keeper_name", Patchbay_drop_intake.Ans_string "scout")
           ; ("exclude_actor", Patchbay_drop_intake.Ans_bool true)
           ; ("wake_mode", Patchbay_drop_intake.Ans_string "at_tick")
           ])
  in
  Alcotest.check Alcotest.int "the cable is cut in two around the keeper" 2
    (List.length doc.cables)

let test_an_act_cable_asks_an_admin_to_promote_and_refuses_anyone_else () =
  let subject =
    Patchbay_drop_board.Drag_cable_from_jack (out_jack "domain:tasks.out.task_submitted")
  in
  let target = Patchbay_drop_board.Snap_in_jack (in_jack "addon:desk/composer.in.act:compose") in
  (match dock (plain "") subject target with
   | Dock.Refused (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
   | Dock.Refused reason ->
       Alcotest.failf "refused for another reason: %s"
         (Patchbay_drop_board.refusal_reason_to_string reason)
   | Dock.Docked _ | Dock.Needs_answers _ ->
       Alcotest.fail "a caller who is not an admin wired in.act");
  Alcotest.check
    Alcotest.(pair strings bool)
    "an admin is asked to confirm"
    ([ "confirm_operator_authority" ], false)
    (asked (dock ~is_admin:true (plain "") subject target));
  let doc =
    docked
      (dock ~is_admin:true (plain "") subject target
         ~answers:[ ("confirm_operator_authority", Patchbay_drop_intake.Ans_bool true) ])
  in
  Alcotest.check Alcotest.bool "and the patch is promoted with the cable" true
    (Patchbay_toml.has_operator_authority (stored doc) && List.length doc.cables = 1)

(* An owned patch never becomes an operator's: the dock refuses an operator
   part on one to an admin as to anyone, and a plain drop keeps the owner. *)
let test_an_owned_patch_keeps_its_owner_and_offers_no_promotion () =
  let owned = patch_of "owner = \"alice\"\n" in
  let act_subject =
    Patchbay_drop_board.Drag_cable_from_jack (out_jack "domain:tasks.out.task_submitted")
  in
  (match
     dock ~is_admin:true owned act_subject
       (Patchbay_drop_board.Snap_in_jack (in_jack "addon:desk/composer.in.act:compose"))
   with
   | Dock.Refused (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
   | Dock.Refused reason ->
       Alcotest.failf "refused for another reason: %s"
         (Patchbay_drop_board.refusal_reason_to_string reason)
   | Dock.Docked _ | Dock.Needs_answers _ ->
       Alcotest.fail "an admin was offered to promote an owned patch");
  let doc =
    docked
      (dock owned
         (Patchbay_drop_board.Drag_cable_from_jack (out_jack "keeper:scout.out.turn_closed"))
         (Patchbay_drop_board.Snap_in_jack (in_jack "keeper:reader.in.inbox")))
  in
  Alcotest.(check bool) "a plain drop keeps the owner" true
    ((stored doc).authority = Patchbay_toml.Owned (Patchbay_toml.Owner.of_string "alice"))

(* The parser asks a patch that declares a walk for operator authority. *)
let walk_patch =
  patch_of
    "operator_authority = true\n\n\
     [[walks]]\n\
     id = \"answer\"\n\
     keeper = \"scout\"\n\
     tools = []\n\
     memory = \"none\"\n\
     instructions = \"Answer.\"\n"

let test_a_walk_takes_an_event_but_cannot_intercept_the_channel () =
  let walk = addr "walk:answer" in
  let placed =
    docked
      (dock ~is_admin:true walk_patch (Patchbay_drop_board.Drag_module_bound walk)
         (Patchbay_drop_board.Snap_bay_gap { insert_index = 0 }))
  in
  Alcotest.check strings "the walk has a card" [ "walk:answer" ]
    (List.map FC.module_addr_to_string placed.mounted);
  let connect port =
    dock ~is_admin:true placed
      (Patchbay_drop_board.Drag_cable_from_card (addr "keeper:scout"))
      (Patchbay_drop_board.Snap_in_card walk)
      ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string port) ]
  in
  (* A reply from the card's previous target must not put a connector
     message into a walk. The reader can still pick a real event. *)
  (match connect "connector_message" with
   | Dock.Needs_answers
       { rejected = Some (Patchbay_drop.Answers_refused
           (Patchbay_drop_board.Refuse_no_compatible_ports _)); _ } -> ()
   | _ -> Alcotest.fail "the dock must refuse the stale pair and allow a new answer");
  let wired = docked (connect "task_created") in
  (match (stored wired).cables with
   | [ cable ] ->
       Alcotest.(check bool) "a task actually reaches the chosen walk" true
         (FC.equal_out_port cable.from_jack.port FC.Out_task_created
          && FC.equal_in_port cable.to_jack.port FC.In_walk_run
          && FC.equal_module_addr cable.to_jack.target walk)
   | _ -> Alcotest.fail "expected one task cable");
  Alcotest.check wire_list "and the document reads back the same" (wires wired)
    (wires (stored wired));
  Alcotest.check Alcotest.int "with the walk it declares" 1
    (List.length (stored wired).walks)

let test_a_channel_can_be_drawn_one_cable_at_a_time () =
  let owner = addr "keeper:scout" in
  let draw ?dst doc src =
    let answers =
      match dst with
      | None -> []
      | Some input -> [ "in_port", Patchbay_drop_intake.Ans_string (FC.in_port_to_string input) ]
    in
    dock ~is_admin:true doc
      (Patchbay_drop_board.Drag_cable_from_card owner)
      (Patchbay_drop_board.Snap_in_card owner)
      ~answers:(("out_port", Patchbay_drop_intake.Ans_string (FC.out_port_to_string src)) :: answers)
  in
  let rules (doc : Patchbay_toml.patch_doc) =
    Patchbay_walks.check ~is_operator_keeper:(String.equal "scout")
      [ { patch_id = doc.id; utilities = doc.utilities; cables = doc.cables }, doc.walks ]
  in
  let empty = patch_of "operator_authority = true\n" in
  let _, rejected = asked (draw ~dst:FC.In_connector_reply empty FC.Out_connector_message) in
  Alcotest.(check bool) "a request cannot skip its turn" true rejected;
  let request = stored (docked (draw empty FC.Out_connector_message)) in
  (match rules request with
   | [ Patch_walk_laws.Connector_path_unpaired _ ] -> ()
   | _ -> Alcotest.fail "the draft must still need its reply when saved");
  let both =
    stored (docked (draw request (FC.Out_connector_answer { review = None })))
  in
  (match rules both with
   | [] -> ()
   | problem :: _ -> Alcotest.fail (Patchbay_walks.refusal_to_string problem));
  let module Path = Patchbay_connector_path in
  let module Law = Outside_text_laws in
  let guest_only =
    let limit (cable : Patchbay_signal.cable) =
      { cable with filter = Patchbay_signal.Filter_writers [ Law.Guest ] }
    in
    stored { both with cables = List.map limit both.cables }
  in
  let check_routes path =
    let choice doc ~required writer =
      Path.choose ~required ~writer (path ~keeper_name:"scout" ~writer [ doc ])
    in
    match choice both ~required:true Law.Guest, choice both ~required:false Law.Stranger,
          choice guest_only ~required:true Law.Guest, choice guest_only ~required:false Law.Stranger,
          choice guest_only ~required:true Law.Stranger with
    | Law.Test_gate, Law.Test_gate, Law.Test_gate, Law.Ordinary_route, Law.Path_required -> ()
    | _ -> Alcotest.fail "writer selection changed the route or granted admission"
  in
  check_routes Path.message_path;
  check_routes Path.answer_path

(* Compare the targets of a real drag with the whole-patch checks on each
   candidate. A single edge need not yet have its return cable or judge. *)
let test_dock_agrees_with_the_saved_wiring () =
  let module Candidate = Patchbay_port_candidate in
  let module Board = Patchbay_drop_board in
  let doc = patch_of "operator_authority = true\n" in
  let ctx = Dock.context ~is_admin:true ~catalog ~peers:[] doc in
  let owner = addr "keeper:scout" in
  let place = Candidate.At_an_end_facing owner in
  let outputs = Candidate.concrete_out_jacks ~place ctx owner in
  let inputs =
    match Candidate.concrete_card_in_jacks ~place ctx owner with
    | Candidate.Card_in_polyphonic_group -> Alcotest.fail "expected a Keeper"
    | Candidate.Card_in_finite jacks -> jacks
  in
  let targets =
    inputs @ List.map (fun (jack : FC.in_jack) -> { jack with target = addr "keeper:reader" }) inputs
  in
  let check from_jack to_jack landed =
    let cable : Patchbay_signal.cable =
      { id = "edge"; from_jack; to_jack; to_members = Patchbay_signal.Every_member
      ; filter = Patchbay_signal.Filter_any
      ; wake = FC.Wake_now; exclude_actor = false; gate = None }
    in
    let walk =
      Patchbay_walks.check ~is_operator_keeper:(fun _ -> true)
        [ { patch_id = doc.id; utilities = doc.utilities; cables = [ cable ] }, [] ]
    in
    let tool = Patchbay_tool_cables.check [ doc.id, [], [ cable ] ] in
    let matches =
      List.for_all (function Patch_walk_laws.Connector_path_unpaired _ -> true | _ -> false) walk
      && List.for_all (function Tool_cable_laws.Tool_input_unjudged _ -> true | _ -> false) tool
      && Result.is_ok (FC.validate_cable_payload_refs from_jack to_jack)
    in
    let pair = FC.out_jack_to_string from_jack ^ " -> " ^ FC.in_jack_to_string to_jack in
    Alcotest.(check bool) pair matches (Result.is_ok landed)
  in
  List.iter
    (fun from_jack ->
      let landed =
        Dock.check_targets ~is_admin:true ~catalog ~peers:[]
          ~subject:(Board.Drag_cable_from_jack from_jack)
          ~targets:(List.map (fun jack -> Board.Snap_in_jack jack) targets) doc
      in
      List.iter2 (check from_jack) targets landed)
    outputs

let test_a_tool_drop_never_excludes_the_call_it_is_to_judge () =
  let module Board = Patchbay_drop_board in
  let keeper = addr "keeper:scout" in
  let subject = Board.Drag_cable_from_card keeper in
  let target = Board.Snap_in_card keeper in
  let operator = patch_of "operator_authority = true\n" in
  let fields, _ = asked (dock ~is_admin:true operator subject target) in
  Alcotest.(check bool) "no feedback choice before the output is known" false
    (List.mem "exclude_actor" fields || List.mem "wake_mode" fields);
  let answer key = [ "out_port", Patchbay_drop_intake.Ans_string key ] in
  let event, rejected = asked (dock ~is_admin:true ~answers:(answer "task_created")
      (plain "") subject target) in
  Alcotest.(check bool) "a real loop still offers feedback without asking for promotion" true
    (not rejected && List.mem "wake_mode" event && List.mem "exclude_actor" event
     && not (List.mem "confirm_operator_authority" event));
  let verify result =
    let doc = stored (docked result) in
    (match doc.cables with
     | [ cable ] ->
         Alcotest.(check bool) "the call reaches its own run immediately" true
           (FC.is_tool_source cable.from_jack.port
            && FC.equal_in_port FC.In_tool_run cable.to_jack.port
            && FC.equal_wake_mode FC.Wake_now cable.wake && not cable.exclude_actor)
     | [] | _ :: _ :: _ -> Alcotest.fail "expected one tool cable");
    match Patchbay_tool_cables.check [ doc.id, doc.judges, doc.cables ] with
    | [ Tool_cable_laws.Tool_input_unjudged _ ] -> ()
    | _ -> Alcotest.fail "the operator must still name a judge before enabling this path"
  in
  verify (dock ~is_admin:true ~answers:(answer "tool_input") operator subject target);
  let run = Board.Snap_in_jack (in_jack "keeper:scout.in.tool_run") in
  verify (dock ~is_admin:true operator
    (Board.Drag_cable_from_jack (out_jack "keeper:scout.out.tool_input")) run);
  verify (dock ~is_admin:true operator subject run);
  (match dock ~is_admin:true ~answers:(answer "owner_mention") operator subject run with
   | Dock.Refused (Board.Refuse_no_compatible_ports _) -> ()
   | _ -> Alcotest.fail "a stale output must not silently select the only remaining tool input")

let test_the_owner_mention_drop_takes_only_the_channels_chosen () =
  let module Board = Patchbay_drop_board in
  let module Intake = Patchbay_drop_intake in
  let keeper = addr "keeper:scout" in
  let card = Board.Drag_cable_from_card keeper in
  let jack = Board.Drag_cable_from_jack (out_jack "keeper:scout.out.owner_mention") in
  let target = Board.Snap_in_card keeper in
  let inbox = Board.Snap_in_jack (in_jack "keeper:scout.in.inbox") in
  let channel = Intake.channel_question.field_id in
  let choose raw = channel, Intake.Ans_string raw in
  let output = "out_port", Intake.Ans_string "owner_mention" in
  let confirm yes = "confirm_operator_authority", Intake.Ans_bool yes in
  let operator = patch_of "operator_authority = true\n" in
  let shared = plain "" in
  let connect ?(doc = shared) subject place answers =
    dock ~is_admin:true ~answers doc subject place
  in
  let selected = choose "channel:C12,G34" in
  let accepts cable channel_id =
    Patchbay_signal.filter_matches_envelope cable
      { event_id = "post"; source = keeper; subject_key = "message"
      ; fact = Owner_mentioned { channel_id }; refs = []; actor = None }
  in
  let saved result =
    let doc = stored (docked result) in
    Alcotest.(check bool) "operates with authority" true (Patchbay_toml.has_operator_authority doc);
    match doc.cables with
    | [ cable ] ->
        Alcotest.(check bool) "the post wakes the Keeper at once" true
          (FC.equal_wake_mode FC.Wake_now cable.wake);
        cable.filter
    | [] | _ :: _ :: _ -> Alcotest.fail "expected one cable"
  in
  List.iter (fun (subject, answers) ->
    List.iter (fun place ->
      let fields, rejected = asked (connect subject place answers) in
      Alcotest.(check bool) "asking for channels is a normal next step" false rejected;
      Alcotest.(check bool) "choose where to listen and consent to promotion" true
        (List.mem channel fields && List.mem "confirm_operator_authority" fields
         && not (List.mem "wake_mode" fields));
      let filter = saved (connect subject place (selected :: confirm true :: answers)) in
      Alcotest.(check (list bool)) "only the two chosen channels after a TOML round trip"
        [ true; true; false ] (List.map (accepts filter) [ "C12"; "G34"; "C56" ]))
      [ target; inbox ])
    [ jack, []; card, [ output ] ];
  let _, declined = asked (connect card target [ output; selected; confirm false ]) in
  Alcotest.(check bool) "declining promotion adds no cable" true declined;
  List.iter (fun raw ->
    let fields, rejected = asked (connect ~doc:operator card target [ output; choose raw ]) in
    Alcotest.(check bool) "the operator can correct an invalid channel choice" true
      (rejected && List.mem channel fields && not (List.mem "confirm_operator_authority" fields)))
    [ ""; "any"; "channel:"; "channel:D12"; "channel:C12,C12"; "writer:guest";
      "channel:C12,G" ^ String.make 64 '1' ];
  let every = saved (connect ~doc:operator jack target [ choose "channel:any" ]) in
  Alcotest.(check bool) "every channel is an explicit choice" true (accepts every "C56");
  let ordinary = "out_port", Intake.Ans_string "task_created" in
  Alcotest.(check bool) "a stale channel answer cannot turn into an unfiltered cable" true
    (snd (asked (connect ~doc:operator card target [ ordinary; selected ])));
  List.iter (fun (is_admin, doc) ->
    Alcotest.(check (list bool)) "an output reserved for operators has no target" [false; false]
      (Dock.check_targets ~is_admin ~catalog ~peers:[] ~subject:jack
         ~targets:[ target; inbox ] doc |> unwrap_checks);
    Alcotest.(check bool) "a stale card answer confers no authority" true
      (snd (asked (dock ~is_admin doc card target ~answers:[ output; selected; confirm true ]))))
    [ false, shared; true, patch_of "owner = \"alice\"\n" ]

let () =
  Alcotest.run "patchbay_dock"
    [ ( "dock",
        [ Alcotest.test_case
            "a cable dropped on a jack is added with its default wake" `Quick
            test_a_cable_dropped_on_a_jack_is_added_with_its_default_wake
        ; Alcotest.test_case
            "a module dropped on a gap is mounted in its own bay" `Quick
            test_a_module_dropped_on_a_gap_is_mounted_in_its_own_bay
        ; Alcotest.test_case "a template waits for its name and then docks"
            `Quick test_a_template_waits_for_its_name_and_then_docks
        ; Alcotest.test_case "a card that only sends refuses a cable" `Quick
            test_a_card_that_only_sends_refuses_a_cable
        ; Alcotest.test_case "a drag is told which targets take it" `Quick
            test_a_drag_is_told_which_targets_take_it
        ; Alcotest.test_case
            "a splice keeps the old filter on the half that leaves the same \
             jack"
            `Quick
            test_a_splice_keeps_the_old_filter_on_the_half_that_leaves_the_same_jack
        ; Alcotest.test_case
            "a splice keeps the named members on the half that reaches the group"
            `Quick
            test_a_splice_keeps_the_named_members_on_the_half_that_reaches_the_group
        ; Alcotest.test_case "a cable that closes a loop asks how the loop wakes"
            `Quick test_a_cable_that_closes_a_loop_asks_how_the_loop_wakes
        ; Alcotest.test_case
            "a name that closes a loop adds the loop questions" `Quick
            test_a_name_that_closes_a_loop_adds_the_loop_questions
        ; Alcotest.test_case
            "an act cable asks an admin to promote and refuses anyone else"
            `Quick
            test_an_act_cable_asks_an_admin_to_promote_and_refuses_anyone_else
        ; Alcotest.test_case
            "an owned patch keeps its owner and offers no promotion" `Quick
            test_an_owned_patch_keeps_its_owner_and_offers_no_promotion
        ; Alcotest.test_case
            "a walk can take an event but cannot intercept a channel request" `Quick
            test_a_walk_takes_an_event_but_cannot_intercept_the_channel
        ; Alcotest.test_case "a channel can be drawn one cable at a time" `Quick
            test_a_channel_can_be_drawn_one_cable_at_a_time
        ; Alcotest.test_case "Keeper drag targets agree with the save rules" `Quick
            test_dock_agrees_with_the_saved_wiring
        ; Alcotest.test_case "an owner mention drop keeps the operator's channel choice" `Quick
            test_the_owner_mention_drop_takes_only_the_channels_chosen
        ; Alcotest.test_case "a tool cable can receive its own Keeper's calls" `Quick
            test_a_tool_drop_never_excludes_the_call_it_is_to_judge
        ] )
    ]
