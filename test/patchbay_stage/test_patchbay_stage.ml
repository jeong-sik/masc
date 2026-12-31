module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

let ok_or_fail ~ctx = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: unexpected error: %s" ctx msg

let layout_ok ~ctx = function
  | Ok v -> v
  | Error err ->
      Alcotest.failf "%s: unexpected layout error: %s" ctx
        (BL.layout_error_to_string err)

let slug_exn s = ok_or_fail ~ctx:("slug:" ^ s) (FC.validate_slug s)
let addr_exn s = ok_or_fail ~ctx:("addr:" ^ s) (FC.parse_module_addr s)
let out_exn s = ok_or_fail ~ctx:("out:" ^ s) (FC.parse_out_jack s)
let in_exn s = ok_or_fail ~ctx:("in:" ^ s) (FC.parse_in_jack s)

let cable id from_s to_s : BL.cable_edge =
  { id; from_jack = out_exn from_s; to_jack = in_exn to_s }

(* This library reads the value of one key. Which keys a patch document may
   hold is Patchbay_toml's to say (test_patchbay_core). These two pick the
   value out of a document so the cases below can stay TOML text. *)
let toml_value_at ~path raw =
  match Otoml_strings.parse raw with
  | Error msg -> Alcotest.failf "test TOML does not parse: %s" msg
  | Ok doc -> Otoml.find_opt doc Otoml.get_value path

let bays_in raw =
  match toml_value_at ~path:[ "bays" ] raw with
  | None -> Alcotest.fail "test TOML has no [[bays]]"
  | Some value -> BL.bays_of_toml value

let mounted_in raw =
  match toml_value_at ~path:[ "patch"; "mounted" ] raw with
  | None -> Alcotest.fail "test TOML has no [patch].mounted"
  | Some value -> BL.mounted_of_toml value

let bay_module_strings (layout : BL.rack_layout) =
  List.map
    (fun (b : BL.stage_bay) -> List.map FC.module_addr_to_string b.modules)
    layout.bays

let find_cable_geometry (layout : BL.rack_layout) cable_id =
  match
    List.find_opt
      (fun (c : BL.routed_cable) -> String.equal c.cable_id cable_id)
      layout.cables
  with
  | Some c -> c.geometry
  | None -> Alcotest.failf "missing routed cable '%s'" cable_id

let geometry_label = function
  | BL.Forward_span { from_bay; to_bay; span } ->
      Printf.sprintf "fwd(%d->%d,span=%d)" from_bay to_bay span
  | BL.Intra_bay_vertical { bay_index; from_slot; to_slot; slot_delta } ->
      Printf.sprintf "vert(bay=%d,%d->%d,delta=%d)" bay_index from_slot to_slot
        slot_delta
  | BL.Feedback_return { from_bay; to_bay; span } ->
      Printf.sprintf "fb(%d->%d,span=%d)" from_bay to_bay span

(* ------------------------------------------------------------------------- *)
(* 1. First-Class Module kinds round-trip, strict rejection, auth     *)
(* ------------------------------------------------------------------------- *)

let test_schedule_addresses () =
  let schedules =
    [ "radio.am", "schedule:.radio%2Eam";
      "radio%2Eam", "schedule:radio%2Eam";
      ".radio%2Eam", "schedule:.%2Eradio%252Eam";
      " DJ.out.밤\n", "schedule:.%20DJ%2Eout%2E%EB%B0%A4%0A" ]
  in
  List.iter (fun (id, address) ->
    let jack : FC.out_jack = { owner = FC.Mod_schedule id; port = FC.Out_schedule_tick } in
    Alcotest.(check string) "cable address" (address ^ ".out.tick") (FC.out_jack_to_string jack);
    let read = out_exn (address ^ ".out.tick") in
    Alcotest.(check (option string)) "same schedule" (Some id)
      (FC.schedule_id_of_module_addr read.owner);
    Alcotest.(check bool) "valid tick" true (Result.is_ok (FC.validate_out_jack read)))
    schedules;
  List.iter (fun invalid ->
    Alcotest.(check bool) invalid true (Result.is_error (FC.parse_module_addr invalid)))
    [ "schedule:.radio"; "schedule:.radio%2eam"; "schedule:.%20"; "schedule:.%FF%20" ]

let test_addon_addresses () =
  List.iter (fun (run_id, installation_id, address) ->
    let owner = FC.Mod_addon { run_id; installation_id } in
    let jack : FC.out_jack = { owner; port = FC.Out_addon_output "rows" } in
    Alcotest.(check string) "cable address" (address ^ ".out.rows") (FC.out_jack_to_string jack);
    let read = out_exn (address ^ ".out.rows") in
    Alcotest.(check bool) "same installation" true (FC.equal_module_addr owner read.owner);
    Alcotest.(check bool) "valid output" true (Result.is_ok (FC.validate_out_jack read)))
    [ "home", "kitchen:radio", "addon:home/kitchen:radio";
      "home", "라디오", "addon:home/라디오";
      "home", "radio.main", "addon:home/.radio%2Emain";
      "home", "my radio", "addon:home/.my%20radio";
      "a", "b/c", "addon:a/.b%2Fc";
      "a/b", "c", "addon:.a%2Fb/c" ];
  List.iter (fun invalid ->
    Alcotest.(check bool) invalid true (Result.is_error (FC.parse_module_addr invalid)))
    [ "addon:home/radio.main"; "addon:home/.radio"; "addon:/c"; "addon:a/" ]

let test_first_class_roundtrip () =
  let samples =
    [
      "keeper:alpha";
      "group:reviewers";
      "goal:goal-42";
      "goal:release.1 beta";
      "keeper:dev.one";
      "domain:goals";
      "domain:tasks";
      "domain:verifier";
      "panel:joj-panel";
      "board:rfc";
      "domain:board";
      "schedule:nightly-audit";
      "addon:run1/ego";
      "tool:masc_transition";


      "utility:join-4";
    ]
  in
  List.iter
    (fun raw ->
      let parsed = addr_exn raw in
      Alcotest.(check string)
        ("roundtrip " ^ raw) raw
        (FC.module_addr_to_string parsed))
    samples;
  let out_jacks =
    [
      "keeper:alpha.out.turn_closed";
      "group:reviewers.out.all_idle";
      "goal:goal-42.out.completed";
      "goal:phase.out.one 2.out.completed";
      "keeper:build.out.out.turn_closed";
      "goal:goal-42.out.executing";
      "domain:goals.out.criterion_reviewed";
      "goal:goal-42.out.measured";
      "domain:tasks.out.task_claimed";
      "domain:verifier.out.verdict_approved";
      "panel:joj-panel.out.settled";
      "board:rfc.out.post_published";
      "domain:board.out.comment_published";
      "schedule:hourly.out.tick";
      "schedule:hourly.out.all";
      "addon:run1/ego.out.snapshot";
      "addon:run1/ego.out.action_completed:publish";
      "addon:run1/ego.out.exact:grade";
      "tool:masc_transition.out.succeeded";
      "tool:masc_transition.out.failed";


      "utility:join-4.out.fire";
      "utility:router.out.branch:fast";
    ]
  in
  List.iter
    (fun raw ->
      let j = out_exn raw in
      Alcotest.(check string)
        ("out roundtrip " ^ raw) raw (FC.out_jack_to_string j);
      match FC.validate_out_jack j with
      | Ok () -> ()
      | Error errs ->
          Alcotest.failf "expected valid out jack %s, got %s" raw
            (String.concat "; " (List.map FC.jack_error_to_string errs)))
    out_jacks;
  let in_jacks =
    [
      "keeper:alpha.in.inbox";
      "keeper:dev.in.one.in.inbox";
      "group:reviewers.in.dispatch_one";
      "group:reviewers.in.route_owner";
      "group:reviewers.in.broadcast";
      "group:reviewers.in.quorum:3";
      "panel:joj-panel.in.deliberate";
      "addon:run1/ego.in.refresh";
      "addon:run1/ego.in.act:publish";
      "utility:gate-1.in.trigger";
    ]
  in
  List.iter
    (fun raw ->
      let j = in_exn raw in
      Alcotest.(check string)
        ("in roundtrip " ^ raw) raw (FC.in_jack_to_string j);
      match FC.validate_in_jack j with
      | Ok () -> ()
      | Error errs ->
          Alcotest.failf "expected valid in jack %s, got %s" raw
            (String.concat "; " (List.map FC.jack_error_to_string errs)))
    in_jacks

let test_strict_rejection_and_authority () =
  let bad_addrs =
    [
      "";
      "unknown:foo";
      "keeper:";
      "keeper:has space";
      "keeper:..";
      "keeper:a/b";
      "goal: padded";
      "goal:padded ";
      "group:BadUpper";
      "group:bad--hyphen";
      "domain:unknown";
      "connector:slack"; "domain:artifacts"; "domain:candle";
      "connector:telegram";
      "addon:missing-slash";
      "addon:r/a/extra";
      "board:NoCaps";
      "schedule:   ";
      "panel:";
    ]
  in
  List.iter
    (fun raw ->
      match FC.parse_module_addr raw with
      | Error _ -> ()
      | Ok a ->
          Alcotest.failf "expected address '%s' to be rejected, got %s" raw
            (FC.module_addr_to_string a))
    bad_addrs;
  let output_only_in_jacks =
    [
      "tool:masc_transition.in.inbox";
      "schedule:nightly.in.trigger";
      "connector:slack.in.inbox";
      "goal:g-1.in.trigger";
      "domain:goals.in.trigger";
      "domain:tasks.in.trigger";
      "domain:verifier.in.trigger";
      "board:rfc.in.inbox";
      "domain:board.in.inbox";
      "domain:artifacts.in.trigger";
      "domain:candle.in.trigger";
    ]
  in
  List.iter
    (fun raw ->
      match FC.parse_in_jack raw with
      | Error _ -> ()
      | Ok j ->
          Alcotest.failf "expected output-only in jack '%s' to fail, got %s" raw
            (FC.in_jack_to_string j))
    output_only_in_jacks;
  (match FC.parse_in_jack "group:reviewers.in.quorum:0" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "quorum:0 must be rejected");
  (match
     FC.validate_in_jack
       { target = FC.Mod_group (slug_exn "reviewers"); port = FC.In_group_quorum 0 }
   with
  | Error [ FC.Invalid_quorum { required = 0 } ] -> ()
  | Ok () | Error _ -> Alcotest.fail "expected Invalid_quorum 0");
  (match
     FC.validate_out_jack
       {
         owner = FC.Mod_addon { run_id = "r1"; installation_id = "ego" };
         port = FC.Out_addon_output "all";
       }
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () | Error _ -> Alcotest.fail "reserved addon output 'all' must fail");
  (match
     FC.validate_out_jack
       {
         owner = FC.Mod_addon { run_id = "r1"; installation_id = "ego" };
         port = FC.Out_addon_output "action_completed:pub";
       }
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () | Error _ ->
      Alcotest.fail "reserved addon output 'action_completed:*' must fail");
  (match FC.validate_in_jack (in_exn "keeper:Foo.in.inbox") with
  | Error [ FC.Invalid_identifier { context = "keeper name"; value = "Foo"; reason = _ } ] -> ()
  | Ok () | Error _ -> Alcotest.fail "no cable may end at a Keeper that cannot exist");
  (* Operator authority predicates *)
  Alcotest.(check bool)
    "in.act requires operator authority" true
    (FC.requires_operator_authority_in_port (FC.In_addon_act "publish"));
  Alcotest.(check bool)
    "panel in.deliberate requires operator authority" true
    (FC.requires_operator_authority_in_port FC.In_panel_deliberate);
  Alcotest.(check bool)
    "in.refresh does not require operator authority" false
    (FC.requires_operator_authority_in_port FC.In_addon_refresh);
  Alcotest.(check bool)
    "in.inbox does not require operator authority" false
    (FC.requires_operator_authority_in_port FC.In_keeper_inbox);
  Alcotest.(check bool)
    "group dispatch_one does not require operator authority" false
    (FC.requires_operator_authority_in_port FC.In_group_dispatch_one)

(* ------------------------------------------------------------------------- *)
(* 2. Deterministic Tarjan SCC turnless-cycle validation                     *)
(* ------------------------------------------------------------------------- *)

let test_turnless_cycles () =
  let u1 = FC.Mod_utility (slug_exn "u1") in
  let u2 = FC.Mod_utility (slug_exn "u2") in
  let addon_x = FC.Mod_addon { run_id = "r"; installation_id = "x" } in
  let panel_a = FC.Mod_panel (slug_exn "joj") in
  let reviewers = FC.Mod_group (slug_exn "reviewers") in
  let keeper_a = FC.Mod_keeper "a" in
  let keeper_b = FC.Mod_keeper "b" in
  (* Pure utility combinational cycle rejected *)
  (match
     FC.validate_turnless_cycles
       [ { patch_id = "p1"; edges = [ (u1, u2); (u2, u1) ] } ]
   with
  | Error [ FC.Combinational_utility_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string)) "utility cycle names its patch" [ "p1" ]
        patch_ids;
      Alcotest.(check (list string))
        "utility cycle witness"
        [ "utility:u1"; "utility:u2"; "utility:u1" ]
        path
  | Ok () | Error _ -> Alcotest.fail "expected Combinational_utility_cycle");
  (* Same utility slug across different patches is isolated (no false cycle) *)
  (match
     FC.validate_turnless_cycles
       [
         { patch_id = "p1"; edges = [ (u1, u2) ] };
         { patch_id = "p2"; edges = [ (u2, u1) ] };
       ]
   with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "isolated utilities across patches should pass: %s"
        (String.concat "; " (List.map FC.cycle_error_to_string errs)));
  (* Single-patch addon <-> panel cycle rejected *)
  (match
     FC.validate_turnless_cycles
       [ { patch_id = "p1"; edges = [ (addon_x, panel_a); (panel_a, addon_x) ] } ]
   with
  | Error [ FC.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string)) "single patch id" [ "p1" ] patch_ids;
      Alcotest.(check (list string))
        "addon-panel witness"
        [ "addon:r/x"; "panel:joj"; "addon:r/x" ]
        path
  | Ok () | Error _ -> Alcotest.fail "expected single-patch Turnless_async_cycle");
  (* An add-on reaches the other patch but the second panel has its own output. *)
  (match
     FC.validate_turnless_cycles
       [
         { patch_id = "p1"; edges = [ (panel_a, addon_x) ] };
         { patch_id = "p2"; edges = [ (addon_x, panel_a) ] };
       ]
   with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "independent panels must not close a cycle: %s"
        (String.concat "; " (List.map FC.cycle_error_to_string errs)));
  (* A return path through another shared add-on still closes a cycle. *)
  let addon_y = FC.Mod_addon { run_id = "r"; installation_id = "y" } in
  (match
     FC.validate_turnless_cycles
       [
         { patch_id = "p1"; edges = [ (addon_y, panel_a); (panel_a, addon_x) ] };
         { patch_id = "p2"; edges = [ (addon_x, addon_y) ] };
       ]
   with
  | Error [ FC.Turnless_async_cycle { patch_ids; _ } ] ->
      Alcotest.(check (list string)) "both patches close the cycle" [ "p1"; "p2" ] patch_ids
  | Ok () | Error _ -> Alcotest.fail "expected cross-patch Turnless_async_cycle");
  (* One cable from an Add-on back to itself fires with no turn in between *)
  (match
     FC.validate_turnless_cycles
       [ { patch_id = "p1"; edges = [ (addon_x, addon_x) ] } ]
   with
  | Error [ FC.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string)) "self-loop patch id" [ "p1" ] patch_ids;
      Alcotest.(check (list string))
        "self-loop witness"
        [ "addon:r/x"; "addon:r/x" ]
        path
  | Ok () | Error _ -> Alcotest.fail "expected self-loop Turnless_async_cycle");
  (* Cycles broken by Keeper or Group turn boundary are allowed *)
  (match
     FC.validate_turnless_cycles
       [
         {
           patch_id = "p1";
           edges =
             [
               (panel_a, reviewers);
               (reviewers, panel_a);
               (keeper_a, keeper_b);
               (keeper_b, keeper_a);
             ];
         };
       ]
   with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "turn-bearing cycles must be allowed: %s"
        (String.concat "; " (List.map FC.cycle_error_to_string errs)))

(* ------------------------------------------------------------------------- *)
(* 3. User Topology 1: 5-Stage Serial Chain (- a - b - c - d - e -)          *)
(* ------------------------------------------------------------------------- *)

let test_serial_five_stage_chain () =
  let cables =
    [
      cable "c1" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
      cable "c2" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
      cable "c3" "keeper:c.out.turn_closed" "keeper:d.in.inbox";
      cable "c4" "keeper:d.out.turn_closed" "keeper:e.in.inbox";
    ]
  in
  let layout = layout_ok ~ctx:"serial-keepers" (BL.compute ~cables ()) in
  Alcotest.(check (list (list string)))
    "5 horizontal un-bucketed keeper bays"
    [
      [ "keeper:a" ];
      [ "keeper:b" ];
      [ "keeper:c" ];
      [ "keeper:d" ];
      [ "keeper:e" ];
    ]
    (bay_module_strings layout);
  List.iteri
    (fun i cid ->
      Alcotest.(check string)
        ("serial cable " ^ cid)
        (Printf.sprintf "fwd(%d->%d,span=1)" i (i + 1))
        (geometry_label (find_cable_geometry layout cid)))
    [ "c1"; "c2"; "c3"; "c4" ];
  (* Mixed 1st-class chain: tool -> addon -> group -> panel -> keeper *)
  let mixed_cables =
    [
      cable "m1" "tool:hourly.out.succeeded" "addon:r/collector.in.refresh";
      cable "m2" "addon:r/collector.out.items" "group:builders.in.dispatch_one";
      cable "m3" "group:builders.out.task_submitted"
        "panel:judge.in.deliberate";
      cable "m4" "panel:judge.out.settled" "keeper:archivist.in.inbox";
    ]
  in
  let mixed = layout_ok ~ctx:"serial-mixed" (BL.compute ~cables:mixed_cables ()) in
  Alcotest.(check (list (list string)))
    "5 horizontal mixed first-class bays"
    [
      [ "tool:hourly" ];
      [ "addon:r/collector" ];
      [ "group:builders" ];
      [ "panel:judge" ];
      [ "keeper:archivist" ];
    ]
    (bay_module_strings mixed)

(* ------------------------------------------------------------------------- *)
(* 4. User Topology 2A & 2B: Diamond Fan-Out + Vertical Spine + Fan-In       *)
(* ------------------------------------------------------------------------- *)

let test_diamond_with_vertical_spine () =
  (* Scrambled fan-out declaration order to prove vertical spine drives slots *)
  let cables =
    [
      cable "fo-d" "group:ga.out.task_submitted" "keeper:d.in.inbox";
      cable "fo-b" "group:ga.out.task_submitted" "keeper:b.in.inbox";
      cable "fo-a" "group:ga.out.task_submitted" "keeper:a.in.inbox";
      cable "fo-c" "group:ga.out.task_submitted" "keeper:c.in.inbox";
      cable "sp-ab" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
      cable "sp-bc" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
      cable "sp-cd" "keeper:c.out.turn_closed" "keeper:d.in.inbox";
      cable "fi-a" "keeper:a.out.task_submitted" "keeper:na.in.inbox";
      cable "fi-b" "keeper:b.out.task_submitted" "keeper:na.in.inbox";
      cable "fi-c" "keeper:c.out.task_submitted" "keeper:na.in.inbox";
      cable "fi-d" "keeper:d.out.task_submitted" "keeper:na.in.inbox";
    ]
  in
  let layout = layout_ok ~ctx:"diamond-spine" (BL.compute ~cables ()) in
  Alcotest.(check (list (list string)))
    "3 bays with vertical spine ordered a,b,c,d"
    [
      [ "group:ga" ];
      [ "keeper:a"; "keeper:b"; "keeper:c"; "keeper:d" ];
      [ "keeper:na" ];
    ]
    (bay_module_strings layout);
  List.iter
    (fun cid ->
      Alcotest.(check string)
        ("fan-out " ^ cid) "fwd(0->1,span=1)"
        (geometry_label (find_cable_geometry layout cid)))
    [ "fo-a"; "fo-b"; "fo-c"; "fo-d" ];
  List.iteri
    (fun i cid ->
      Alcotest.(check string)
        ("spine " ^ cid)
        (Printf.sprintf "vert(bay=1,%d->%d,delta=1)" i (i + 1))
        (geometry_label (find_cable_geometry layout cid)))
    [ "sp-ab"; "sp-bc"; "sp-cd" ];
  List.iter
    (fun cid ->
      Alcotest.(check string)
        ("fan-in " ^ cid) "fwd(1->2,span=1)"
        (geometry_label (find_cable_geometry layout cid)))
    [ "fi-a"; "fi-b"; "fi-c"; "fi-d" ]

(* ------------------------------------------------------------------------- *)
(* 5. User Topology 2C: Diamond with Bidirectional Peer Cyclic Spine         *)
(* ------------------------------------------------------------------------- *)

let test_diamond_bidirectional_peer_spine () =
  let cables =
    [
      cable "fo-a" "group:ga.out.task_submitted" "keeper:a.in.inbox";
      cable "fo-b" "group:ga.out.task_submitted" "keeper:b.in.inbox";
      cable "fo-c" "group:ga.out.task_submitted" "keeper:c.in.inbox";
      cable "fo-d" "group:ga.out.task_submitted" "keeper:d.in.inbox";
      cable "dn-ab" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
      cable "dn-bc" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
      cable "dn-cd" "keeper:c.out.turn_closed" "keeper:d.in.inbox";
      cable "up-dc" "keeper:d.out.turn_closed" "keeper:c.in.inbox";
      cable "up-cb" "keeper:c.out.turn_closed" "keeper:b.in.inbox";
      cable "up-ba" "keeper:b.out.turn_closed" "keeper:a.in.inbox";
      cable "fi-a" "keeper:a.out.task_submitted" "keeper:na.in.inbox";
      cable "fi-b" "keeper:b.out.task_submitted" "keeper:na.in.inbox";
      cable "fi-c" "keeper:c.out.task_submitted" "keeper:na.in.inbox";
      cable "fi-d" "keeper:d.out.task_submitted" "keeper:na.in.inbox";
    ]
  in
  let layout = layout_ok ~ctx:"diamond-bidir" (BL.compute ~cables ()) in
  Alcotest.(check (list (list string)))
    "bidirectional peer spine stays in Bay 1"
    [
      [ "group:ga" ];
      [ "keeper:a"; "keeper:b"; "keeper:c"; "keeper:d" ];
      [ "keeper:na" ];
    ]
    (bay_module_strings layout);
  Alcotest.(check string)
    "upward vertical spine cable" "vert(bay=1,3->2,delta=-1)"
    (geometry_label (find_cable_geometry layout "up-dc"))

(* ------------------------------------------------------------------------- *)
(* 6. Skip-Edge Non-Collapse & Build-Review Feedback Loop                    *)
(* ------------------------------------------------------------------------- *)

let test_skip_edge_and_feedback_loop () =
  let skip_cables =
    [
      cable "s1" "group:ga.out.task_submitted" "keeper:b.in.inbox";
      cable "s2" "keeper:b.out.turn_closed" "keeper:na.in.inbox";
      cable "bypass" "group:ga.out.task_submitted" "keeper:na.in.inbox";
    ]
  in
  let skip_layout = layout_ok ~ctx:"skip-edge" (BL.compute ~cables:skip_cables ()) in
  Alcotest.(check (list (list string)))
    "skip edge stays 3 bays"
    [ [ "group:ga" ]; [ "keeper:b" ]; [ "keeper:na" ] ]
    (bay_module_strings skip_layout);
  Alcotest.(check string)
    "bypass cable has span 2" "fwd(0->2,span=2)"
    (geometry_label (find_cable_geometry skip_layout "bypass"));
  let loop_cables =
    [
      cable "enter" "domain:tasks.out.task_submitted"
        "group:builders.in.dispatch_one";
      cable "review" "group:builders.out.task_submitted"
        "group:reviewers.in.dispatch_one";
      cable "reject" "group:reviewers.out.verdict_rejected"
        "group:builders.in.route_owner";
    ]
  in
  let loop_layout = layout_ok ~ctx:"feedback-loop" (BL.compute ~cables:loop_cables ()) in
  Alcotest.(check (list (list string)))
    "feedback loop keeps builders before reviewers"
    [ [ "domain:tasks" ]; [ "group:builders" ]; [ "group:reviewers" ] ]
    (bay_module_strings loop_layout);
  Alcotest.(check string)
    "reject is Feedback_return" "fb(2->1,span=1)"
    (geometry_label (find_cable_geometry loop_layout "reject"))

(* ------------------------------------------------------------------------- *)
(* 7. [[bays]] TOML Round-Trip, Strict Rejection, & Hybrid Pinning           *)
(* ------------------------------------------------------------------------- *)

let test_bays_toml_and_hybrid_pinning () =
  let full_patch_toml =
    {|
[patch]
name = "다이아몬드 심의단"

[[bays]]
id = "intake"
title = "입구"
modules = ["group:ga"]

[[bays]]
id = "synthesis"
title = "종합"
modules = ["keeper:na"]
|}
  in
  let pins =
    layout_ok ~ctx:"parse patch toml"
      (bays_in full_patch_toml)
  in
  Alcotest.(check int) "parsed 2 pinned bays" 2 (List.length pins);
  let rendered = BL.render_bays_toml pins in
  let reparsed = layout_ok ~ctx:"roundtrip bays" (bays_in rendered) in
  Alcotest.(check (list string))
    "roundtrip ids"
    [ "intake"; "synthesis" ]
    (List.map (fun (b : BL.bay_pin) -> FC.slug_to_string b.id) reparsed);
  (* Strict rejection: unknown key & duplicate module pin *)
  (match
     bays_in
       {|
[[bays]]
id = "intake"
unknown_flag = true
modules = ["group:ga"]
|}
   with
  | Error (BL.Toml_error _) -> ()
  | Ok _ | Error _ -> Alcotest.fail "unknown key inside [[bays]] must fail");
  (match
     bays_in
       {|
[[bays]]
id = "b1"
modules = ["keeper:a"]

[[bays]]
id = "b2"
modules = ["keeper:a"]
|}
   with
  | Error (BL.Duplicate_module_pin { module_addr = "keeper:a"; _ }) -> ()
  | Ok _ | Error _ -> Alcotest.fail "duplicate module pin across bays must fail");
  (* Hybrid pinning: upstream unpinned board, midstream unpinned diamond cohort,
     downstream unpinned archivist interleaved around pinned intake & synthesis *)
  let cables =
    [
      cable "u0" "board:rfc.out.post_published" "group:ga.in.dispatch_one";
      cable "f1" "group:ga.out.task_submitted" "keeper:a.in.inbox";
      cable "f2" "group:ga.out.task_submitted" "keeper:b.in.inbox";
      cable "sp" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
      cable "j1" "keeper:a.out.task_submitted" "keeper:na.in.inbox";
      cable "j2" "keeper:b.out.task_submitted" "keeper:na.in.inbox";
      cable "d0" "keeper:na.out.turn_closed" "keeper:archivist.in.inbox";
    ]
  in
  let hybrid =
    layout_ok ~ctx:"hybrid" (BL.compute ~bays:pins ~cables ())
  in
  Alcotest.(check (list (list string)))
    "unpinned modules interleave before, between, and after pinned bays"
    [
      [ "board:rfc" ];
      [ "group:ga" ];
      [ "keeper:a"; "keeper:b" ];
      [ "keeper:na" ];
      [ "keeper:archivist" ];
    ]
    (bay_module_strings hybrid)

(* A created Task is heard where a submitted one is (the heard-at law gives
   both the creator or submitter and that Keeper's groups), so the grammar
   offers [out.task_created] on exactly the modules that offer
   [out.task_submitted]. *)
let test_task_created_is_offered_where_task_submitted_is () =
  let offers owner port = Result.is_ok (FC.validate_out_jack { FC.owner; port }) in
  let owners =
    [
      FC.Mod_keeper "k";
      FC.Mod_group (slug_exn "g");
      FC.Mod_goal FC.All_goals;
      FC.Mod_goal (FC.Specific_goal "g1");
      FC.Mod_tasks;
      FC.Mod_verifier;
      FC.Mod_panel (slug_exn "f");
      FC.Mod_board FC.All_boards;
      FC.Mod_board (FC.Sub_board (slug_exn "b"));
      FC.Mod_schedule "hourly";
      FC.Mod_addon { run_id = "r"; installation_id = "i" };
      FC.Mod_tool "t";


      FC.Mod_utility (slug_exn "u");
      FC.Mod_walk (slug_exn "w");
    ]
  in
  List.iter
    (fun owner ->
      Alcotest.(check bool)
        (FC.module_addr_to_string owner)
        (offers owner FC.Out_task_submitted)
        (offers owner FC.Out_task_created))
    owners;
  Alcotest.(check (list string))
    "offered on"
    [ "keeper:k"; "group:g"; "domain:tasks" ]
    (owners
    |> List.filter (fun owner -> offers owner FC.Out_task_created)
    |> List.map FC.module_addr_to_string)

(* ------------------------------------------------------------------------- *)
(* 8. Payload reference kinds and validate_cable_payload_refs               *)
(* ------------------------------------------------------------------------- *)

let test_schedule_targets () =
  let targets =
    [ "group:crew.in.broadcast"; "group:crew.in.dispatch_one";
      "group:crew.in.route_owner"; "group:crew.in.quorum:2";
      "addon:run1/player.in.refresh"; "addon:run1/player.in.act:play";
      "utility:gate.in.trigger"; "panel:show.in.deliberate" ]
  in
  let accepts source target =
    Result.is_ok (FC.validate_cable_payload_refs (out_exn source) (in_exn target))
  in
  List.iter (fun source ->
    List.iter (fun target ->
      Alcotest.(check bool) (source ^ " -> " ^ target) false (accepts source target))
      targets;
    List.iter (fun target ->
      Alcotest.(check bool) (source ^ " -> " ^ target) true (accepts source target))
      [ "keeper:dj.in.inbox"; "keeper:producer.in.inbox" ])
    [ "schedule:radio-clock.out.tick"; "schedule:radio-clock.out.all" ];
  List.iter (fun target ->
    Alcotest.(check bool) ("other .out.all -> " ^ target) true
      (accepts "domain:tasks.out.all" target)) targets

let test_payload_ref_kinds_and_cable_validation () =
  Alcotest.(check (list string)) "declared payload ref kinds"
    [
      "task"; "goal"; "verification"; "addon_output"; "board_post";
      "panel_run"; "schedule_occurrence"; "walk_result"; "check";
    ]
    (List.map FC.payload_ref_kind_to_string FC.all_payload_ref_kinds);
  List.iter
    (fun k ->
      let tag = FC.payload_ref_kind_to_string k in
      match FC.payload_ref_kind_of_string tag with
      | Some k' ->
          Alcotest.(check bool)
            ("payload_ref_kind roundtrip " ^ tag)
            true
            (FC.equal_payload_ref_kind k k')
      | None -> Alcotest.failf "failed to reparse payload_ref_kind '%s'" tag)
    FC.all_payload_ref_kinds;
  Alcotest.(check bool)
    "unknown payload_ref_kind rejected" true
    (Option.is_none (FC.payload_ref_kind_of_string "raw_prose"));
  Alcotest.(check (list string))
    "all_idle produces no refs" []
    (List.map FC.payload_ref_kind_to_string
       (FC.produced_ref_kinds FC.Out_group_all_idle));
  Alcotest.(check int)
    "turn_closed forwards the available ref kinds" (List.length FC.all_payload_ref_kinds)
    (List.length (FC.produced_ref_kinds FC.Out_turn_closed));
  Alcotest.(check int)
    "addon action_completed forwards the available ref kinds" (List.length FC.all_payload_ref_kinds)
    (List.length (FC.produced_ref_kinds (FC.Out_addon_action_completed "pub")));
  Alcotest.(check (list string))
    "task_submitted produces verification + task + goal"
    [ "verification"; "task"; "goal" ]
    (List.map FC.payload_ref_kind_to_string
       (FC.produced_ref_kinds FC.Out_task_submitted));
  Alcotest.(check (list string))
    "task_created produces task + goal like the other Task ports"
    [ "task"; "goal" ]
    (List.map FC.payload_ref_kind_to_string
       (FC.produced_ref_kinds FC.Out_task_created));
  Alcotest.(check (list string))
    "verdict_approved produces verification + task + goal"
    [ "verification"; "task"; "goal" ]
    (List.map FC.payload_ref_kind_to_string
       (FC.produced_ref_kinds FC.Out_verdict_approved));
  List.iter (fun name ->
    Alcotest.(check bool) ("unproduced ref refused: " ^ name) true
      (Option.is_none (FC.payload_ref_kind_of_string name)))
    [ "artifact"; "turn_receipt"; "connector_message"; "candle_event" ];
  Alcotest.(check (list string))
    "schedule tick produces its occurrence"
    [ "schedule_occurrence" ]
    (List.map FC.payload_ref_kind_to_string
       (FC.produced_ref_kinds FC.Out_schedule_tick));
  List.iter
    (fun (port, kinds) ->
      Alcotest.(check (list string))
        ("refs of " ^ FC.out_port_to_string port)
        kinds
        (List.map FC.payload_ref_kind_to_string (FC.produced_ref_kinds port)))
    [
      (FC.Out_walk_answered, [ "walk_result" ]);
      (FC.Out_walk_blocked, []);
      (FC.Out_walk_failed, []);
      (FC.Out_check_passed, [ "check"; "task"; "goal" ]);
      (FC.Out_check_failed, [ "check"; "task"; "goal" ]);
      (FC.Out_check_stopped, [ "check"; "task"; "goal" ]);
      (FC.Out_check_invalid, [ "check"; "task"; "goal" ]);
      (FC.Out_verdict_stopped, [ "verification"; "task"; "goal" ]);
    ];
  List.iter (fun raw ->
    match FC.parse_out_jack raw with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "unexpected out jack %s" raw)
    [ "keeper:alpha.out.artifact_published"; "group:triage.out.artifact_published";
      "schedule:hourly.out.completed"; "schedule:hourly.out.failed";
      "connector:slack.out.message_received";
      "domain:candle.out.payout_recorded"; "domain:artifacts.out.all" ];
  (* Pure pulse -> panel in.deliberate rejected *)
  (match
     FC.validate_cable_payload_refs
       (out_exn "group:x.out.all_idle")
       (in_exn "panel:joj.in.deliberate")
   with
  | Error (FC.Disjoint_payload_refs _) -> ()
  | Ok () -> Alcotest.fail "all_idle -> panel.in.deliberate must be rejected"
  | Error err ->
      Alcotest.failf "expected Disjoint_payload_refs, got %s"
        (FC.jack_error_to_string err));
  (* group idle & board post -> group route_owner rejected (no Task_ref) *)
  (match
     FC.validate_cable_payload_refs
       (out_exn "group:clock.out.all_idle")
       (in_exn "group:builders.in.route_owner")
   with
  | Error (FC.Disjoint_payload_refs _) -> ()
  | Ok () -> Alcotest.fail "group idle -> route_owner must be rejected"
  | Error err ->
      Alcotest.failf "expected Disjoint_payload_refs, got %s"
        (FC.jack_error_to_string err));
  (match
     FC.validate_cable_payload_refs
       (out_exn "board:rfc.out.post_published")
       (in_exn "group:builders.in.route_owner")
   with
  | Error (FC.Disjoint_payload_refs _) -> ()
  | Ok () -> Alcotest.fail "board post -> route_owner must be rejected"
  | Error err ->
      Alcotest.failf "expected Disjoint_payload_refs, got %s"
        (FC.jack_error_to_string err));
  (* board publication -> panel in.deliberate accepted *)
  (match
     FC.validate_cable_payload_refs
       (out_exn "board:rfc.out.post_published")
       (in_exn "panel:joj.in.deliberate")
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "post_published -> panel.in.deliberate should pass: %s"
        (FC.jack_error_to_string err));
  (* task_submitted -> group route_owner accepted *)
  (match
     FC.validate_cable_payload_refs
       (out_exn "domain:tasks.out.task_submitted")
       (in_exn "group:builders.in.route_owner")
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "task_submitted -> route_owner should pass: %s"
        (FC.jack_error_to_string err));
  (* verdict_rejected -> group route_owner accepted (produces Task_ref) *)
  (match
     FC.validate_cable_payload_refs
       (out_exn "group:reviewers.out.verdict_rejected")
       (in_exn "group:builders.in.route_owner")
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "verdict_rejected -> route_owner should pass: %s"
        (FC.jack_error_to_string err))

(* ------------------------------------------------------------------------- *)
(* 9. ?utilities jack validation                                             *)
(* ------------------------------------------------------------------------- *)

let test_utilities_validation () =
  let gate_id = slug_exn "gate-1" in
  let sw_id = slug_exn "router" in
  let utilities =
    [
      (gate_id, FC.Util_gate);
      (sw_id, FC.Util_switch [ "fast"; "slow" ]);
    ]
  in
  (match
     FC.validate_in_jack ~utilities (in_exn "utility:missing.in.trigger")
   with
  | Error [ FC.Undeclared_utility { utility_id = "missing" } ] -> ()
  | Ok () -> Alcotest.fail "undeclared utility must fail"
  | Error errs ->
      Alcotest.failf "expected Undeclared_utility, got %s"
        (String.concat "; " (List.map FC.jack_error_to_string errs)));
  (match
     FC.validate_out_jack ~utilities (out_exn "utility:router.out.branch:fast")
   with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "declared switch branch should pass: %s"
        (String.concat "; " (List.map FC.jack_error_to_string errs)));
  (match
     FC.validate_out_jack ~utilities (out_exn "utility:router.out.branch:nope")
   with
  | Error [ FC.Undeclared_switch_branch { utility_id = "router"; branch = "nope" } ]
    ->
      ()
  | Ok () -> Alcotest.fail "undeclared switch branch must fail"
  | Error errs ->
      Alcotest.failf "expected Undeclared_switch_branch, got %s"
        (String.concat "; " (List.map FC.jack_error_to_string errs)));
  (match
     FC.validate_out_jack ~utilities (out_exn "utility:router.out.fire")
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () -> Alcotest.fail "switch utility must reject out.fire"
  | Error errs ->
      Alcotest.failf "expected Incompatible_module_port, got %s"
        (String.concat "; " (List.map FC.jack_error_to_string errs)));
  (match
     FC.validate_out_jack ~utilities (out_exn "utility:gate-1.out.branch:fast")
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () -> Alcotest.fail "gate utility must reject out.branch"
  | Error errs ->
      Alcotest.failf "expected Incompatible_module_port, got %s"
        (String.concat "; " (List.map FC.jack_error_to_string errs)))

(* ------------------------------------------------------------------------- *)
(* 9b. walk:<id> jacks                                                       *)
(* ------------------------------------------------------------------------- *)

let jack_errors_to_string errs =
  String.concat "; " (List.map FC.jack_error_to_string errs)

let test_walk_jacks () =
  let imp = slug_exn "imp-guest" in
  let walks = [ imp ] in
  Alcotest.(check string)
    "walk address roundtrip" "walk:imp-guest"
    (FC.module_addr_to_string (addr_exn "walk:imp-guest"));
  List.iter
    (fun raw ->
      match FC.parse_module_addr raw with
      | Error _ -> ()
      | Ok a ->
          Alcotest.failf "expected walk address '%s' to be rejected, got %s"
            raw (FC.module_addr_to_string a))
    [ "walk:"; "walk:BadUpper"; "walk:bad--hyphen"; "walk:a/b" ];
  (* Each walk end parses, prints back and passes once declared. Only the
     answer carries a ref. *)
  List.iter
    (fun (raw, refs) ->
      let j = out_exn raw in
      Alcotest.(check string) ("out roundtrip " ^ raw) raw (FC.out_jack_to_string j);
      (match FC.validate_out_jack ~walks j with
      | Ok () -> ()
      | Error errs ->
          Alcotest.failf "declared walk out jack %s: %s" raw
            (jack_errors_to_string errs));
      Alcotest.(check (list string))
        ("the refs of " ^ raw)
        refs
        (List.map FC.payload_ref_kind_to_string
           (FC.produced_ref_kinds j.FC.port)))
    [
      ("walk:imp-guest.out.answered", [ "walk_result" ]);
      ("walk:imp-guest.out.blocked", []);
      ("walk:imp-guest.out.failed", []);
    ];
  let run = in_exn "walk:imp-guest.in.run" in
  Alcotest.(check string)
    "in roundtrip" "walk:imp-guest.in.run" (FC.in_jack_to_string run);
  (match FC.validate_in_jack ~walks run with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "declared walk in.run: %s" (jack_errors_to_string errs));
  (* A walk the patch does not declare resolves nowhere. *)
  (match FC.validate_in_jack run with
  | Error [ FC.Undeclared_walk { walk_id = "imp-guest" } ] -> ()
  | Ok () -> Alcotest.fail "undeclared walk in.run must fail"
  | Error errs ->
      Alcotest.failf "expected Undeclared_walk, got %s"
        (jack_errors_to_string errs));
  (match
     FC.validate_out_jack ~walks:[ slug_exn "other" ]
       (out_exn "walk:imp-guest.out.answered")
   with
  | Error [ FC.Undeclared_walk { walk_id = "imp-guest" } ] -> ()
  | Ok () -> Alcotest.fail "undeclared walk out.answered must fail"
  | Error errs ->
      Alcotest.failf "expected Undeclared_walk, got %s"
        (jack_errors_to_string errs));
  (* A walk port on any other module is refused. *)
  List.iter
    (fun raw ->
      match FC.parse_out_jack raw with
      | Error _ -> ()
      | Ok j ->
          Alcotest.failf "expected '%s' to fail, got %s" raw
            (FC.out_jack_to_string j))
    [ "panel:f.out.answered"; "keeper:k.out.answered"; "utility:u.out.blocked" ];
  List.iter
    (fun raw ->
      match FC.parse_in_jack raw with
      | Error _ -> ()
      | Ok j ->
          Alcotest.failf "expected '%s' to fail, got %s" raw
            (FC.in_jack_to_string j))
    [ "keeper:k.in.run"; "panel:f.in.run"; "addon:r/x.in.run" ];
  (match
     FC.validate_out_jack ~walks
       { FC.owner = FC.Mod_panel (slug_exn "f"); port = FC.Out_walk_answered }
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () | Error _ -> Alcotest.fail "panel must refuse out.answered");
  (match
     FC.validate_in_jack ~walks
       { FC.target = FC.Mod_keeper "k"; port = FC.In_walk_run }
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () | Error _ -> Alcotest.fail "keeper must refuse in.run");
  (* Any other port on a walk is refused, declared or not. *)
  List.iter
    (fun raw ->
      match FC.parse_out_jack raw with
      | Error _ -> ()
      | Ok j ->
          Alcotest.failf "expected '%s' to fail, got %s" raw
            (FC.out_jack_to_string j))
    [ "walk:imp-guest.out.all"; "walk:imp-guest.out.turn_closed";
      "walk:imp-guest.out.fire" ];
  List.iter
    (fun raw ->
      match FC.parse_in_jack raw with
      | Error _ -> ()
      | Ok j ->
          Alcotest.failf "expected '%s' to fail, got %s" raw
            (FC.in_jack_to_string j))
    [ "walk:imp-guest.in.inbox"; "walk:imp-guest.in.trigger" ];
  (match
     FC.validate_out_jack ~walks
       { FC.owner = FC.Mod_walk imp; port = FC.Out_turn_closed }
   with
  | Error [ FC.Incompatible_module_port _ ] -> ()
  | Ok () | Error _ -> Alcotest.fail "walk must refuse out.turn_closed");
  (match
     FC.validate_in_jack { FC.target = FC.Mod_walk imp; port = FC.In_keeper_inbox }
   with
  | Error [ FC.Incompatible_module_port _; FC.Undeclared_walk { walk_id = "imp-guest" } ]
    ->
      ()
  | Ok () | Error _ ->
      Alcotest.fail "undeclared walk with in.inbox must report both errors");
  (* Running a walk acts on the event, so it takes an operator patch and a
     pointer to read. *)
  Alcotest.(check bool)
    "in.run requires operator authority" true
    (FC.requires_operator_authority_in_port FC.In_walk_run);
  Alcotest.(check (pair bool bool))
    "both ends of a tool cable require operator authority" (true, true)
    ( FC.requires_operator_authority_out_port (FC.Out_tool_input { judge = None }),
      FC.requires_operator_authority_in_port FC.In_tool_run );
  (match
     FC.validate_cable_payload_refs (out_exn "keeper:k.out.turn_closed") run
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "turn_closed -> walk in.run: %s" (FC.jack_error_to_string err));
  (match FC.validate_cable_payload_refs (out_exn "group:g.out.all_idle") run with
  | Error (FC.Disjoint_payload_refs _) -> ()
  | Ok () | Error _ -> Alcotest.fail "all_idle -> walk in.run must be refused");
  (* A guest message carries no pointer: the guest inbox gives the walk the
     conversation. *)
  (match
     FC.validate_cable_payload_refs (out_exn "keeper:k.out.connector_message") run
   with
  | Ok () -> ()
  | Error err ->
      Alcotest.failf "connector_message -> walk in.run: %s" (FC.jack_error_to_string err));
  (* A guest path is for the Keeper's owner to wire as well. *)
  List.iter
    (fun port ->
      match FC.port_authority port with
      | FC.Vouching_patch -> ()
      | FC.Any_patch | FC.Operator_patch ->
          Alcotest.failf "in.%s must take a patch that vouches for the Keeper"
            (FC.in_port_to_string port))
    [ FC.In_connector_turn; FC.In_connector_reply ];
  (* A walk runs no Keeper turn the patch can see, so a cycle through walks
     alone fires with no turn in between. *)
  let w1 = FC.Mod_walk (slug_exn "w1") in
  let w2 = FC.Mod_walk (slug_exn "w2") in
  (match
     FC.validate_turnless_cycles
       [ { patch_id = "p1"; edges = [ (w1, w2); (w2, w1) ] } ]
   with
  | Error [ FC.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string)) "walk cycle names its patch" [ "p1" ]
        patch_ids;
      Alcotest.(check (list string))
        "walk cycle witness"
        [ "walk:w1"; "walk:w2"; "walk:w1" ]
        path
  | Ok () | Error _ -> Alcotest.fail "expected walk Turnless_async_cycle");
  (* The same walk id in two patches names two walks. *)
  match
    FC.validate_turnless_cycles
      [
        { patch_id = "p1"; edges = [ (w1, w2) ] };
        { patch_id = "p2"; edges = [ (w2, w1) ] };
      ]
  with
  | Ok () -> ()
  | Error errs ->
      Alcotest.failf "walks in different patches are isolated: %s"
        (String.concat "; " (List.map FC.cycle_error_to_string errs))

(* ------------------------------------------------------------------------- *)
(* 10. Boundary layouts, blank title round-trip, & [patch].mounted TOML      *)
(* ------------------------------------------------------------------------- *)

let test_layout_boundaries_and_mounted_toml () =
  (* Empty compute *)
  let empty = layout_ok ~ctx:"empty" (BL.compute ~cables:[] ()) in
  Alcotest.(check int) "empty bays" 0 (List.length empty.bays);
  Alcotest.(check int) "empty placements" 0 (List.length empty.placements);
  Alcotest.(check int) "empty cables" 0 (List.length empty.cables);
  (* Duplicate_bay_id *)
  (match
     BL.compute
       ~bays:
         [
           { id = slug_exn "b1"; title = "One"; modules = [ addr_exn "keeper:a" ] };
           { id = slug_exn "b1"; title = "Two"; modules = [ addr_exn "keeper:b" ] };
         ]
       ~cables:[] ()
   with
  | Error (BL.Duplicate_bay_id "b1") -> ()
  | Ok _ -> Alcotest.fail "Duplicate_bay_id must fail"
  | Error err ->
      Alcotest.failf "expected Duplicate_bay_id, got %s"
        (BL.layout_error_to_string err));
  (* Empty_bay_modules *)
  (match
     BL.compute
       ~bays:[ { id = slug_exn "empty"; title = "Empty"; modules = [] } ]
       ~cables:[] ()
   with
  | Error (BL.Empty_bay_modules "empty") -> ()
  | Ok _ -> Alcotest.fail "Empty_bay_modules must fail"
  | Error err ->
      Alcotest.failf "expected Empty_bay_modules, got %s"
        (BL.layout_error_to_string err));
  (* Duplicate_cable_id *)
  (match
     BL.compute
       ~cables:
         [
           cable "dup" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
           cable "dup" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
         ]
       ()
   with
  | Error (BL.Duplicate_cable_id "dup") -> ()
  | Ok _ -> Alcotest.fail "Duplicate_cable_id must fail"
  | Error err ->
      Alcotest.failf "expected Duplicate_cable_id, got %s"
        (BL.layout_error_to_string err));
  (* Empty_cable_id *)
  (match
     BL.compute
       ~cables:[ cable "   " "keeper:a.out.turn_closed" "keeper:b.in.inbox" ]
       ()
   with
  | Error BL.Empty_cable_id -> ()
  | Ok _ -> Alcotest.fail "Empty_cable_id must fail"
  | Error err ->
      Alcotest.failf "expected Empty_cable_id, got %s"
        (BL.layout_error_to_string err));
  (* Self-loop cable -> Intra_bay_vertical with slot_delta = 0 *)
  let self_layout =
    layout_ok ~ctx:"self-loop"
      (BL.compute
         ~cables:[ cable "self" "keeper:a.out.turn_closed" "keeper:a.in.inbox" ]
         ())
  in
  Alcotest.(check string)
    "self-loop geometry" "vert(bay=0,0->0,delta=0)"
    (geometry_label (find_cable_geometry self_layout "self"));
  (* Lossless blank-title normalization in render_bays_toml & compute *)
  let blank_pin : BL.bay_pin =
    { id = slug_exn "intake"; title = "   "; modules = [ addr_exn "keeper:a" ] }
  in
  let blank_rendered = BL.render_bays_toml [ blank_pin ] in
  let blank_reparsed =
    layout_ok ~ctx:"blank title reparse" (bays_in blank_rendered)
  in
  (match blank_reparsed with
  | [ b ] ->
      Alcotest.(check string) "normalized reparsed title" "intake" b.title
  | [] | _ :: _ :: _ -> Alcotest.fail "expected single reparsed bay");
  Alcotest.(check string)
    "render_bays_toml idempotent on blank title" blank_rendered
    (BL.render_bays_toml blank_reparsed);
  let blank_layout =
    layout_ok ~ctx:"blank title compute"
      (BL.compute ~bays:[ blank_pin ] ~cables:[] ())
  in
  (match blank_layout.bays with
  | [ b ] -> Alcotest.(check string) "normalized stage_bay title" "intake" b.title
  | [] | _ :: _ :: _ -> Alcotest.fail "expected single computed bay");
  (* [patch].mounted TOML round-trip & strict rejections *)
  let mounted_addrs =
    [ addr_exn "tool:hourly"; addr_exn "goal:g-42"; addr_exn "panel:joj" ]
  in
  let reparsed_m =
    layout_ok ~ctx:"mounted addresses"
      (mounted_in
         {|
[patch]
mounted = ["tool:hourly", "goal:g-42", "panel:joj"]
|})
  in
  Alcotest.(check (list string))
    "mounted addresses"
    (List.map FC.module_addr_to_string mounted_addrs)
    (List.map FC.module_addr_to_string reparsed_m);
  let full_m =
    layout_ok ~ctx:"mounted in full patch toml"
      (mounted_in
         {|
[patch]
name = "demo"
description = "mounted card test"
enabled = true
operator_authority = false
mounted = ["tool:hourly", "board:rfc"]

[[bays]]
id = "intake"
modules = ["keeper:a"]
|})
  in
  Alcotest.(check (list string))
    "mounted parsed alongside standard keys"
    [ "tool:hourly"; "board:rfc" ]
    (List.map FC.module_addr_to_string full_m);
  let empty_m =
    layout_ok ~ctx:"empty mounted" (mounted_in "[patch]\nmounted = []\n")
  in
  Alcotest.(check int) "empty mounted list" 0 (List.length empty_m);
  (match
     mounted_in
       {|
[patch]
mounted = ["keeper:a", "keeper:a"]
|}
   with
  | Error (BL.Toml_error _) -> ()
  | Ok _ -> Alcotest.fail "duplicate [patch].mounted must fail"
  | Error err ->
      Alcotest.failf "expected Toml_error on duplicate mounted, got %s"
        (BL.layout_error_to_string err));
  (match
     mounted_in
       {|
[patch]
mounted = ["unknown:foo"]
|}
   with
  | Error (BL.Toml_error _) -> ()
  | Ok _ -> Alcotest.fail "invalid address in [patch].mounted must fail"
  | Error err ->
      Alcotest.failf "expected Toml_error on invalid mounted addr, got %s"
        (BL.layout_error_to_string err));
  (match
     mounted_in
       {|
[patch]
mounted = "keeper:a"
|}
   with
  | Error (BL.Toml_error _) -> ()
  | Ok _ -> Alcotest.fail "non-array [patch].mounted must fail"
  | Error err ->
      Alcotest.failf "expected Toml_error on non-array mounted, got %s"
        (BL.layout_error_to_string err))

let () =
  Alcotest.run "patchbay_stage"
    [
      ( "first_class",
        [
          Alcotest.test_case "module and jack roundtrip" `Quick
            test_first_class_roundtrip;
          Alcotest.test_case "distinct schedule IDs in tick cables" `Quick
            test_schedule_addresses;
          Alcotest.test_case "every Add-on id has an address of its own" `Quick
            test_addon_addresses;
          Alcotest.test_case "schedule outputs require a direct Keeper inbox" `Quick
            test_schedule_targets;
          Alcotest.test_case "strict rejection & operator authority" `Quick
            test_strict_rejection_and_authority;
          Alcotest.test_case "Tarjan SCC turnless-cycle guard" `Quick
            test_turnless_cycles;
          Alcotest.test_case "payload ref kinds and cable validation" `Quick
            test_payload_ref_kinds_and_cable_validation;
          Alcotest.test_case "task_created is offered where task_submitted is"
            `Quick test_task_created_is_offered_where_task_submitted_is;
          Alcotest.test_case "?utilities jack validation" `Quick
            test_utilities_validation;
          Alcotest.test_case "walk:<id> jacks" `Quick test_walk_jacks;
        ] );
      ( "bay_layout",
        [
          Alcotest.test_case "serial 5-stage chain (-a-b-c-d-e-)" `Quick
            test_serial_five_stage_chain;
          Alcotest.test_case "diamond fan-out + vertical spine + fan-in" `Quick
            test_diamond_with_vertical_spine;
          Alcotest.test_case "diamond bidirectional peer cyclic spine" `Quick
            test_diamond_bidirectional_peer_spine;
          Alcotest.test_case "skip-edge non-collapse & feedback loop" `Quick
            test_skip_edge_and_feedback_loop;
          Alcotest.test_case "[[bays]] TOML round-trip & hybrid pinning" `Quick
            test_bays_toml_and_hybrid_pinning;
          Alcotest.test_case
            "boundary errors, blank title, & [patch].mounted TOML" `Quick
            test_layout_boundaries_and_mounted_toml;
        ] );
    ]
