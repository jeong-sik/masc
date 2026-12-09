module FC = Patchbay_first_class

let unwrap = function Ok value -> value | Error detail -> Alcotest.fail detail
let addr raw = unwrap (FC.parse_module_addr raw)

let patch_of ?(operator_authority = false) body =
  let toml =
    Printf.sprintf
      "[patch]\nname = \"Seats\"\ndescription = \"\"\nenabled = false\n\
       operator_authority = %b\n%s"
      operator_authority body
  in
  match Patchbay_toml.parse_toml ~id:"seats" toml with
  | Ok doc -> doc
  | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)

let cable ?(when_ = "any") ?gate id from_jack to_jack =
  Printf.sprintf
    "\n[[cables]]\nid = \"%s\"\nfrom = \"%s\"\nto = \"%s\"\nwake = \"now\"\n\
     when = \"%s\"\nexclude_actor = false\n%s"
    id from_jack to_jack when_
    (match gate with
     | None -> ""
     | Some gate -> Printf.sprintf "gate = \"%s\"\n" gate)

(* A patch that declares inserts must be the operator's. *)
let insert ?addon ?gate id scope point =
  let line key = function
    | None -> ""
    | Some value -> Printf.sprintf "%s = \"%s\"\n" key value
  in
  Printf.sprintf "\n[[inserts]]\nid = \"%s\"\nscope = \"%s\"\npoint = \"%s\"\n%s%s"
    id scope point (line "addon" addon) (line "gate" gate)

let reseated ~seat ~occupant doc =
  match Patchbay_reseat.reseat ~seat:(addr seat) ~occupant:(addr occupant) doc with
  | Ok next -> next
  | Error refusal ->
      Alcotest.failf "expected %s to take the seat of %s: %s" occupant seat
        (Patchbay_reseat.refusal_to_string refusal)

let ends (doc : Patchbay_toml.patch_doc) =
  List.map
    (fun (cable : Patchbay_signal.cable) ->
      (FC.out_jack_to_string cable.from_jack, FC.in_jack_to_string cable.to_jack))
    doc.cables

let mounted (doc : Patchbay_toml.patch_doc) =
  List.map FC.module_addr_to_string doc.mounted

let pinned (doc : Patchbay_toml.patch_doc) =
  List.map
    (fun (bay : Patchbay_bay_layout.bay_pin) ->
      List.map FC.module_addr_to_string bay.modules)
    doc.bays

(* What the document says, key by key: the gates and filters are read from the
   canonical text, where a reader of the saved file reads them. *)
let text doc = Patchbay_toml.to_toml_string doc

let contains ~needle text =
  let nlen = String.length needle in
  let tlen = String.length text in
  let rec from i =
    i + nlen <= tlen && (String.equal (String.sub text i nlen) needle || from (i + 1))
  in
  from 0

let check_has label needle doc =
  Alcotest.(check bool) (label ^ ": " ^ needle) true (contains ~needle (text doc))

let check_lacks label needle doc =
  Alcotest.(check bool) (label ^ ": no " ^ needle) false (contains ~needle (text doc))

let jack_pair = Alcotest.(pair string string)

(* The shape of the template the server ships: workers hand approved work to a
   coordinator. *)
let make_and_review =
  "mounted = [\"keeper:coordinator\"]\n\n\
   [[bays]]\nid = \"desk\"\ntitle = \"조정\"\nmodules = [\"keeper:coordinator\"]\n"
  ^ cable "approved" "group:workers.out.verdict_approved" "keeper:coordinator.in.inbox"

let test_keeper_takes_a_keeper_seat () =
  let next =
    reseated ~seat:"keeper:coordinator" ~occupant:"keeper:alice"
      (patch_of make_and_review)
  in
  Alcotest.(check (list jack_pair))
    "the cable ends at the occupant"
    [ ("group:workers.out.verdict_approved", "keeper:alice.in.inbox") ]
    (ends next);
  Alcotest.(check (list string)) "mounted names the occupant" [ "keeper:alice" ] (mounted next);
  Alcotest.(check (list (list string)))
    "the bay pin names the occupant" [ [ "keeper:alice" ] ] (pinned next);
  check_lacks "nothing names the seat" "coordinator" next

let test_group_takes_a_group_seat_and_its_gates () =
  let doc =
    patch_of
      ("\n[[utilities]]\nid = \"free-hands\"\nkind = \"gate\"\n\
        gate = \"group_has_idle:workers\"\n"
      ^ cable "submitted" "domain:tasks.out.task_submitted" "utility:free-hands.in.trigger"
      ^ cable "hand-out" "utility:free-hands.out.fire" "group:workers.in.dispatch_one"
      ^ cable ~gate:"group_has_idle:workers" "approved"
          "group:workers.out.verdict_approved" "keeper:coordinator.in.inbox"
      ^ cable ~gate:"group_has_idle:reviewers" "rejected"
          "group:workers.out.verdict_rejected" "group:reviewers.in.dispatch_one")
  in
  let next = reseated ~seat:"group:workers" ~occupant:"group:builders" doc in
  Alcotest.(check (list jack_pair))
    "every cable end that named the seat names the occupant"
    [ ("domain:tasks.out.task_submitted", "utility:free-hands.in.trigger")
    ; ("utility:free-hands.out.fire", "group:builders.in.dispatch_one")
    ; ("group:builders.out.verdict_approved", "keeper:coordinator.in.inbox")
    ; ("group:builders.out.verdict_rejected", "group:reviewers.in.dispatch_one")
    ]
    (ends next);
  (* The gate utility and the gate on a cable held the seat's bare name. *)
  check_lacks "no gate names the seat" "workers" next;
  check_has "the gates name the occupant" "group_has_idle:builders" next;
  check_has "a gate on another group is kept" "group_has_idle:reviewers" next

let test_keeper_takes_a_group_seat_when_every_port_fits () =
  (* A group that only hands on verdicts can be one Keeper: a Keeper has
     out.verdict_approved. A gate on another group is not about the seat. *)
  let doc =
    patch_of
      (cable ~gate:"group_has_idle:reviewers" "approved"
         "group:workers.out.verdict_approved" "keeper:coordinator.in.inbox")
  in
  let next = reseated ~seat:"group:workers" ~occupant:"keeper:bob" doc in
  Alcotest.(check (list jack_pair))
    "the Keeper sends the verdict"
    [ ("keeper:bob.out.verdict_approved", "keeper:coordinator.in.inbox") ]
    (ends next);
  check_has "the gate on the other group is kept" "group_has_idle:reviewers" next

let places_left ~seat ~occupant doc =
  match Patchbay_reseat.reseat ~seat:(addr seat) ~occupant:(addr occupant) doc with
  | Error
      (Patchbay_reseat.Seat_named_where_occupant_cannot_go
         { seat = named; occupant = put; places }) ->
      Alcotest.(check string) "names the seat" seat (FC.module_addr_to_string named);
      Alcotest.(check string) "names the occupant" occupant (FC.module_addr_to_string put);
      List.map Patchbay_reseat.place_to_string places
  | Error (Patchbay_reseat.Seat_not_on_patch _) ->
      Alcotest.fail "the seat is on the patch: a gate or a filter names it"
  | Error (Patchbay_reseat.Result_not_a_patch error) ->
      Alcotest.fail (Patchbay_toml.parse_error_to_string error)
  | Ok next ->
      Alcotest.failf "the seat's name was left behind:\n%s" (text next)

let test_seat_name_is_not_left_in_a_gate_or_a_filter () =
  (* Every port fits a Keeper, and the patch would parse. The gates would go
     on naming a group that is only a seat, and never open. *)
  let doc =
    patch_of
      ("\n[[utilities]]\nid = \"free-hands\"\nkind = \"gate\"\n\
        gate = \"group_has_idle:workers\"\n"
      ^ cable "submitted" "domain:tasks.out.task_submitted" "utility:free-hands.in.trigger"
      ^ cable "wake" "utility:free-hands.out.fire" "keeper:coordinator.in.inbox"
      ^ cable ~gate:"group_has_idle:workers" "approved"
          "group:workers.out.verdict_approved" "keeper:coordinator.in.inbox")
  in
  Alcotest.(check (list string))
    "the gate utility and the cable gate are named"
    [ "the gate utility free-hands"; "the gate of cable approved" ]
    (places_left ~seat:"group:workers" ~occupant:"keeper:bob" doc);
  (* The seat is named by a gate alone: it is on the patch all the same. *)
  let gate_only =
    patch_of
      (cable ~gate:"group_has_idle:workers" "submitted"
         "domain:tasks.out.task_submitted" "keeper:coordinator.in.inbox")
  in
  Alcotest.(check (list string))
    "a seat only a gate names"
    [ "the gate of cable submitted" ]
    (places_left ~seat:"group:workers" ~occupant:"keeper:bob" gate_only);
  (* A filter names a tool the same way. *)
  let filtered =
    patch_of
      (cable ~when_:"tool:masc_transition" "moved"
         "keeper:coordinator.out.turn_closed" "keeper:reader.in.inbox")
  in
  Alcotest.(check (list string))
    "a filter that names the seat"
    [ "the filter of cable moved" ]
    (places_left ~seat:"tool:masc_transition" ~occupant:"keeper:bob" filtered);
  Alcotest.(check string)
    "said in words"
    "keeper:bob cannot be put where this patch names group:workers: the gate of cable submitted"
    (match
       Patchbay_reseat.reseat ~seat:(addr "group:workers")
         ~occupant:(addr "keeper:bob") gate_only
     with
     | Error refusal -> Patchbay_reseat.refusal_to_string refusal
     | Ok _ -> "seated")

(* Two hooks: one asks before a tool for the workers, one hands a tool's
   result to an Add-on for the coordinator. *)
let hooks =
  insert ~gate:"group_has_idle:workers" "ask-first" "group:workers"
    "before_tool:masc_transition"
  ^ insert ~addon:"telemetry/probe:audit" "audit" "keeper:coordinator"
      "after_tool:masc_transition"

let test_an_insert_follows_the_seat () =
  let doc = patch_of ~operator_authority:true hooks in
  (* A tool: only the points name it, and that is the seat being on the patch. *)
  let with_tool =
    reseated ~seat:"tool:masc_transition" ~occupant:"tool:masc_lane_act" doc
  in
  check_has "the point before" "point = \"before_tool:masc_lane_act\"" with_tool;
  check_has "the point after" "point = \"after_tool:masc_lane_act\"" with_tool;
  check_lacks "nothing names the old tool" "masc_transition" with_tool;
  (* A group: the scope and the gate. *)
  let with_group = reseated ~seat:"group:workers" ~occupant:"group:builders" doc in
  check_has "the scope" "scope = \"group:builders\"" with_group;
  check_has "the gate" "gate = \"group_has_idle:builders\"" with_group;
  check_lacks "nothing names the old group" "workers" with_group;
  (* A scope is a Keeper or a group: a group takes a Keeper's. *)
  let with_scope =
    reseated ~seat:"keeper:coordinator" ~occupant:"group:builders" doc
  in
  check_has "the group takes the Keeper's scope" "scope = \"group:builders\"" with_scope;
  check_lacks "nothing names the Keeper" "coordinator" with_scope;
  (* An Add-on: the handler moves and keeps its tool. *)
  let with_addon =
    reseated ~seat:"addon:telemetry/probe" ~occupant:"addon:telemetry/probe-2" doc
  in
  check_has "the handler" "addon = \"telemetry/probe-2:audit\"" with_addon;
  check_lacks "nothing names the old installation" "probe:audit" with_addon;
  (* A hook for other modules is kept as it is. *)
  let untouched = reseated ~seat:"keeper:coordinator" ~occupant:"keeper:alice" doc in
  check_has "the other scope" "scope = \"group:workers\"" untouched;
  check_has "the other gate" "gate = \"group_has_idle:workers\"" untouched;
  check_has "the points" "point = \"before_tool:masc_transition\"" untouched;
  check_has "the handler" "addon = \"telemetry/probe:audit\"" untouched

let test_seat_name_is_not_left_in_an_insert_or_a_switch () =
  let doc = patch_of ~operator_authority:true hooks in
  Alcotest.(check (list string))
    "a Keeper takes the group's scope and has no name for its gate"
    [ "the gate of insert ask-first" ]
    (places_left ~seat:"group:workers" ~occupant:"keeper:bob" doc);
  Alcotest.(check (list string))
    "a tool is no scope and no group"
    [ "the scope of insert ask-first"; "the gate of insert ask-first" ]
    (places_left ~seat:"group:workers" ~occupant:"tool:masc_lane_act" doc);
  Alcotest.(check (list string))
    "a Keeper is no tool: both points"
    [ "the point of insert ask-first"; "the point of insert audit" ]
    (places_left ~seat:"tool:masc_transition" ~occupant:"keeper:bob" doc);
  Alcotest.(check (list string))
    "a Keeper is no Add-on"
    [ "the Add-on handler of insert audit" ]
    (places_left ~seat:"addon:telemetry/probe" ~occupant:"keeper:bob" doc);
  (* A switch reads a filter on each branch, and a gate may nest. *)
  let switched =
    patch_of
      ("\n[[utilities]]\nid = \"by-tool\"\nkind = \"switch\"\n\
        branches = [\"moved=tool:masc_transition\", \"other=any\"]\n"
      ^ cable "closed" "keeper:coordinator.out.turn_closed" "utility:by-tool.in.trigger"
      ^ cable ~gate:"all(approval_clear,not(group_has_idle:workers))" "moved"
          "utility:by-tool.out.branch:moved" "keeper:reader.in.inbox"
      ^ cable "other" "utility:by-tool.out.branch:other" "keeper:reader.in.inbox")
  in
  Alcotest.(check (list string))
    "the branch of the switch"
    [ "branch moved of the switch by-tool" ]
    (places_left ~seat:"tool:masc_transition" ~occupant:"keeper:bob" switched);
  Alcotest.(check (list string))
    "a gate inside all and not, once"
    [ "the gate of cable moved" ]
    (places_left ~seat:"group:workers" ~occupant:"keeper:bob" switched);
  let with_tool =
    reseated ~seat:"tool:masc_transition" ~occupant:"tool:masc_lane_act" switched
  in
  check_has "the branch names the other tool" "moved=tool:masc_lane_act" with_tool;
  let with_group = reseated ~seat:"group:workers" ~occupant:"group:builders" switched in
  check_has "the nested gate names the other group"
    "all(approval_clear,not(group_has_idle:builders))" with_group

let test_seat_is_refused_when_a_port_does_not_fit () =
  let doc = patch_of make_and_review in
  match
    Patchbay_reseat.reseat ~seat:(addr "keeper:coordinator")
      ~occupant:(addr "group:builders") doc
  with
  | Error (Patchbay_reseat.Result_not_a_patch (Patchbay_toml.Invalid_schema reason))
    ->
      (* The parser's own reason, as it gave it: the cable ends at a port a
         group does not have. *)
      Alcotest.(check bool)
        ("the parser names the port: " ^ reason) true
        (contains ~needle:"in.inbox" reason)
  | Error
      (Patchbay_reseat.Result_not_a_patch
         ((Patchbay_toml.Invalid_toml _ | Patchbay_toml.Invalid_graph _) as error))
    ->
      Alcotest.failf "refused for another reason: %s"
        (Patchbay_toml.parse_error_to_string error)
  | Error (Patchbay_reseat.Seat_not_on_patch _) ->
      Alcotest.fail "the seat is on the patch"
  | Error (Patchbay_reseat.Seat_named_where_occupant_cannot_go _) ->
      Alcotest.fail "no gate or filter names the seat"
  | Ok _ -> Alcotest.fail "a group has no in.inbox and was seated"

let test_seat_not_on_the_patch () =
  let doc = patch_of make_and_review in
  match
    Patchbay_reseat.reseat ~seat:(addr "keeper:nobody")
      ~occupant:(addr "keeper:alice") doc
  with
  | Error (Patchbay_reseat.Seat_not_on_patch seat) ->
      Alcotest.(check string) "names the seat" "keeper:nobody" (FC.module_addr_to_string seat);
      Alcotest.(check string)
        "says so in words" "nothing in this patch names keeper:nobody"
        (Patchbay_reseat.refusal_to_string (Patchbay_reseat.Seat_not_on_patch seat))
  | Error (Patchbay_reseat.Result_not_a_patch error) ->
      Alcotest.fail (Patchbay_toml.parse_error_to_string error)
  | Error (Patchbay_reseat.Seat_named_where_occupant_cannot_go _) ->
      Alcotest.fail "nothing names the seat"
  | Ok _ -> Alcotest.fail "a seat the patch does not name was filled"

let test_same_module_changes_nothing () =
  let doc = patch_of make_and_review in
  let next = reseated ~seat:"keeper:coordinator" ~occupant:"keeper:coordinator" doc in
  Alcotest.(check string) "the document is the same" (text doc) (text next)

let test_occupant_already_mounted_is_kept_once () =
  let doc =
    patch_of
      ("mounted = [\"keeper:alice\", \"keeper:coordinator\", \"keeper:reader\"]\n\n\
        [[bays]]\nid = \"desk\"\ntitle = \"조정\"\n\
        modules = [\"keeper:coordinator\", \"keeper:alice\"]\n")
  in
  let next = reseated ~seat:"keeper:coordinator" ~occupant:"keeper:alice" doc in
  Alcotest.(check (list string))
    "mounted keeps the first of the two" [ "keeper:alice"; "keeper:reader" ] (mounted next);
  Alcotest.(check (list (list string))) "the bay names it once" [ [ "keeper:alice" ] ] (pinned next)

let test_goal_and_tool_names_follow () =
  let doc =
    patch_of
      (cable ~when_:"goal:launch" ~gate:"goal_phase:launch=executing" "phase"
         "goal:launch.out.phase_changed" "keeper:coordinator.in.inbox"
      ^ cable ~when_:"tool:masc_transition" "moved"
          "tool:masc_transition.out.succeeded" "keeper:coordinator.in.inbox")
  in
  let with_goal = reseated ~seat:"goal:launch" ~occupant:"goal:relaunch" doc in
  check_has "the cable starts at the occupant" "goal:relaunch.out.phase_changed" with_goal;
  check_has "the filter names it" "when = \"goal:relaunch\"" with_goal;
  check_has "the gate names it" "goal_phase:relaunch=executing" with_goal;
  check_lacks "nothing names the old goal" "goal:launch." with_goal;
  let with_tool =
    reseated ~seat:"tool:masc_transition" ~occupant:"tool:masc_lane_act" doc
  in
  check_has "the cable starts at the other tool" "tool:masc_lane_act.out.succeeded" with_tool;
  check_has "the filter names it" "when = \"tool:masc_lane_act\"" with_tool;
  check_lacks "nothing names the old tool" "masc_transition" with_tool

let () =
  Alcotest.run "patchbay_reseat"
    [ ( "reseat"
      , [ Alcotest.test_case "a Keeper takes a Keeper's seat" `Quick
            test_keeper_takes_a_keeper_seat
        ; Alcotest.test_case "a group takes a group's seat and the gates that name it"
            `Quick test_group_takes_a_group_seat_and_its_gates
        ; Alcotest.test_case "a Keeper takes a group's seat when every port fits"
            `Quick test_keeper_takes_a_group_seat_when_every_port_fits
        ; Alcotest.test_case
            "a seat's name is not left behind in a gate or a filter" `Quick
            test_seat_name_is_not_left_in_a_gate_or_a_filter
        ; Alcotest.test_case "an insert follows the seat" `Quick
            test_an_insert_follows_the_seat
        ; Alcotest.test_case
            "a seat's name is not left behind in an insert or a switch" `Quick
            test_seat_name_is_not_left_in_an_insert_or_a_switch
        ; Alcotest.test_case "a seat is refused when a port does not fit" `Quick
            test_seat_is_refused_when_a_port_does_not_fit
        ; Alcotest.test_case "a seat the patch does not name" `Quick
            test_seat_not_on_the_patch
        ; Alcotest.test_case "the same module changes nothing" `Quick
            test_same_module_changes_nothing
        ; Alcotest.test_case "an occupant already mounted is kept once" `Quick
            test_occupant_already_mounted_is_kept_once
        ; Alcotest.test_case "goal and tool names in filters and gates follow"
            `Quick test_goal_and_tool_names_follow
        ] )
    ]
