module FC = Patchbay_first_class

let unwrap = function Ok value -> value | Error detail -> Alcotest.fail detail
let addr raw = unwrap (FC.parse_module_addr raw)

let patch_of body =
  let toml =
    "[patch]\nname = \"Seats\"\ndescription = \"\"\nenabled = false\n\
     operator_authority = false\n" ^ body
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
     out.verdict_approved. Its gate still names a group, and stays. *)
  let doc =
    patch_of
      (cable ~gate:"group_has_idle:workers" "approved"
         "group:workers.out.verdict_approved" "keeper:coordinator.in.inbox")
  in
  let next = reseated ~seat:"group:workers" ~occupant:"keeper:bob" doc in
  Alcotest.(check (list jack_pair))
    "the Keeper sends the verdict"
    [ ("keeper:bob.out.verdict_approved", "keeper:coordinator.in.inbox") ]
    (ends next);
  check_has "the gate keeps the group it named" "group_has_idle:workers" next

let test_seat_is_refused_when_a_port_does_not_fit () =
  let doc = patch_of make_and_review in
  match
    Patchbay_reseat.reseat ~seat:(addr "keeper:coordinator")
      ~occupant:(addr "group:builders") doc
  with
  | Error (Patchbay_reseat.Result_not_a_patch reason) ->
      Alcotest.(check bool)
        ("the parser's reason is given: " ^ reason) true
        (String.length reason > 0)
  | Error (Patchbay_reseat.Seat_not_on_patch _) ->
      Alcotest.fail "the seat is on the patch"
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
  | Error (Patchbay_reseat.Result_not_a_patch reason) -> Alcotest.fail reason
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
