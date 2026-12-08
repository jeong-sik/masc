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
(* 1. All 14 First-Class Module kinds round-trip, strict rejection, auth     *)
(* ------------------------------------------------------------------------- *)

let test_first_class_roundtrip () =
  let samples =
    [
      "keeper:alpha";
      "group:reviewers";
      "goal:goal-42";
      "domain:goals";
      "domain:tasks";
      "domain:verifier";
      "fusion:joj-panel";
      "board:rfc";
      "domain:board";
      "schedule:nightly-audit";
      "connector:slack";
      "connector:discord";
      "connector:broadcast";
      "addon:run1/ego";
      "tool:masc_transition";
      "domain:artifacts";
      "domain:candle";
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
      "domain:goals.out.criterion_reviewed";
      "domain:tasks.out.task_claimed";
      "domain:verifier.out.verdict_approved";
      "fusion:joj-panel.out.settled";
      "board:rfc.out.post_published";
      "domain:board.out.comment_published";
      "schedule:nightly-audit.out.tick";
      "schedule:nightly-audit.out.completed";
      "schedule:nightly-audit.out.failed";
      "connector:slack.out.mention_received";
      "connector:discord.out.message_received";
      "addon:run1/ego.out.snapshot";
      "addon:run1/ego.out.action_completed:publish";
      "tool:masc_transition.out.succeeded";
      "tool:masc_transition.out.failed";
      "domain:artifacts.out.artifact_published";
      "domain:candle.out.payout_recorded";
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
      "group:reviewers.in.dispatch_one";
      "group:reviewers.in.route_owner";
      "group:reviewers.in.broadcast";
      "group:reviewers.in.quorum:3";
      "fusion:joj-panel.in.deliberate";
      "addon:run1/ego.in.refresh";
      "addon:run1/ego.in.act:publish";
      "utility:join-4.in.slot:a";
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
      "keeper:has.dot";
      "group:BadUpper";
      "group:bad--hyphen";
      "domain:unknown";
      "connector:telegram";
      "addon:missing-slash";
      "addon:r/a/extra";
      "board:NoCaps";
      "schedule:   ";
      "fusion:";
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
  (* Operator authority predicates *)
  Alcotest.(check bool)
    "in.act requires operator authority" true
    (FC.requires_operator_authority_in_port (FC.In_addon_act "publish"));
  Alcotest.(check bool)
    "fusion in.deliberate requires operator authority" true
    (FC.requires_operator_authority_in_port FC.In_fusion_deliberate);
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
  let fusion_a = FC.Mod_fusion (slug_exn "joj") in
  let reviewers = FC.Mod_group (slug_exn "reviewers") in
  let keeper_a = FC.Mod_keeper "a" in
  let keeper_b = FC.Mod_keeper "b" in
  (* Pure utility combinational cycle rejected *)
  (match
     FC.validate_turnless_cycles
       [ { patch_id = "p1"; edges = [ (u1, u2); (u2, u1) ] } ]
   with
  | Error [ FC.Combinational_utility_cycle path ] ->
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
  (* Single-patch addon <-> fusion cycle rejected *)
  (match
     FC.validate_turnless_cycles
       [ { patch_id = "p1"; edges = [ (addon_x, fusion_a); (fusion_a, addon_x) ] } ]
   with
  | Error [ FC.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string)) "single patch id" [ "p1" ] patch_ids;
      Alcotest.(check (list string))
        "addon-fusion witness"
        [ "addon:r/x"; "fusion:joj"; "addon:r/x" ]
        path
  | Ok () | Error _ -> Alcotest.fail "expected single-patch Turnless_async_cycle");
  (* Cross-patch fusion -> addon / addon -> fusion rejected *)
  (match
     FC.validate_turnless_cycles
       [
         { patch_id = "p1"; edges = [ (fusion_a, addon_x) ] };
         { patch_id = "p2"; edges = [ (addon_x, fusion_a) ] };
       ]
   with
  | Error [ FC.Turnless_async_cycle { patch_ids; path } ] ->
      Alcotest.(check (list string))
        "cross patch ids" [ "p1"; "p2" ] patch_ids;
      Alcotest.(check (list string))
        "cross-patch witness"
        [ "addon:r/x"; "fusion:joj"; "addon:r/x" ]
        path
  | Ok () | Error _ -> Alcotest.fail "expected cross-patch Turnless_async_cycle");
  (* Cycles broken by Keeper or Group turn boundary are allowed *)
  (match
     FC.validate_turnless_cycles
       [
         {
           patch_id = "p1";
           edges =
             [
               (fusion_a, reviewers);
               (reviewers, fusion_a);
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
  (* Mixed 1st-class chain: schedule -> addon -> group -> fusion -> keeper *)
  let mixed_cables =
    [
      cable "m1" "schedule:hourly.out.tick" "addon:r/collector.in.refresh";
      cable "m2" "addon:r/collector.out.items" "group:builders.in.dispatch_one";
      cable "m3" "group:builders.out.artifact_published"
        "fusion:judge.in.deliberate";
      cable "m4" "fusion:judge.out.settled" "keeper:archivist.in.inbox";
    ]
  in
  let mixed = layout_ok ~ctx:"serial-mixed" (BL.compute ~cables:mixed_cables ()) in
  Alcotest.(check (list (list string)))
    "5 horizontal mixed first-class bays"
    [
      [ "schedule:hourly" ];
      [ "addon:r/collector" ];
      [ "group:builders" ];
      [ "fusion:judge" ];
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
      cable "fi-a" "keeper:a.out.artifact_published" "keeper:na.in.inbox";
      cable "fi-b" "keeper:b.out.artifact_published" "keeper:na.in.inbox";
      cable "fi-c" "keeper:c.out.artifact_published" "keeper:na.in.inbox";
      cable "fi-d" "keeper:d.out.artifact_published" "keeper:na.in.inbox";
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
    [ "fi-a"; "fi-b"; "fi-c"; "fi-d" ];
  (* Variant feeding utility:join-4 barrier before keeper:na *)
  let join_cables =
    [
      cable "j-fo-a" "group:ga.out.task_submitted" "keeper:a.in.inbox";
      cable "j-fo-b" "group:ga.out.task_submitted" "keeper:b.in.inbox";
      cable "j-fo-c" "group:ga.out.task_submitted" "keeper:c.in.inbox";
      cable "j-fo-d" "group:ga.out.task_submitted" "keeper:d.in.inbox";
      cable "j-sp-ab" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
      cable "j-sp-bc" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
      cable "j-sp-cd" "keeper:c.out.turn_closed" "keeper:d.in.inbox";
      cable "j-fi-a" "keeper:a.out.artifact_published" "utility:join-4.in.slot:a";
      cable "j-fi-b" "keeper:b.out.artifact_published" "utility:join-4.in.slot:b";
      cable "j-fi-c" "keeper:c.out.artifact_published" "utility:join-4.in.slot:c";
      cable "j-fi-d" "keeper:d.out.artifact_published" "utility:join-4.in.slot:d";
      cable "j-fire" "utility:join-4.out.fire" "keeper:na.in.inbox";
    ]
  in
  let join_layout = layout_ok ~ctx:"diamond-join" (BL.compute ~cables:join_cables ()) in
  Alcotest.(check (list (list string)))
    "4 bays through join barrier"
    [
      [ "group:ga" ];
      [ "keeper:a"; "keeper:b"; "keeper:c"; "keeper:d" ];
      [ "utility:join-4" ];
      [ "keeper:na" ];
    ]
    (bay_module_strings join_layout)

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
      cable "fi-a" "keeper:a.out.artifact_published" "keeper:na.in.inbox";
      cable "fi-b" "keeper:b.out.artifact_published" "keeper:na.in.inbox";
      cable "fi-c" "keeper:c.out.artifact_published" "keeper:na.in.inbox";
      cable "fi-d" "keeper:d.out.artifact_published" "keeper:na.in.inbox";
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
      (BL.parse_bays_from_patch_toml full_patch_toml)
  in
  Alcotest.(check int) "parsed 2 pinned bays" 2 (List.length pins);
  let rendered = BL.render_bays_toml pins in
  let reparsed = layout_ok ~ctx:"roundtrip bays" (BL.parse_bays_toml rendered) in
  Alcotest.(check (list string))
    "roundtrip ids"
    [ "intake"; "synthesis" ]
    (List.map (fun (b : BL.bay_pin) -> FC.slug_to_string b.id) reparsed);
  (* Strict rejection: unknown key & duplicate module pin *)
  (match
     BL.parse_bays_toml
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
     BL.parse_bays_toml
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
      cable "j1" "keeper:a.out.artifact_published" "keeper:na.in.inbox";
      cable "j2" "keeper:b.out.artifact_published" "keeper:na.in.inbox";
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
    (bay_module_strings hybrid);
  let json = BL.layout_to_yojson hybrid in
  match json with
  | `Assoc fields ->
      Alcotest.(check bool) "json has bays" true (List.mem_assoc "bays" fields);
      Alcotest.(check bool)
        "json has placements" true
        (List.mem_assoc "placements" fields);
      Alcotest.(check bool)
        "json has cables" true
        (List.mem_assoc "cables" fields)
  | _ -> Alcotest.fail "expected JSON object from layout_to_yojson"

let () =
  Alcotest.run "patchbay_stage"
    [
      ( "first_class",
        [
          Alcotest.test_case "14-kind module & jack roundtrip" `Quick
            test_first_class_roundtrip;
          Alcotest.test_case "strict rejection & operator authority" `Quick
            test_strict_rejection_and_authority;
          Alcotest.test_case "Tarjan SCC turnless-cycle guard" `Quick
            test_turnless_cycles;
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
        ] );
    ]
