(** A patch whose cables close a loop that turns with no Keeper choosing a
    step is refused when it is saved, and a delivery that would close such a
    loop is kept back when the rosters close it afterwards
    ({!Patchbay_loop}).

    The rows are the patches the rule was drawn up against. Each is read
    under two rosters. Apart: every group has two members of its own, and no
    Keeper the patch names is in a group. Together: every group holds every
    Keeper the patch names and the same two members besides, the roster
    that closes the most loops. *)

module FC = Patchbay_first_class
module S = Patchbay_signal
module E = Patchbay_engine
module P = Patchbay_producer

type verdict =
  | Saved
  | Refused

let verdict_to_string = function
  | Saved -> "saved"
  | Refused -> "refused"

type cable_row = {
  from : string;
  into : string;
  wake : string;
  filter : string;
  exclude_actor : bool;
}

let cable ?(wake = "now") ?(filter = "any") ?(exclude_actor = false) from into
    =
  { from; into; wake; filter; exclude_actor }

let read_patch ?(id = "row") ?(operator_authority = false) ?(declarations = "") cables =
  let toml =
    String.concat "\n"
      (Printf.sprintf
         "[patch]\n\
          name = \"row\"\n\
          description = \"a row of the loop table\"\n\
          enabled = true\n\
          operator_authority = %b\n"
         operator_authority
      :: declarations
      :: List.mapi
           (fun index row ->
             Printf.sprintf
               "[[cables]]\n\
                id = \"c%d\"\n\
                from = %S\n\
                to = %S\n\
                wake = %S\n\
                when = %S\n\
                exclude_actor = %b\n"
               (index + 1) row.from row.into row.wake row.filter
               row.exclude_actor)
           cables)
  in
  match Patchbay_toml.parse_toml ~id toml with
  | Ok doc -> doc
  | Error err ->
      Alcotest.failf "the row does not read: %s\n%s"
        (Patchbay_toml.parse_error_to_string err)
        toml

let keeper_of_addr = function
  | FC.Mod_keeper name -> Some name
  | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ ->
      None

let keepers_named (doc : Patchbay_toml.patch_doc) =
  List.concat_map
    (fun (c : S.cable) ->
      List.filter_map keeper_of_addr [ c.from_jack.owner; c.to_jack.target ])
    doc.cables
  |> List.sort_uniq String.compare

let apart (group : FC.slug) =
  let name = FC.slug_to_string group in
  [ name ^ "-1"; name ^ "-2" ]

let together doc (_ : FC.slug) = keepers_named doc @ [ "member-1"; "member-2" ]

let verdict ~members (doc : Patchbay_toml.patch_doc) =
  match
    Patchbay_loop.loop_through
      (Patchbay_loop.read ~members
         [
           {
             Patchbay_loop.patch_id = doc.id;
             utilities = doc.utilities;
             cables = doc.cables;
           };
         ])
      ~patch_id:doc.id
  with
  | None -> Saved
  | Some (_ : Patchbay_loop.step list) -> Refused

let check_rows ?operator_authority ?declarations rows =
  List.iter
    (fun (label, cables, when_apart, when_together) ->
      let doc = read_patch ?operator_authority ?declarations cables in
      Alcotest.(check string)
        (label ^ " / apart")
        (verdict_to_string when_apart)
        (verdict_to_string (verdict ~members:apart doc));
      Alcotest.(check string)
        (label ^ " / together")
        (verdict_to_string when_together)
        (verdict_to_string (verdict ~members:(together doc) doc)))
    rows

(* No filter and [wake = "now"] on every cable. The verdicts are the same
   whether every cable leaves out the Keeper that made the event or none
   does: in a loop of Keepers that wake one another, the Keeper woken is not
   the one whose turn ended. *)
let plain_rows ~exclude_actor =
  let cable = cable ~exclude_actor in
  [
    ( "turn_closed: a wakes b, b wakes a",
      [
        cable "keeper:a.out.turn_closed" "keeper:b.in.inbox";
        cable "keeper:b.out.turn_closed" "keeper:a.in.inbox";
      ],
      Refused,
      Refused );
    ( "out.all: a wakes b, b wakes a",
      [
        cable "keeper:a.out.all" "keeper:b.in.inbox";
        cable "keeper:b.out.all" "keeper:a.in.inbox";
      ],
      Refused,
      Refused );
    ( "a group's turn_closed into the same group",
      [ cable "group:g.out.turn_closed" "group:g.in.broadcast" ],
      Refused,
      Refused );
    ( "all_idle wakes one of its own group",
      [ cable "group:g.out.all_idle" "group:g.in.dispatch_one" ],
      Refused,
      Refused );
    ( "all_idle wakes a Keeper",
      [ cable "group:g.out.all_idle" "keeper:a.in.inbox" ],
      Saved,
      Refused );
    ( "a's turn_closed to b, the group's turn_closed to a",
      [
        cable "keeper:a.out.turn_closed" "keeper:b.in.inbox";
        cable "group:g.out.turn_closed" "keeper:a.in.inbox";
      ],
      Saved,
      Refused );
    ( "turn_closed: a wakes b, nothing comes back",
      [ cable "keeper:a.out.turn_closed" "keeper:b.in.inbox" ],
      Saved,
      Saved );
    ( "a turn_closed relay a, b, c",
      [
        cable "keeper:a.out.turn_closed" "keeper:b.in.inbox";
        cable "keeper:b.out.turn_closed" "keeper:c.in.inbox";
      ],
      Saved,
      Saved );
    ( "task_created: a wakes b, b wakes a",
      [
        cable "keeper:a.out.task_created" "keeper:b.in.inbox";
        cable "keeper:b.out.task_created" "keeper:a.in.inbox";
      ],
      Saved,
      Saved );
    ( "submitted to the reviewer, rejected back to the maker",
      [
        cable "domain:tasks.out.task_submitted" "keeper:b.in.inbox";
        cable "domain:verifier.out.verdict_rejected" "keeper:a.in.inbox";
      ],
      Saved,
      Saved );
    ( "every Task event to the whole team",
      [ cable "domain:tasks.out.all" "group:g.in.broadcast" ],
      Saved,
      Saved );
    ( "a tool's result to a Keeper, to a group, to another Keeper",
      [
        cable "tool:masc_lane_act.out.all" "keeper:a.in.inbox";
        cable "tool:masc_lane_act.out.failed" "group:g.in.dispatch_one";
        cable "tool:masc_lane_act.out.failed" "keeper:b.in.inbox";
      ],
      Saved,
      Saved );
  ]

let test_plain_cables () =
  check_rows (plain_rows ~exclude_actor:false);
  check_rows (plain_rows ~exclude_actor:true)

(* The rows where the wake, the filter or [exclude_actor] decides. *)
let test_wake_filter_and_exclude_actor () =
  check_rows
    [
      ( "a's turn_closed to a, exclude_actor = false",
        [ cable "keeper:a.out.turn_closed" "keeper:a.in.inbox" ],
        Refused,
        Refused );
      ( "a's turn_closed to a, exclude_actor = true",
        [
          cable ~exclude_actor:true "keeper:a.out.turn_closed"
            "keeper:a.in.inbox";
        ],
        Saved,
        Saved );
      ( "an at_tick turn_closed round trip",
        [
          cable ~wake:"at_tick" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable ~wake:"at_tick" "keeper:b.out.turn_closed" "keeper:a.in.inbox";
        ],
        Refused,
        Refused );
      ( "a carry turn_closed round trip",
        [
          cable ~wake:"carry" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable ~wake:"carry" "keeper:b.out.turn_closed" "keeper:a.in.inbox";
        ],
        Saved,
        Saved );
      ( "now there, carry back",
        [
          cable "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable ~wake:"carry" "keeper:b.out.turn_closed" "keeper:a.in.inbox";
        ],
        Saved,
        Saved );
      ( "an out.all round trip under when = goal:x",
        [
          cable ~filter:"goal:x" "keeper:a.out.all" "keeper:b.in.inbox";
          cable ~filter:"goal:x" "keeper:b.out.all" "keeper:a.in.inbox";
        ],
        Saved,
        Saved );
      ( "no filter there, when = goal:x back",
        [
          cable "keeper:a.out.all" "keeper:b.in.inbox";
          cable ~filter:"goal:x" "keeper:b.out.all" "keeper:a.in.inbox";
        ],
        Saved,
        Saved );
      ( "a group's out.all into the same group, exclude_actor = true",
        [
          cable ~exclude_actor:true "group:g.out.all" "group:g.in.dispatch_one";
        ],
        Refused,
        Refused );
      (* The group falling idle names nobody to leave out. *)
      ( "a group's out.all to a Keeper, exclude_actor = true",
        [ cable ~exclude_actor:true "group:g.out.all" "keeper:a.in.inbox" ],
        Saved,
        Refused );
      ( "a group's turn_closed to a Keeper, exclude_actor = true",
        [
          cable ~exclude_actor:true "group:g.out.turn_closed"
            "keeper:a.in.inbox";
        ],
        Saved,
        Saved );
      ( "a group's turn_closed to a Keeper, exclude_actor = false",
        [ cable "group:g.out.turn_closed" "keeper:a.in.inbox" ],
        Saved,
        Refused );
      ( "a group's out.all to a Keeper outside it, back by that Keeper's \
         turn_closed",
        [
          cable ~exclude_actor:true "group:g.out.all" "keeper:lead.in.inbox";
          cable ~exclude_actor:true "keeper:lead.out.turn_closed"
            "group:g.in.dispatch_one";
        ],
        Refused,
        Refused );
    ]

(* The check follows the members a cable names, not the whole group. *)
let test_a_loop_runs_through_the_named_members () =
  let read members =
    let toml =
      Printf.sprintf
        "[patch]\nname = \"row\"\ndescription = \"\"\n\n[[cables]]\nid = \"c\"\n\
         from = \"keeper:lead.out.turn_closed\"\nto = \"group:team.in.dispatch_one\"\n\
         wake = \"now\"\n%s"
        members
    in
    match Patchbay_toml.parse_toml ~id:"row" toml with
    | Ok doc -> doc
    | Error error -> Alcotest.fail (Patchbay_toml.parse_error_to_string error)
  in
  let members (_ : FC.slug) = [ "lead"; "build"; "design" ] in
  let check what expected names =
    Alcotest.(check string) what (verdict_to_string expected)
      (verdict_to_string (verdict ~members (read names)))
  in
  check "the whole group holds the Keeper whose turn ended" Refused "";
  check "naming it closes the loop" Refused "members = [\"build\", \"lead\"]\n";
  check "naming the others does not" Saved "members = [\"build\", \"design\"]\n"

let panel_declarations =
  {|
[[utilities]]
id = "question"
kind = "panel_input"
preset = "r"

[[utilities]]
id = "speaker"
kind = "model"
preset = "r"
instructions = "Answer the question."

[[utilities]]
id = "answer"
kind = "panel_output"
preset = "r"

[[cables]]
id = "ask"
from = "utility:question.out.fire"
to = "utility:speaker.in.trigger"

[[cables]]
id = "reply"
from = "utility:speaker.out.fire"
to = "utility:answer.in.trigger"
|}

(* Through an add-on's action, its new reading and a panel. An action's
   completion and the output it committed follow the action, the output a
   new reading changed follows the reading, and a panel's end follows its
   deliberation; a turn's end carries no pointer for a panel to deliberate
   on. *)
let test_through_addons_and_panels () =
  let go = "addon:ops/x.in.act:go" in
  let went = "addon:ops/x.out.action_completed:go" in
  let a_ended = "keeper:a.out.turn_closed" in
  let a = "keeper:a.in.inbox" in
  check_rows ~operator_authority:true
    [
      ( "a's turn_closed runs go, its completion wakes a",
        [ cable a_ended go; cable went a ],
        Refused,
        Refused );
      ( "the group's all_idle runs go, its completion goes to the group",
        [
          cable "group:g.out.all_idle" go; cable went "group:g.in.broadcast";
        ],
        Refused,
        Refused );
      ( "go, then another add-on's run, then a",
        [
          cable a_ended go;
          cable went "addon:ops/y.in.act:run";
          cable "addon:ops/y.out.action_completed:run" a;
        ],
        Refused,
        Refused );
      ( "go, then the add-on's out.all wakes a",
        [ cable a_ended go; cable "addon:ops/x.out.all" a ],
        Refused,
        Refused );
      ( "go, then the add-on's output wakes a",
        [ cable a_ended go; cable "addon:ops/x.out.y" a ],
        Refused,
        Refused );
      ( "the group's all_idle runs go, the add-on's output goes to the group",
        [
          cable "group:g.out.all_idle" go;
          cable "addon:ops/x.out.y" "group:g.in.broadcast";
        ],
        Refused,
        Refused );
      ( "go, its completion wakes a under has_ref:addon_output",
        [ cable a_ended go; cable ~filter:"has_ref:addon_output" went a ],
        Refused,
        Refused );
      (* A new reading is a step as an action is: what it reads may be what
         the turn before it changed. *)
      ( "go, its completion refreshes another add-on whose output wakes a",
        [
          cable a_ended go;
          cable went "addon:ops/z.in.refresh";
          cable "addon:ops/z.out.w" a;
        ],
        Refused,
        Refused );
      ( "a refresh, then the add-on's out.all wakes a",
        [
          cable a_ended "addon:ops/x.in.refresh"; cable "addon:ops/x.out.all" a;
        ],
        Refused,
        Refused );
      ( "a refresh, then the add-on's output wakes a",
        [ cable a_ended "addon:ops/x.in.refresh"; cable "addon:ops/x.out.y" a ],
        Refused,
        Refused );
      ( "the group's all_idle refreshes, the output goes to the group",
        [
          cable "group:g.out.all_idle" "addon:ops/x.in.refresh";
          cable "addon:ops/x.out.y" "group:g.in.broadcast";
        ],
        Refused,
        Refused );
      (* A completion carries no Task pointer. *)
      ( "go, its completion wakes a under has_ref:task",
        [ cable a_ended go; cable ~filter:"has_ref:task" went a ],
        Saved,
        Saved );
      ( "go, the completion of another action wakes a",
        [ cable a_ended go; cable "addon:ops/x.out.action_completed:other" a ],
        Saved,
        Saved );
      ( "go, its completion carried to a",
        [ cable a_ended go; cable ~wake:"carry" went a ],
        Saved,
        Saved );
      ( "go, the add-on's output carried to a",
        [ cable a_ended go; cable ~wake:"carry" "addon:ops/x.out.y" a ],
        Saved,
        Saved );
      ( "go, its completion wakes b, nothing comes back",
        [ cable a_ended go; cable went "keeper:b.in.inbox" ],
        Saved,
        Saved );
      (* A new reading completes no action. *)
      ( "a refresh, then the completion of go wakes a",
        [ cable a_ended "addon:ops/x.in.refresh"; cable went a ],
        Saved,
        Saved );
      ( "a refresh, then the add-on's output carried to a",
        [
          cable a_ended "addon:ops/x.in.refresh";
          cable ~wake:"carry" "addon:ops/x.out.y" a;
        ],
        Saved,
        Saved );
    ];
  check_rows ~operator_authority:true ~declarations:panel_declarations
    [
      ( "go, its completion asks a panel, settled wakes a",
        [
          cable a_ended go;
          cable went "panel:r.in.deliberate";
          cable "panel:r.out.settled" a;
        ],
        Refused,
        Refused );
      ( "go, its output asks a panel, degraded wakes a",
        [
          cable a_ended go;
          cable "addon:ops/x.out.y" "panel:r.in.deliberate";
          cable "panel:r.out.degraded" a;
        ],
        Refused,
        Refused );
      ( "a refresh, its output asks a panel, settled wakes a",
        [
          cable a_ended "addon:ops/x.in.refresh";
          cable "addon:ops/x.out.y" "panel:r.in.deliberate";
          cable "panel:r.out.settled" a;
        ],
        Refused,
        Refused );
      ( "a's turn_closed to a panel, settled wakes a",
        [ cable a_ended "panel:r.in.deliberate"; cable "panel:r.out.settled" a ],
        Saved,
        Saved );
      ( "a's turn_closed to a panel, degraded and out.all wake a",
        [
          cable a_ended "panel:r.in.deliberate";
          cable "panel:r.out.degraded" a;
          cable "panel:r.out.all" a;
        ],
        Saved,
        Saved );
      ( "a's turn_closed to a panel, settled wakes b, b's turn_closed wakes a",
        [
          cable a_ended "panel:r.in.deliberate";
          cable "panel:r.out.settled" "keeper:b.in.inbox";
          cable "keeper:b.out.turn_closed" a;
        ],
        Saved,
        Saved );
      ( "a's out.all to a panel, settled wakes a",
        [
          cable "keeper:a.out.all" "panel:r.in.deliberate";
          cable "panel:r.out.settled" a;
        ],
        Saved,
        Saved );
      ( "the group's out.all to a panel, settled goes to the group",
        [
          cable "group:g.out.all" "panel:r.in.deliberate";
          cable "panel:r.out.settled" "group:g.in.broadcast";
        ],
        Saved,
        Saved );
    ]

let with_temp_dir fn =
  let dir = Filename.temp_dir "masc_patchbay_loop_test_" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> fn dir)

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec at i = i + n <= h && (String.sub haystack i n = needle || at (i + 1)) in
  at 0

(* The loop is read across the enabled patches: the second patch closes it
   and is refused, with the cables of both patches named. The same patch
   saves when its cable carries. *)
let test_saving_refuses_the_patch_that_closes_a_loop () =
  with_temp_dir (fun config_root ->
      let save doc =
        Patchbay_toml.save_atomic ~config_root ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
          ~existing:None ~group_members:apart
          ~is_operator_keeper:(fun (_ : string) -> false)
          ~receiver:(Alcotest.failf "asked whose Keeper %s is") doc
      in
      let there =
        read_patch ~id:"there"
          [ cable "keeper:a.out.turn_closed" "keeper:b.in.inbox" ]
      in
      let back wake =
        read_patch ~id:"back"
          [ cable ~wake "keeper:b.out.turn_closed" "keeper:a.in.inbox" ]
      in
      (match save there with
       | Ok () -> ()
       | Error (Patchbay_toml.Save_rejected reason) ->
           Alcotest.failf "the first patch closes nothing: %s" reason
       | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
           Alcotest.failf "the first patch was not written: %s" detail
       | Error (Patchbay_toml.Save_walk_refused refusals) ->
           Alcotest.failf "unexpected walk refusal: %s"
             (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
       | Error (Patchbay_toml.Save_unproduced_cables cables) ->
           Alcotest.failf "the first patch names a jack no event rings: %s"
             (String.concat "; " (List.map Patchbay_toml.unproduced_cable_to_string cables)));
      (match save (back "now") with
       | Error (Patchbay_toml.Save_rejected reason) ->
           List.iter
             (fun needle ->
               Alcotest.(check bool)
                 (Printf.sprintf "the refusal names %s" needle)
                 true
                 (contains ~needle reason))
             [
               "self-running loop";
               "cable 'c1' of patch 'back'";
               "cable 'c1' of patch 'there'";
               "keeper 'a'";
               "keeper 'b'";
             ]
       | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
           Alcotest.failf "the second patch was not read: %s" detail
       | Error (Patchbay_toml.Save_walk_refused refusals) ->
           Alcotest.failf "unexpected walk refusal: %s"
             (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
       | Error (Patchbay_toml.Save_unproduced_cables cables) ->
           Alcotest.failf "the second patch names a jack no event rings: %s"
             (String.concat "; " (List.map Patchbay_toml.unproduced_cable_to_string cables))
       | Ok () -> Alcotest.fail "the second patch closes a loop and was saved");
      match save (back "carry") with
      | Ok () -> ()
      | Error (Patchbay_toml.Save_rejected reason) ->
          Alcotest.failf "a carry cable is no step of a loop: %s" reason
      | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) ->
          Alcotest.failf "the carry patch was not written: %s" detail
      | Error (Patchbay_toml.Save_walk_refused refusals) ->
          Alcotest.failf "unexpected walk refusal: %s"
            (String.concat "; " (List.map Patchbay_wiring.refusal_to_string refusals))
      | Error (Patchbay_toml.Save_unproduced_cables cables) ->
          Alcotest.failf "the carry patch names a jack no event rings: %s"
            (String.concat "; " (List.map Patchbay_toml.unproduced_cable_to_string cables)))

let group_of name =
  match FC.validate_slug name with
  | Ok id -> id
  | Error detail -> Alcotest.failf "group id: %s" detail

(* The Keepers [restricted] names belong to a person; the rest are the
   operator's. A person's Keeper takes rows only from a patch with authority
   over it. *)
let person_keepers restricted name =
  if restricted name then Patchbay_loop_laws.Recipients.Person "person"
  else Patchbay_loop_laws.Recipients.Open

(* What the engine does with [moment]: the deliveries it makes and the ones
   it keeps back as closing a loop. *)
let routed ?operator_authority ?receiver ~rosters cables moment =
  E.step_trigger
    ?receiver
    ~patches:[ read_patch ?operator_authority cables ]
    ~rosters
    ~owner_of_subject:(fun ~subject_key:(_ : string) -> None)
    ~eval_gate:(fun ~assuming:_ (_ : S.gate_condition) -> E.Gate_opens)
    (P.envelope moment)
  |> List.filter_map (function
       | E.Wake_keeper { keeper_name; cable_id; _ } ->
           Some (Printf.sprintf "wake %s via %s" keeper_name cable_id)
       | E.Trigger_addon_act { action_id; cable_id; _ } ->
           Some (Printf.sprintf "run %s via %s" action_id cable_id)
       | E.Trigger_addon_refresh { installation_id; cable_id; _ } ->
           Some (Printf.sprintf "refresh %s via %s" installation_id cable_id)
       | E.Withheld_loop
           { held = E.Loop_wake { keeper_name; wake = _ }; cable_id; _ } ->
           Some (Printf.sprintf "kept back from %s via %s" keeper_name cable_id)
       | E.Withheld_loop
           {
             held = E.Loop_act { action_id; run_id = _; installation_id = _ };
             cable_id;
             _;
           } ->
           Some (Printf.sprintf "kept back %s via %s" action_id cable_id)
       | E.Withheld_loop
           { held = E.Loop_refresh { installation_id; run_id = _ }; cable_id; _ }
         ->
           Some
             (Printf.sprintf "kept back the refresh of %s via %s"
                installation_id cable_id)
       | E.Withheld_loop { held = E.Loop_walk { walk_id }; cable_id; _ } ->
           Some
             (Printf.sprintf "kept back the walk %s via %s"
                (FC.slug_to_string walk_id) cable_id)
       | E.Withheld_from_keeper _ | E.Withheld_goal_links_unread _
       | E.Withheld_delivery_unread _ | E.Withheld_no_member _ | E.Withheld_quorum_short _
       | E.Withheld_gate_unread _ | E.Withheld_gate_shut _ | E.Passed_on _
       | E.Trigger_panel_deliberate _ | E.Trigger_patch_walk _ ->
           None)
  |> List.sort String.compare

let test_one_roster_for_hearing_and_loops () =
  let group = group_of "g" in
  let row names : E.group_roster =
    { group_id = group; members = List.map (fun n -> n, E.Member_idle) names } in
  let without = row ["second"] and with_lead = row ["lead";"lead"] in
  let closed = P.Keeper_turn_closed {event_id = "closed";keeper_name = "lead"} in
  let heard rosters =
    E.heard_at ~rosters (P.envelope closed)
    |> List.filter (FC.equal_module_addr (FC.Mod_group group))
    |> List.length in
  let loop = [cable "group:g.out.turn_closed" "keeper:lead.in.inbox"] in
  Alcotest.(check (list string)) "a second row cannot introduce an unguarded self wake" []
    (routed ~rosters:[without;with_lead] loop closed);
  Alcotest.(check int) "the first row supplies membership" 0 (heard [without;with_lead]);
  Alcotest.(check int) "duplicate members and rows give one address" 1
    (heard [with_lead;without;with_lead]);
  Alcotest.(check (list string)) "an admitted group edge uses the same return graph"
    ["kept back from lead via c1"] (routed ~rosters:[with_lead;without] loop closed);
  Alcotest.(check (list string)) "a delivery with no way back is still made"
    ["wake second via c1"]
    (routed ~rosters:[with_lead;without]
       [cable "group:g.out.turn_closed" "keeper:second.in.inbox"] closed)

let test_blocked_receiver_cannot_close_a_loop () =
  let rosters = [{E.group_id=group_of "g"; members=["alice", E.Member_idle]}] in
  let receiver = person_keepers (String.equal "alice") in
  let closed keeper_name = P.Keeper_turn_closed {event_id="end";keeper_name} in
  List.iter (fun return_to ->
    let cables = [
      cable "group:g.out.turn_closed" "keeper:bob.in.inbox";
      cable "keeper:bob.out.turn_closed" return_to ] in
    Alcotest.(check (list string)) "a restricted receiver cannot complete the return path"
      ["wake bob via c1"]
      (routed ~receiver ~rosters cables (closed "alice"));
    Alcotest.(check (list string)) "the reverse row still cannot reach that member"
      [] (routed ~receiver ~rosters cables (closed "bob"));
    Alcotest.(check (list string)) "an operator patch can return and must be held"
      ["kept back from bob via c1"]
      (routed ~operator_authority:true ~receiver ~rosters cables (closed "alice")))
    ["group:g.in.broadcast";"keeper:alice.in.inbox"]

let test_mixed_authority_return_paths () =
  let forward = read_patch ~id:"forward" [
    cable "keeper:alice.out.turn_closed" "keeper:bob.in.inbox"] in
  let closed = P.envelope (P.Keeper_turn_closed {event_id="closed";keeper_name="alice"}) in
  let rosters = [{E.group_id=group_of "g";
      members=["alice", E.Member_idle; "guest", E.Member_idle]}] in
  let routed_back ~operator_authority ~restricted =
    let back = read_patch ~id:"return" ~operator_authority [
      cable "keeper:bob.out.turn_closed" "group:g.in.quorum:2"] in
    E.step_trigger ~patches:[forward;back] ~rosters
      ~owner_of_subject:(fun ~subject_key:_ -> None) ~eval_gate:(fun ~assuming:_ _ -> E.Gate_opens)
      ~receiver:(person_keepers (String.equal restricted)) closed
  in
  (match routed_back ~operator_authority:false ~restricted:"guest" with
   | [E.Wake_keeper {keeper_name="bob";patch_id="forward";_}] -> ()
   | _ -> Alcotest.fail "the incomplete return quorum cannot reach alice");
  List.iter (fun restricted ->
    match routed_back ~operator_authority:true ~restricted with
    | [E.Withheld_loop {held=E.Loop_wake {keeper_name="bob";_};_}] -> ()
    | _ -> Alcotest.fail "the return patch carries its own authority")
    ["alice"; "guest"]

let lead_and_second =
  [
    {
      E.group_id = group_of "g";
      members = [ ("lead", E.Member_idle); ("second", E.Member_idle) ];
    };
  ]

(* A roster can close a loop after the patch was saved. The engine then
   keeps back the delivery that closes it and makes the others: of the two
   members the broadcast reaches, only the one whose turn end wakes the
   lead again is left untold. *)
let test_routing_keeps_back_the_delivery_that_closes_a_loop () =
  Alcotest.(check (list string))
    "the lead's turn end"
    [ "kept back from first via c1"; "wake second via c1" ]
    (routed
       ~rosters:
         [
           {
             E.group_id = group_of "g";
             members = [ ("first", E.Member_idle); ("second", E.Member_idle) ];
           };
         ]
       [
         cable "keeper:lead.out.turn_closed" "group:g.in.broadcast";
         cable "keeper:first.out.turn_closed" "keeper:lead.in.inbox";
       ]
       (P.Keeper_turn_closed { event_id = "turn-1"; keeper_name = "lead" }))

(* The same when the event is a group falling idle, and when the delivery is
   an add-on action whose completion comes back to the Keeper's group. *)
let test_routing_keeps_back_a_group_idle_wake_and_an_action () =
  Alcotest.(check (list string))
    "the group falls idle and wakes one of its members"
    [ "kept back from lead via c1" ]
    (routed ~rosters:lead_and_second
       [ cable "group:g.out.all_idle" "keeper:lead.in.inbox" ]
       (P.Group_all_idle { event_id = "idle-1"; group_id = group_of "g" }));
  Alcotest.(check (list string))
    "the lead's turn end runs an action whose completion goes to its group"
    [ "kept back go via c1" ]
    (routed ~operator_authority:true ~rosters:lead_and_second
       [
         cable "keeper:lead.out.turn_closed" "addon:ops/x.in.act:go";
         cable "addon:ops/x.out.action_completed:go" "group:g.in.broadcast";
       ]
       (P.Keeper_turn_closed { event_id = "turn-2"; keeper_name = "lead" }))

(* A new reading is kept back as an action is, and made when its output
   reaches nobody whose turn ended. *)
let test_routing_keeps_back_a_refresh_whose_output_leads_back () =
  let cables back =
    [
      cable "keeper:lead.out.turn_closed" "addon:ops/x.in.refresh";
      cable "addon:ops/x.out.y" back;
    ]
  in
  let lead_ended =
    P.Keeper_turn_closed { event_id = "turn-4"; keeper_name = "lead" }
  in
  Alcotest.(check (list string))
    "the lead's turn end refreshes an add-on whose output goes to its group"
    [ "kept back the refresh of x via c1" ]
    (routed ~rosters:lead_and_second (cables "group:g.in.broadcast") lead_ended);
  Alcotest.(check (list string))
    "the output goes to a Keeper whose turn end no cable hears"
    [ "refresh x via c1" ]
    (routed ~rosters:lead_and_second (cables "keeper:other.in.inbox") lead_ended)

(* A carry row starts no turn, so it is delivered even when its receiver's
   turn end wakes the sender. *)
let test_routing_delivers_a_carry_row_beside_a_way_back () =
  Alcotest.(check (list string))
    "a's turn end"
    [ "wake b via c1" ]
    (routed ~rosters:[]
       [
         cable ~wake:"carry" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
         cable "keeper:b.out.turn_closed" "keeper:a.in.inbox";
         cable "domain:tasks.out.task_created" "keeper:b.in.inbox";
       ]
       (P.Keeper_turn_closed { event_id = "turn-3"; keeper_name = "a" }))

(* Test the graph independently of walk runner admission. A turn can
   trigger an add-on, its output can feed a walk, and a walk ending
   can wake the original Keeper without a new choice. *)
let test_walk_scope_and_return () =
  let module L = Patchbay_loop in
  let port = function Ok jack -> jack | Error why -> Alcotest.fail why in
  let wire ?(wake = FC.Wake_now) ?(filter = S.Filter_any) id from into : S.cable =
    { id; from_jack = port (FC.parse_out_jack from); to_jack = port (FC.parse_in_jack into);
      to_members = S.Every_member; wake; filter; exclude_actor = true; gate = None }
  in
  let patch patch_id cables : L.patch = { patch_id; utilities = []; cables } in
  let start = wire "act" "keeper:a.out.turn_closed" "addon:ops/x.in.act:go" in
  let call = wire "call" "addon:ops/x.out.action_completed:go" "walk:inspect.in.run" in
  let wake ?wake ?filter outcome =
    wire ?wake ?filter "wake" ("walk:inspect.out." ^ outcome) "keeper:a.in.inbox"
  in
  let action = L.Action { run_id = "ops"; installation_id = "x"; action_id = "go" } in
  let check ?(first = ("act", action)) label expected patches =
    let graph = L.read ~members:apart patches in
    Alcotest.(check bool) (label ^ " in the static graph") expected
      (Option.is_some (L.loop_through graph ~patch_id:"p"));
    let cable_id, receiver = first in
    let routed ~deny ~cable_id =
      let can_wake (patch : L.patch) keeper =
        not (Option.equal String.equal (Some patch.patch_id) deny && String.equal keeper "a")
      in
      let live = L.read_for_routing ~members:apart
          (List.map (fun patch -> patch, can_wake patch) patches) in
      L.leads_back live (L.Keeper_turn_closed "a") ~patch_id:"p" ~cable_id receiver
    in
    Alcotest.(check bool) (label ^ " when routing the turn") expected
      (routed ~deny:None ~cable_id);
    Alcotest.(check bool) (label ^ " on an unrelated cable") false
      (routed ~deny:None ~cable_id:"unrelated");
    if expected then (
      let closing =
        List.find (fun (patch : L.patch) ->
          List.exists (fun (c : S.cable) -> FC.equal_module_addr c.to_jack.target (FC.Mod_keeper "a"))
            patch.cables) patches
      in
      Alcotest.(check bool) (label ^ " requires the return patch to allow the wake") false
        (routed ~deny:(Some closing.patch_id) ~cable_id);
      let other = if String.equal closing.patch_id "p" then "q" else "p" in
      Alcotest.(check bool) (label ^ " the sending patch cannot veto another patch") true
        (routed ~deny:(Some other) ~cable_id))
  in
  List.iter (fun ending ->
    check ending true [patch "p" [start; call; wake ending]];
    check "other patch with the same name" false
      [patch "p" [start; call]; patch "q" [wake ending]];
    check "carry waits for a turn" false [patch "p" [start; call; wake ~wake:FC.Wake_carry ending]];
    check "a filter on the walk's answer" true
      [patch "p" [start; call; wake ~filter:(S.Filter_has_ref FC.Walk_result_ref) ending]];
    check "the walk did not forward the add-on reference" false
      [patch "p" [start; call; wake ~filter:(S.Filter_has_ref FC.Addon_output_ref) ending]])
    ["answered"; "blocked"; "failed"];
  let relay condition filter =
    let gate = port (FC.validate_slug "relay") in
    let incoming = wire "to-gate" "walk:inspect.out.blocked" "utility:relay.in.trigger" in
    let outgoing = wire ~filter "fire" "utility:relay.out.fire" "keeper:a.in.inbox" in
    { (patch "p" [start; call; incoming; outgoing]) with
      utilities = [gate, `Gate (S.Gate_const condition)] }
  in
  check "open relay" true [relay true S.Filter_any];
  check "closed relay" false [relay false S.Filter_any];
  check "filter after relay" false [relay true (S.Filter_has_ref FC.Panel_run_ref)];
  (* A judge of the add-on's own question wakes the Keeper whose turn made the
     add-on ask. The filter behind the Gate reads the add-on's pointer. *)
  let judged_ask filter =
    let gate = port (FC.validate_slug "relay") in
    let asked = wire "asked" "addon:ops/x.out.exact:grade" "utility:relay.in.trigger" in
    let judge = wire ~filter "judge" "utility:relay.out.fire" "walk:inspect.in.run" in
    { (patch "p" [start; asked; judge; wake "answered"]) with
      utilities = [gate, `Gate (S.Gate_const true)] }
  in
  check "an exact request comes back through its judge" true [judged_ask S.Filter_any];
  check "the judge's cable asks for the request's pointer" true
    [judged_ask (S.Filter_has_ref FC.Exact_request_ref)];
  check "the judge's cable asks for a pointer the request lacks" false
    [judged_ask (S.Filter_has_ref FC.Task_ref)];
  let switch filter =
    let selector = port (FC.validate_slug "route") in
    let incoming = wire "branch" "walk:inspect.out.failed" "utility:route.in.trigger" in
    let outgoing = wire "notify" "utility:route.out.branch:alert" "keeper:a.in.inbox" in
    { (patch "p" [start; call; incoming; outgoing]) with
      utilities = [selector, `Switch ["alert", filter]] }
  in
  check "switch accepts the failure" true [switch S.Filter_any];
  check "switch expects an absent reference" false [switch (S.Filter_has_ref FC.Task_ref)];
  let into_panel = wire "judge" "walk:inspect.out.answered" "panel:f.in.deliberate" in
  let judged = wire "judged" "panel:f.out.settled" "keeper:a.in.inbox" in
  check "the answer starts a panel that wakes the Keeper" true
    [patch "p" [start; call; into_panel; judged]];
  check "the panel result cannot return through another patch" false
    [patch "p" [start; call; into_panel]; patch "q" [judged]];
  let independent = wire "other" "addon:ops/y.out.action_completed:go" "panel:f.in.deliberate" in
  check "two independently triggered panels with the same name" false
    [patch "p" [start; call; into_panel]; patch "q" [independent; judged]];
  check "a shared action can still run another patch's panel" true
    [patch "p" [start]; patch "q" [call; into_panel; judged]];
  check "the answer starts another walk that wakes the Keeper" true
    [patch "p" [start; call;
       wire "next" "walk:inspect.out.answered" "walk:review.in.run";
       wire "reviewed" "walk:review.out.answered" "keeper:a.in.inbox"]];
  let second = wire "second" "addon:ops/y.out.action_completed:go" "walk:inspect.in.run" in
  check "two separately triggered walks with the same name" false
    [patch "p" [start; call]; patch "q" [second; wake "answered"]];
  check "a shared add-on still connects patches" true
    [patch "p" [start]; patch "q" [call; wake "answered"]];
  let walk = L.Walk { patch_id = "p"; walk_id = port (FC.validate_slug "inspect") } in
  check ~first:("direct", walk) "a turn end has no record to feed a walk" false
    [patch "p" [wire "direct" "keeper:a.out.turn_closed" "walk:inspect.in.run"; wake "answered"]]

let () =
  Alcotest.run "patchbay_loop"
    [
      ( "saving",
        [
          Alcotest.test_case "walk scope, payload and return to a turn" `Quick
            test_walk_scope_and_return;
          Alcotest.test_case "plain cables" `Quick test_plain_cables;
          Alcotest.test_case "wake, filter and exclude_actor" `Quick
            test_wake_filter_and_exclude_actor;
          Alcotest.test_case "a loop runs through the named members" `Quick
            test_a_loop_runs_through_the_named_members;
          Alcotest.test_case "through add-ons and panels" `Quick
            test_through_addons_and_panels;
          Alcotest.test_case "the patch that closes a loop is refused" `Quick
            test_saving_refuses_the_patch_that_closes_a_loop;
        ] );
      ( "routing",
        [
          Alcotest.test_case "cross-patch quorum uses the return patch" `Quick
            test_mixed_authority_return_paths;
          Alcotest.test_case "receiver authority also governs return paths" `Quick
            test_blocked_receiver_cannot_close_a_loop;
          Alcotest.test_case "one roster for hearing and loop detection" `Quick
            test_one_roster_for_hearing_and_loops;
          Alcotest.test_case "the delivery that closes a loop is kept back"
            `Quick test_routing_keeps_back_the_delivery_that_closes_a_loop;
          Alcotest.test_case "a group's idle wake and an action are kept back"
            `Quick test_routing_keeps_back_a_group_idle_wake_and_an_action;
          Alcotest.test_case "a refresh whose output leads back is kept back"
            `Quick test_routing_keeps_back_a_refresh_whose_output_leads_back;
          Alcotest.test_case "a carry row beside a way back is delivered"
            `Quick test_routing_delivers_a_carry_row_beside_a_way_back;
        ] );
    ]
