module FC = Patchbay_first_class

let unwrap = function Ok value -> value | Error detail -> Alcotest.fail detail
let addr raw = unwrap (FC.parse_module_addr raw)

let patch_of ?(operator = false) body =
  let toml =
    Printf.sprintf
      "[patch]\nname = \"Seats\"\ndescription = \"\"\nenabled = false\n\
       operator_authority = %b\n%s"
      operator body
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

let test_named_members_follow_a_keeper () =
  let doc =
    patch_of
      (cable "hand-out" "domain:tasks.out.task_submitted" "group:workers.in.dispatch_one"
       ^ "members = [\"ann\", \"bob\"]\n")
  in
  let named (doc : Patchbay_toml.patch_doc) =
    List.concat_map
      (fun (cable : Patchbay_signal.cable) ->
        match cable.to_members with
        | Patchbay_signal.Every_member -> [ "every member" ]
        | Patchbay_signal.These_members names -> names)
      doc.cables
  in
  let with_ann = { doc with mounted = [ addr "keeper:ann" ] } in
  Alcotest.(check (list string)) "the new Keeper is named where the old one was" [ "cho"; "bob" ]
    (named (reseated ~seat:"keeper:ann" ~occupant:"keeper:cho" with_ann));
  Alcotest.(check (list string)) "a Keeper already named is named once" [ "bob" ]
    (named (reseated ~seat:"keeper:ann" ~occupant:"keeper:bob" with_ann));
  (* The names were chosen from this group. Another one would hold none of them. *)
  Alcotest.(check (list string)) "another group cannot take the seat" [ "the members of cable hand-out" ]
    (places_left ~seat:"group:workers" ~occupant:"group:builders" doc)

let test_reseat_approval_rules () =
  let rule keeper =
    Printf.sprintf
      {|[[outside_text]]
keeper = %S
writers = ["guest"]
ask = ["runs_code"]
|} keeper
  in
  let seat = "keeper:reviewer" in
  let doc = patch_of ~operator:true (rule "reviewer" ^ rule "other") in
  let next = reseated ~seat ~occupant:"keeper:alice" doc in
  check_has "policy follows the keeper seat" {|keeper = "alice"|} next;
  check_lacks "no rule on the placeholder" "reviewer" next;
  check_has "another keeper's rule stays" {|keeper = "other"|} next;
  Alcotest.(check (list string)) "only a Keeper can take this seat"
    [ "outside_text rule 1" ] (places_left ~seat ~occupant:"group:workers" doc)

let test_connector_reviewer_follows_keeper () =
  let doc =
    patch_of ~operator:true
      ({|[[walks]]
id = "reviewer"
keeper = "host"
|}
       ^ cable ~when_:"writer:guest" "receive" "keeper:host.out.connector_message"
           "keeper:host.in.connector_turn"
       ^ cable ~when_:"writer:guest" "send" "keeper:host.out.connector_answer"
           "keeper:host.in.connector_reply"
       ^ "review = \"reviewer\"\n")
  in
  let next = reseated ~seat:"keeper:host" ~occupant:"keeper:alice" doc in
  let module Path = Patchbay_connector_path in
  let refusals =
    Patchbay_walks.check ~is_operator_keeper:(String.equal "alice")
      [ { patch_id = next.id; utilities = next.utilities; cables = next.cables }, next.walks ]
  in
  Alcotest.(check (list string)) "the reviewer and the reply have the same host"
    [] (List.map Patchbay_walks.refusal_to_string refusals);
  let active = [ { next with enabled = true } ] in
  let carried expected = function
    | Path.Turned_off _ | Path.Filtered _ | Path.Not_wired -> Alcotest.failf "missing cable %s" expected
    | Path.Carried { patch; cable } ->
        Alcotest.(check string) "cable at the new Keeper" expected cable.id;
        patch, cable
  in
  let _ = carried "receive" (Path.message_path ~keeper_name:"alice" ~writer:Guest active) in
  let patch, cable = carried "send" (Path.answer_path ~keeper_name:"alice" ~writer:Guest active) in
  match Path.answer_reviewer patch cable with
  | Error _ | Ok Patchbay_walks.Not_reviewed -> Alcotest.fail "missing reviewer"
  | Ok (Patchbay_walks.Reviewed_by reviewer) ->
      Alcotest.(check (pair string string)) "the reply still goes through the same walk"
        ("reviewer", "alice") (FC.slug_to_string reviewer.id, reviewer.keeper)

let test_walk_host_only () =
  let doc =
    patch_of ~operator:true
      {|[[walks]]
id = "first"
keeper = "author"
instructions = "Keep author literal."
[[walks]]
id = "second"
keeper = "other"
|}
  in
  let seat = "keeper:author" in
  let next = reseated ~seat ~occupant:"keeper:alice" doc in
  Alcotest.(check (list (pair string string))) "only the matching host changes"
    [ ("alice", "Keep author literal."); ("other", "") ]
    (List.map (fun (walk : Patchbay_walks.walk) -> walk.keeper, walk.instructions) next.walks);
  Alcotest.(check (list string)) "a walk needs a Keeper as its host"
    [ "the host of walk first" ] (places_left ~seat ~occupant:"group:workers" doc)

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

let test_seat_name_is_not_left_in_a_switch () =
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
  | Error (Patchbay_reseat.Result_not_a_patch (Patchbay_toml.Unknown_jack reason)) ->
      (* The parser's own reason, as it gave it: the cable ends at a port a
         group does not have. *)
      Alcotest.(check bool)
        ("the parser names the port: " ^ reason) true
        (contains ~needle:"in.inbox" reason)
  | Error
      (Patchbay_reseat.Result_not_a_patch
         (( Patchbay_toml.Invalid_toml _
          | Patchbay_toml.Invalid_schema _
          | Patchbay_toml.Invalid_graph _ ) as error)) ->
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

let test_group_goal_seats () =
  let doc =
    patch_of
      ("\n[[utilities]]\nid = \"split\"\nkind = \"switch\"\nbranches = [\"work=group_goals:editors\"]\n"
       ^ cable ~when_:"group_goals:readers" "in" "domain:goals.out.measured" "utility:split.in.trigger"
       ^ cable "out" "utility:split.out.branch:work" "keeper:lead.in.inbox") in
  let names doc = List.map FC.slug_to_string (Patchbay_reseat.named_groups doc) in
  Alcotest.(check (list string)) "filters alone name both seats" ["editors"; "readers"] (names doc);
  let next = reseated ~seat:"group:readers" ~occupant:"group:builders" doc
    |> reseated ~seat:"group:editors" ~occupant:"group:reviewers" in
  Alcotest.(check (list string)) "both the cable and switch follow the occupants"
    ["builders"; "reviewers"] (names next)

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
      , [ Alcotest.test_case "filters name group seats" `Quick test_group_goal_seats
        ; Alcotest.test_case "a Keeper takes a Keeper's seat" `Quick
            test_keeper_takes_a_keeper_seat
        ; Alcotest.test_case "a group takes a group's seat and the gates that name it"
            `Quick test_group_takes_a_group_seat_and_its_gates
        ; Alcotest.test_case "a Keeper takes a group's seat when every port fits"
            `Quick test_keeper_takes_a_group_seat_when_every_port_fits
        ; Alcotest.test_case
            "a seat's name is not left behind in a gate or a filter" `Quick
            test_seat_name_is_not_left_in_a_gate_or_a_filter
        ; Alcotest.test_case "named members follow a Keeper seat" `Quick
            test_named_members_follow_a_keeper
        ; Alcotest.test_case "approval rules follow a Keeper seat" `Quick test_reseat_approval_rules
        ; Alcotest.test_case "the connector reviewer follows the Keeper" `Quick
            test_connector_reviewer_follows_keeper
        ; Alcotest.test_case "a seat named only by a walk needs a Keeper" `Quick test_walk_host_only
        ; Alcotest.test_case "a seat's name is not left behind in a switch" `Quick
            test_seat_name_is_not_left_in_a_switch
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
