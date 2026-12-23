module FC = Patchbay_first_class
module BL = Patchbay_bay_layout
module Patchbay_drop_board = Patchbay_drop_board
module Patchbay_drop_intake = Patchbay_drop_intake
module Patchbay_drop_target = Patchbay_drop_target
module Patchbay_sticky_dock = Patchbay_sticky_dock

let ok_str ~ctx = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" ctx msg

let slug_exn s = ok_str ~ctx:("slug:" ^ s) (FC.validate_slug s)
let out_exn s = ok_str ~ctx:("out:" ^ s) (FC.parse_out_jack s)
let in_exn s = ok_str ~ctx:("in:" ^ s) (FC.parse_in_jack s)

let cable id from_s to_s : BL.cable_edge =
  { BL.id; BL.from_jack = out_exn from_s; BL.to_jack = in_exn to_s }

let empty_ctx ?(is_admin = true) ?(operator_authority = false)
    ?(utilities = []) ?(walks = []) ?(mounted = []) ?(bays = []) ?(cables = [])
    ?(peer_patches = []) ?(addon_catalog = []) () : Patchbay_drop_board.patch_context =
  {
    Patchbay_drop_board.patch_id = "main-patch";
    is_admin;
    operator_authority;
    utilities;
    walks;
    mounted;
    bays;
    cables;
    peer_patches;
    addon_catalog;
    known_keepers = [ "a"; "b"; "c"; "d"; "e" ];
    known_groups = [ slug_exn "builders"; slug_exn "reviewers" ];
    known_goals = [ "goal-42" ];
    known_fusions = [ slug_exn "joj" ];
    known_sub_boards = [ slug_exn "rfc" ];
    known_schedules = [ "daily-radio" ];
    known_tools = [ "masc_transition" ];
  }

let bay_strings (layout : BL.rack_layout) =
  List.map
    (fun (b : BL.stage_bay) -> List.map FC.module_addr_to_string b.BL.modules)
    layout.BL.bays

let question_ids (qs : Patchbay_drop_intake.intake_question list) =
  List.map (fun (q : Patchbay_drop_intake.intake_question) -> q.Patchbay_drop_intake.field_id) qs

let default_thresholds : Patchbay_drop_board.snap_thresholds =
  ok_str ~ctx:"default_thresholds"
    (Patchbay_drop_board.validate_thresholds ~acquire_radius:24.0 ~release_radius:36.0
       ~switch_margin:6.0)

(* ------------------------------------------------------------------------- *)
(* 1. Schmitt-trigger hysteresis & incompatible target refusal               *)
(* ------------------------------------------------------------------------- *)

let test_hysteresis_and_refusals () =
  (match
     Patchbay_drop_board.validate_thresholds ~acquire_radius:24.0 ~release_radius:36.0
       ~switch_margin:6.0
   with
  | Ok _ -> ()
  | Error e -> Alcotest.fail e);
  (match
     Patchbay_drop_board.validate_thresholds ~acquire_radius:40.0 ~release_radius:20.0
       ~switch_margin:4.0
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "release < acquire must be rejected");
  (match
     Patchbay_drop_board.validate_thresholds ~acquire_radius:24.0 ~release_radius:36.0
       ~switch_margin:0.0
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "switch_margin <= 0 must be rejected");
  (match
     Patchbay_drop_board.validate_thresholds ~acquire_radius:24.0 ~release_radius:36.0
       ~switch_margin:40.0
   with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "switch_margin > release_radius must be rejected");
  let ctx =
    empty_ctx
      ~cables:
        [ cable "a-to-b" "addon:r/a.out.obs" "addon:r/b.in.refresh" ]
      ()
  in
  let target_b = Patchbay_drop_board.Snap_in_jack (in_exn "keeper:b.in.inbox") in
  let target_c = Patchbay_drop_board.Snap_in_jack (in_exn "keeper:c.in.inbox") in
  let cands =
    [
      { Patchbay_drop_board.target = target_b; anchor = { x = 100.0; y = 100.0 } };
      { Patchbay_drop_board.target = target_c; anchor = { x = 150.0; y = 100.0 } };
    ]
  in
  let subject = Patchbay_drop_board.Drag_cable_from_jack (out_exn "keeper:a.out.turn_closed") in
  (* Outside acquire radius -> free *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:None ~pointer:{ x = 60.0; y = 100.0 } ~candidates:cands
   with
  | Patchbay_drop_board.Snap_free -> ()
  | Patchbay_drop_board.Snap_latched _ | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected Snap_free outside acquire_radius");
  (* Inside acquire radius (dist = 20 <= 24) -> latched onto target_b *)
  let latched_b =
    match
      Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
        ~current_latch:None ~pointer:{ x = 80.0; y = 100.0 } ~candidates:cands
    with
    | Patchbay_drop_board.Snap_latched l ->
        Alcotest.(check bool)
          "latched target_b" true
          (Patchbay_drop_board.equal_snap_target l.target target_b);
        l
    | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
        Alcotest.fail "expected Snap_latched on target_b"
  in
  (* Inside hysteresis band (dist = 30, between 24 and 36) -> STILL holds target_b *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:(Some latched_b) ~pointer:{ x = 70.0; y = 100.0 }
       ~candidates:cands
   with
  | Patchbay_drop_board.Snap_latched l ->
      Alcotest.(check bool)
        "holds target_b in hysteresis band" true
        (Patchbay_drop_board.equal_snap_target l.target target_b)
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected hysteresis hold at dist 30");
  (* Closer compatible challenger enters acquire_radius (dist_c = 18 <= 24 < dist_b = 32) *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:(Some latched_b) ~pointer:{ x = 132.0; y = 100.0 }
       ~candidates:cands
   with
  | Patchbay_drop_board.Snap_latched l ->
      Alcotest.(check bool)
        "switches to strictly closer target_c" true
        (Patchbay_drop_board.equal_snap_target l.target target_c)
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected switch to target_c");
  (* Beyond release_radius (dist = 40 > 36) -> releases *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:(Some latched_b) ~pointer:{ x = 60.0; y = 100.0 }
       ~candidates:cands
   with
  | Patchbay_drop_board.Snap_free -> ()
  | Patchbay_drop_board.Snap_latched _ | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected release beyond release_radius");
  (* Output-only target refused with Snap_near_refused *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:None ~pointer:{ x = 10.0; y = 10.0 }
       ~candidates:
         [
           {
             Patchbay_drop_board.target = Patchbay_drop_board.Snap_in_card (FC.Mod_tool "masc_transition");
             anchor = { x = 10.0; y = 10.0 };
           };
         ]
   with
  | Patchbay_drop_board.Snap_near_refused { reason = Patchbay_drop_board.Refuse_output_only_target _; _ } -> ()
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_latched _ | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected Refuse_output_only_target on Mod_tool");
  (* Output-only module cannot splice onto a cable *)
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx
       ~subject:(Patchbay_drop_board.Drag_module_bound (FC.Mod_tool "hourly"))
       (Patchbay_drop_board.Snap_cable_splice { cable_id = "a-to-b" })
   with
  | Error (Patchbay_drop_board.Refuse_output_only_target _) -> ()
  | Ok () | Error _ -> Alcotest.fail "output-only tool must not splice onto cable");
  (* Turnless addon cycle refused at snap time *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds
       ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "addon:r/b.out.obs"))
       ~current_latch:None ~pointer:{ x = 0.0; y = 0.0 }
       ~candidates:
         [
           {
             Patchbay_drop_board.target = Patchbay_drop_board.Snap_in_jack (in_exn "addon:r/a.in.refresh");
             anchor = { x = 0.0; y = 0.0 };
           };
         ]
   with
  | Patchbay_drop_board.Snap_near_refused { reason = Patchbay_drop_board.Refuse_turnless_cycle _; _ } -> ()
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_latched _ | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected Refuse_turnless_cycle on addon:r/b -> addon:r/a");
  (* Midpoint round-trip jitter hysteresis between adjacent targets (x=100 & x=130) *)
  let adj_cands =
    [
      { Patchbay_drop_board.target = target_b; anchor = { x = 100.0; y = 100.0 } };
      { Patchbay_drop_board.target = target_c; anchor = { x = 130.0; y = 100.0 } };
    ]
  in
  let latch_adj_b =
    match
      Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
        ~current_latch:None ~pointer:{ x = 102.0; y = 100.0 }
        ~candidates:adj_cands
    with
    | Patchbay_drop_board.Snap_latched l -> l
    | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
        Alcotest.fail "expected initial latch on adjacent target_b"
  in
  (* Jitter across midpoint 114.9 <-> 115.1 (margin 0.2 < 6.0) stays on target_b *)
  let latch_after_jitter_b =
    match
      Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
        ~current_latch:(Some latch_adj_b) ~pointer:{ x = 115.1; y = 100.0 }
        ~candidates:adj_cands
    with
    | Patchbay_drop_board.Snap_latched l ->
        Alcotest.(check bool)
          "holds target_b across 115.1 jitter" true
          (Patchbay_drop_board.equal_snap_target l.target target_b);
        l
    | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
        Alcotest.fail "expected target_b latch held at x=115.1"
  in
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:(Some latch_after_jitter_b)
       ~pointer:{ x = 114.9; y = 100.0 } ~candidates:adj_cands
   with
  | Patchbay_drop_board.Snap_latched l ->
      Alcotest.(check bool)
        "still holds target_b at 114.9" true
        (Patchbay_drop_board.equal_snap_target l.target target_b)
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected target_b latch held at x=114.9");
  (* Decisive move to x=119.0 (dist_c=11, dist_b=19, delta=8 >= 6) switches to target_c *)
  let latch_adj_c =
    match
      Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
        ~current_latch:(Some latch_after_jitter_b)
        ~pointer:{ x = 119.0; y = 100.0 } ~candidates:adj_cands
    with
    | Patchbay_drop_board.Snap_latched l ->
        Alcotest.(check bool)
          "switches to target_c once switch_margin cleared" true
          (Patchbay_drop_board.equal_snap_target l.target target_c);
        l
    | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
        Alcotest.fail "expected switch to target_c at x=119.0"
  in
  (* Jitter back across midpoint to 114.9 holds target_c *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:(Some latch_adj_c) ~pointer:{ x = 114.9; y = 100.0 }
       ~candidates:adj_cands
   with
  | Patchbay_drop_board.Snap_latched l ->
      Alcotest.(check bool)
        "holds target_c across 114.9 jitter" true
        (Patchbay_drop_board.equal_snap_target l.target target_c)
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected target_c latch held at x=114.9");
  (* Decisive move back to x=111.0 (dist_b=11, dist_c=19, delta=8 >= 6) switches back to target_b *)
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds ~subject
       ~current_latch:(Some latch_adj_c) ~pointer:{ x = 111.0; y = 100.0 }
       ~candidates:adj_cands
   with
  | Patchbay_drop_board.Snap_latched l ->
      Alcotest.(check bool)
        "switches back to target_b at x=111.0" true
        (Patchbay_drop_board.equal_snap_target l.target target_b)
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail "expected switch back to target_b at x=111.0");
  (* Card-drag duplicate cable pre-snap refusals (P3-1) *)
  let dup_ctx =
    empty_ctx ~utilities:[ { Patchbay_drop_board.id = slug_exn "counting"; kind = FC.Util_gate; gate_expr = Some "true" } ]
      ~cables:
        [
          cable "art-b" "utility:counting.out.fire"
            "keeper:b.in.inbox";
        ]
      ()
  in
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:dup_ctx
       ~subject:
         (Patchbay_drop_board.Drag_cable_from_jack
            (out_exn "utility:counting.out.fire"))
       (Patchbay_drop_board.Snap_in_card (FC.Mod_keeper "b"))
   with
  | Error (Patchbay_drop_board.Refuse_duplicate_cable _) -> ()
  | Ok () -> Alcotest.fail "jack -> keeper card duplicate must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_duplicate_cable, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r));
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:dup_ctx
       ~subject:(Patchbay_drop_board.Drag_cable_from_card (FC.Mod_utility (slug_exn "counting")))
       (Patchbay_drop_board.Snap_in_jack (in_exn "keeper:b.in.inbox"))
   with
  | Error (Patchbay_drop_board.Refuse_duplicate_cable _) -> ()
  | Ok () -> Alcotest.fail "card -> jack duplicate must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_duplicate_cable, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r));
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:dup_ctx
       ~subject:(Patchbay_drop_board.Drag_cable_from_card (FC.Mod_utility (slug_exn "counting")))
       (Patchbay_drop_board.Snap_in_card (FC.Mod_keeper "b"))
   with
  | Error (Patchbay_drop_board.Refuse_duplicate_cable _) -> ()
  | Ok () -> Alcotest.fail "card -> card duplicate must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_duplicate_cable, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r));
  (* Broken baseline patch returns Refuse_invalid_patch_layout (P3-2) *)
  let broken_ctx =
    empty_ctx
      ~cables:
        [
          cable "same" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable "same" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
        ]
      ()
  in
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:broken_ctx
       ~subject:(Patchbay_drop_board.Drag_module_bound (FC.Mod_keeper "d"))
       (Patchbay_drop_board.Snap_bay_gap { insert_index = 0 })
   with
  | Error (Patchbay_drop_board.Refuse_invalid_patch_layout (BL.Duplicate_cable_id "same")) -> ()
  | Ok () -> Alcotest.fail "broken patch layout must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_invalid_patch_layout, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r));
  (* Incompatible payload refs refused at snap & compatibility time *)
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx
       ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "group:builders.out.all_idle"))
       (Patchbay_drop_board.Snap_in_jack (in_exn "fusion:joj.in.deliberate"))
   with
  | Error (Patchbay_drop_board.Refuse_incompatible_payload_refs _) -> ()
  | Ok () -> Alcotest.fail "all_idle -> fusion.in.deliberate must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_incompatible_payload_refs, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r));
  (match
     Patchbay_drop_target.resolve_pointer_snap ~ctx ~thresholds:default_thresholds
       ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "group:builders.out.all_idle"))
       ~current_latch:None ~pointer:{ x = 0.0; y = 0.0 }
       ~candidates:
         [
           {
             Patchbay_drop_board.target = Patchbay_drop_board.Snap_in_card (FC.Mod_fusion (slug_exn "joj"));
             anchor = { x = 0.0; y = 0.0 };
           };
         ]
   with
  | Patchbay_drop_board.Snap_near_refused { reason = Patchbay_drop_board.Refuse_incompatible_payload_refs _; _ } ->
      ()
  | Patchbay_drop_board.Snap_free | Patchbay_drop_board.Snap_latched _ | Patchbay_drop_board.Snap_near_refused _ ->
      Alcotest.fail
        "expected Refuse_incompatible_payload_refs on all_idle -> fusion card");
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx
       ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "schedule:daily-radio.out.tick"))
       (Patchbay_drop_board.Snap_in_jack (in_exn "group:builders.in.route_owner"))
   with
  | Error (Patchbay_drop_board.Refuse_incompatible_payload_refs _) -> ()
  | Ok () -> Alcotest.fail "schedule.out.tick -> group.in.route_owner must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_incompatible_payload_refs, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r))

(* ------------------------------------------------------------------------- *)
(* 2. 0-Question fast-path module drag (serial gap & vertical parallel slot) *)
(* ------------------------------------------------------------------------- *)

let test_fast_path_module_drag () =
  let serial_ctx =
    empty_ctx
      ~cables:
        [
          cable "c1" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable "c2" "keeper:b.out.turn_closed" "keeper:c.in.inbox";
          cable "c3" "keeper:c.out.turn_closed" "keeper:d.in.inbox";
        ]
      ()
  in
  let s0 = Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_bound (FC.Mod_keeper "e")) in
  let s1 =
    Patchbay_sticky_dock.move_drag ~ctx:serial_ctx ~thresholds:default_thresholds
      ~pointer:{ x = 400.0; y = 50.0 }
      ~candidates:
        [
          {
            Patchbay_drop_board.target = Patchbay_drop_board.Snap_bay_gap { insert_index = 4 };
            anchor = { x = 405.0; y = 50.0 };
          };
        ]
      s0
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx:serial_ctx s1 with
  | Ok (Patchbay_sticky_dock.Session_idle, Patchbay_sticky_dock.Drop_committed commit) ->
      Alcotest.(check (list (list string)))
        "5 serial bays persisted after fast drop"
        [
          [ "keeper:a" ];
          [ "keeper:b" ];
          [ "keeper:c" ];
          [ "keeper:d" ];
          [ "keeper:e" ];
        ]
        (bay_strings commit.layout);
      Alcotest.(check int) "5 pinned bays" 5 (List.length commit.bays)
  | Ok _ | Error _ ->
      Alcotest.fail "expected immediate Drop_committed for bound module gap drop");
  (* Stacking keeper:d into Bay 1 = [a, b, c] between ga and na *)
  let diamond_ctx =
    empty_ctx
      ~cables:
        [
          cable "fa" "group:ga.out.task_submitted" "keeper:a.in.inbox";
          cable "fb" "group:ga.out.task_submitted" "keeper:b.in.inbox";
          cable "fc" "group:ga.out.task_submitted" "keeper:c.in.inbox";
          cable "ja" "keeper:a.out.task_submitted" "keeper:na.in.inbox";
          cable "jb" "keeper:b.out.task_submitted" "keeper:na.in.inbox";
          cable "jc" "keeper:c.out.task_submitted" "keeper:na.in.inbox";
        ]
      ()
  in
  let d0 = Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_bound (FC.Mod_keeper "d")) in
  let d1 =
    Patchbay_sticky_dock.move_drag ~ctx:diamond_ctx ~thresholds:default_thresholds
      ~pointer:{ x = 200.0; y = 300.0 }
      ~candidates:
        [
          {
            Patchbay_drop_board.target = Patchbay_drop_board.Snap_bay_slot { bay_index = 1; slot_index = 3 };
            anchor = { x = 200.0; y = 300.0 };
          };
        ]
      d0
  in
  match Patchbay_sticky_dock.drop_drag ~ctx:diamond_ctx d1 with
  | Ok (Patchbay_sticky_dock.Session_idle, Patchbay_sticky_dock.Drop_committed commit) ->
      Alcotest.(check (list (list string)))
        "keeper:d stacked vertically into Bay 1"
        [
          [ "group:ga" ];
          [ "keeper:a"; "keeper:b"; "keeper:c"; "keeper:d" ];
          [ "keeper:na" ];
        ]
        (bay_strings commit.layout)
  | Ok _ | Error _ ->
      Alcotest.fail "expected immediate Drop_committed for bay slot drop"

(* ------------------------------------------------------------------------- *)
(* 3. 0-Question fast-path cable drag                                        *)
(* ------------------------------------------------------------------------- *)

let test_fast_path_cable_drag () =
  let ctx = empty_ctx ~mounted:[ FC.Mod_keeper "a"; FC.Mod_keeper "b" ] () in
  let s0 =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_cable_from_jack (out_exn "keeper:a.out.turn_closed"))
  in
  let s1 =
    Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
      ~pointer:{ x = 100.0; y = 50.0 }
      ~candidates:
        [
          {
            Patchbay_drop_board.target = Patchbay_drop_board.Snap_in_jack (in_exn "keeper:b.in.inbox");
            anchor = { x = 100.0; y = 50.0 };
          };
        ]
      s0
  in
  match Patchbay_sticky_dock.drop_drag ~ctx s1 with
  | Ok (Patchbay_sticky_dock.Session_idle, Patchbay_sticky_dock.Drop_committed commit) ->
      Alcotest.(check int) "1 cable added" 1 (List.length commit.added_cables);
      Alcotest.(check (list (list string)))
        "2 bays after wire"
        [ [ "keeper:a" ]; [ "keeper:b" ] ]
        (bay_strings commit.layout)
  | Ok _ | Error _ -> Alcotest.fail "expected 0-question cable fast commit"

(* ------------------------------------------------------------------------- *)
(* 4. Template drop -> frozen sticky latch + failure_keeps_evidence          *)
(* ------------------------------------------------------------------------- *)

let test_template_sticky_intake_and_preservation () =
  let ctx = empty_ctx ~mounted:[ FC.Mod_keeper "a" ] () in
  let s0 = Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_addon) in
  let gap = Patchbay_drop_board.Snap_bay_gap { insert_index = 1 } in
  let s1 =
    Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
      ~pointer:{ x = 150.0; y = 50.0 }
      ~candidates:[ { Patchbay_drop_board.target = gap; anchor = { x = 150.0; y = 50.0 } } ]
      s0
  in
  let awaiting =
    match Patchbay_sticky_dock.drop_drag ~ctx s1 with
    | Ok ((Patchbay_sticky_dock.Session_awaiting_intake _ as st), Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        Alcotest.(check (list string))
          "add-on template prompts run_id and installation_id"
          [ "run_id"; "installation_id" ]
          (question_ids questions);
        st
    | Ok _ | Error _ -> Alcotest.fail "expected Drop_awaiting_intake for Tpl_addon"
  in
  (* Pointer moves far away -> latch stays frozen! *)
  let still_frozen =
    Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
      ~pointer:{ x = 9999.0; y = 9999.0 } ~candidates:[] awaiting
  in
  (match still_frozen with
  | Patchbay_sticky_dock.Session_awaiting_intake { latch; _ } ->
      Alcotest.(check bool)
        "sticky latch frozen during intake" true
        (Patchbay_drop_board.equal_snap_target latch.target gap)
  | Patchbay_sticky_dock.Session_idle | Patchbay_sticky_dock.Session_dragging _ ->
      Alcotest.fail "latch must remain frozen while awaiting intake");
  (* An installation_id no add-on address takes keeps latch AND valid run_id draft answer *)
  let preserved =
    match
      Patchbay_sticky_dock.submit_intake ~ctx
        ~answers:
          [
            ("run_id", Patchbay_drop_intake.Ans_string "run1");
            ("installation_id", Patchbay_drop_intake.Ans_string "bad/slash");
          ]
        still_frozen
    with
    | Error (st, Patchbay_drop_intake.Invalid_answer { field_id = "installation_id"; _ }) -> st
    | Ok _ | Error _ -> Alcotest.fail "expected Invalid_answer on installation_id"
  in
  (* Fix ONLY installation_id; previously entered run_id is preserved! *)
  match
    Patchbay_sticky_dock.submit_intake ~ctx
      ~answers:[ ("installation_id", Patchbay_drop_intake.Ans_string "ego") ]
      preserved
  with
  | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
      Alcotest.(check (list (list string)))
        "addon:run1/ego placed in Bay 1"
        [ [ "keeper:a" ]; [ "addon:run1/ego" ] ]
        (bay_strings commit.layout);
      Alcotest.(check bool)
        "cancel_session returns idle" true
        (match Patchbay_sticky_dock.cancel_session preserved with
        | Patchbay_sticky_dock.Session_idle -> true
        | Patchbay_sticky_dock.Session_dragging _ | Patchbay_sticky_dock.Session_awaiting_intake _ -> false)
  | Ok _ ->
      Alcotest.fail "expected Session_idle commit after fixing installation_id"
  | Error (_, err) ->
      Alcotest.failf "expected commit after fixing installation_id, got %s"
        (Patchbay_drop_intake.intake_error_to_string err)

(* ------------------------------------------------------------------------- *)
(* 5. Multi-port card cable drop: Group quorum:3                             *)
(* ------------------------------------------------------------------------- *)

let test_multi_port_card_drop () =
  let ctx = empty_ctx () in
  (* Drop cable onto Group card -> pick quorum + k=3 *)
  let g0 =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_cable_from_jack (out_exn "group:ga.out.task_submitted"))
  in
  let g1 =
    Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
      ~pointer:{ x = 0.0; y = 0.0 }
      ~candidates:
        [
          {
            Patchbay_drop_board.target = Patchbay_drop_board.Snap_in_card (FC.Mod_group (slug_exn "reviewers"));
            anchor = { x = 0.0; y = 0.0 };
          };
        ]
      g0
  in
  let g_wait =
    match Patchbay_sticky_dock.drop_drag ~ctx g1 with
    | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        Alcotest.(check (list string))
          "group card asks in_port and quorum_k"
          [ "in_port"; "quorum_k" ]
          (question_ids questions);
        st
    | Ok _ | Error _ -> Alcotest.fail "expected intake for Group card drop"
  in
  match
    Patchbay_sticky_dock.submit_intake ~ctx
      ~answers:
        [ ("in_port", Patchbay_drop_intake.Ans_string "quorum"); ("quorum_k", Patchbay_drop_intake.Ans_int 3) ]
      g_wait
  with
  | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
      let added = List.hd commit.added_cables in
      Alcotest.(check string)
        "committed quorum:3 jack" "group:reviewers.in.quorum:3"
        (FC.in_jack_to_string added.cable.BL.to_jack)
  | Ok _ -> Alcotest.fail "expected Session_idle after group quorum commit"
  | Error (_, err) ->
      Alcotest.failf "group quorum commit failed: %s"
        (Patchbay_drop_intake.intake_error_to_string err)

(* ------------------------------------------------------------------------- *)
(* 6. Operator authority promotion (in.act:* & fusion:*.in.deliberate)       *)
(* ------------------------------------------------------------------------- *)

let test_operator_authority_promotion () =
  let non_admin = empty_ctx ~is_admin:false ~operator_authority:false () in
  let non_admin_promoted = empty_ctx ~is_admin:false ~operator_authority:true () in
  let admin = empty_ctx ~is_admin:true ~operator_authority:false () in
  let subj = Patchbay_drop_board.Drag_cable_from_jack (out_exn "group:reviewers.out.verdict_approved") in
  let act_target = Patchbay_drop_board.Snap_in_jack (in_exn "addon:r/pub.in.act:publish") in
  (match Patchbay_drop_target.evaluate_target_compatibility ~ctx:non_admin ~subject:subj act_target with
  | Error (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
  | Ok () | Error _ -> Alcotest.fail "non-admin must be refused on in.act");
  let fusion_target = Patchbay_drop_board.Snap_in_card (FC.Mod_fusion (slug_exn "joj")) in
  (match Patchbay_drop_target.evaluate_target_compatibility ~ctx:non_admin ~subject:subj fusion_target with
  | Error (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
  | Ok () | Error _ -> Alcotest.fail "non-admin must be refused on fusion card");
  (* Non-admin cannot modify an already-promoted operator_authority=true patch (P3-4) *)
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:non_admin_promoted ~subject:subj
       act_target
   with
  | Error (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
  | Ok () | Error _ ->
      Alcotest.fail "non-admin must be refused on already-promoted patch in.act");
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:non_admin_promoted
       ~subject:(Patchbay_drop_board.Drag_module_bound (FC.Mod_keeper "a"))
       (Patchbay_drop_board.Snap_bay_gap { insert_index = 0 })
   with
  | Error (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
  | Ok () | Error _ ->
      Alcotest.fail
        "non-admin must be refused for any drag on operator_authority=true patch");
  (* Admin prompted for operator_authority promotion on in.act *)
  let a1 =
    Patchbay_sticky_dock.start_drag subj
    |> Patchbay_sticky_dock.move_drag ~ctx:admin ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:[ { Patchbay_drop_board.target = act_target; anchor = { x = 0.0; y = 0.0 } } ]
  in
  let a_wait =
    match Patchbay_sticky_dock.drop_drag ~ctx:admin a1 with
    | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        Alcotest.(check (list string))
          "prompts confirm_operator_authority"
          [ "confirm_operator_authority" ]
          (question_ids questions);
        st
    | Ok _ | Error _ -> Alcotest.fail "expected authority confirmation prompt"
  in
  (* Declining refuses cleanly without mutating *)
  (match
     Patchbay_sticky_dock.submit_intake ~ctx:admin
       ~answers:[ ("confirm_operator_authority", Patchbay_drop_intake.Ans_bool false) ]
       a_wait
   with
  | Error (Patchbay_sticky_dock.Session_awaiting_intake _, Patchbay_drop_intake.Commit_refused (Patchbay_drop_board.Refuse_operator_authority_required _)) ->
      ()
  | Ok _ | Error _ -> Alcotest.fail "declining promotion must refuse cleanly");
  (* Confirming promotes operator_authority = true *)
  (match
     Patchbay_sticky_dock.submit_intake ~ctx:admin
       ~answers:[ ("confirm_operator_authority", Patchbay_drop_intake.Ans_bool true) ]
       a_wait
   with
  | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
      Alcotest.(check bool)
        "promoted operator_authority" true commit.operator_authority
  | Ok _ | Error _ -> Alcotest.fail "confirming promotion must commit");
  (* Admin dragging onto fusion:joj card also promotes operator_authority *)
  let f1 =
    Patchbay_sticky_dock.start_drag subj
    |> Patchbay_sticky_dock.move_drag ~ctx:admin ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:[ { Patchbay_drop_board.target = fusion_target; anchor = { x = 0.0; y = 0.0 } } ]
  in
  match Patchbay_sticky_dock.drop_drag ~ctx:admin f1 with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string))
        "fusion card asks authority confirmation"
        [ "confirm_operator_authority" ]
        (question_ids questions);
      match
        Patchbay_sticky_dock.submit_intake ~ctx:admin
          ~answers:[ ("confirm_operator_authority", Patchbay_drop_intake.Ans_bool true) ]
          st
      with
      | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
          Alcotest.(check bool)
            "fusion promoted operator_authority" true commit.operator_authority
      | Ok _ | Error _ -> Alcotest.fail "fusion commit failed")
  | Ok _ | Error _ -> Alcotest.fail "expected fusion authority prompt"

(* ------------------------------------------------------------------------- *)
(* 7. Feedback loop safety prompt & inline cable splice (Gate & Switch)      *)
(* ------------------------------------------------------------------------- *)

let test_feedback_prompt_and_inline_splice () =
  let gate_slug = slug_exn "review-gate" in
  let sw_slug = slug_exn "verdict-sw" in
  let ctx =
    empty_ctx
      ~utilities:
        [
          { Patchbay_drop_board.id = gate_slug; kind = FC.Util_gate; gate_expr = Some "approval_clear" };
          { Patchbay_drop_board.id = sw_slug; kind = FC.Util_switch [ "ok"; "fix" ]; gate_expr = None };
        ]
      ~cables:
        [
          cable "fwd" "group:builders.out.task_submitted"
            "group:reviewers.in.dispatch_one";
          cable "c1" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
        ]
      ()
  in
  (* Closing feedback loop triggers exclude_actor + wake_mode questions *)
  let fb1 =
    Patchbay_sticky_dock.start_drag
      (Patchbay_drop_board.Drag_cable_from_jack (out_exn "group:reviewers.out.verdict_rejected"))
    |> Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_in_jack (in_exn "group:builders.in.route_owner");
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  let fb_wait =
    match Patchbay_sticky_dock.drop_drag ~ctx fb1 with
    | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        Alcotest.(check (list string))
          "feedback loop asks exclude_actor and wake_mode"
          [ "exclude_actor"; "wake_mode" ]
          (question_ids questions);
        let json = Patchbay_sticky_dock.session_to_yojson st in
        (match json with
        | `Assoc fields ->
            Alcotest.(check bool)
              "session json has questions" true
              (List.mem_assoc "questions" fields)
        | _ -> Alcotest.fail "expected JSON object");
        st
    | Ok _ | Error _ -> Alcotest.fail "expected feedback questions"
  in
  (match
     Patchbay_sticky_dock.submit_intake ~ctx
       ~answers:
         [
           ("exclude_actor", Patchbay_drop_intake.Ans_bool true);
           ("wake_mode", Patchbay_drop_intake.Ans_string "at_tick");
         ]
       fb_wait
   with
  | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
      let meta = List.hd commit.added_cables in
      Alcotest.(check bool) "exclude_actor true" true meta.exclude_actor;
      Alcotest.(check string)
        "wake at_tick" "at_tick" (FC.wake_mode_to_string meta.wake)
  | Ok _ | Error _ -> Alcotest.fail "feedback commit failed");
  (* Inline splice of Util_gate onto c1 -> 0-question fast split *)
  let gs1 =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_bound (FC.Mod_utility gate_slug))
    |> Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx gs1 with
  | Ok (Patchbay_sticky_dock.Session_idle, Patchbay_sticky_dock.Drop_committed commit) ->
      Alcotest.(check (list string)) "removed c1" [ "c1" ] commit.removed_cable_ids;
      Alcotest.(check int) "added 2 spliced cables" 2 (List.length commit.added_cables)
  | Ok _ | Error _ -> Alcotest.fail "expected 0-question Util_gate inline splice");
  (* Inline splice of Util_switch onto c1 -> asks out_port branch selection *)
  let sw1 =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_bound (FC.Mod_utility sw_slug))
    |> Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  match Patchbay_sticky_dock.drop_drag ~ctx sw1 with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string))
        "switch splice asks out_port" [ "out_port" ] (question_ids questions);
      match
        Patchbay_sticky_dock.submit_intake ~ctx
          ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string "branch:fix") ]
          st
      with
      | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
          let c_out = List.nth commit.added_cables 1 in
          Alcotest.(check string)
            "downstream wired from branch:fix"
            "utility:verdict-sw.out.branch:fix"
            (FC.out_jack_to_string c_out.cable.BL.from_jack)
      | Ok _ -> Alcotest.fail "expected Session_idle after switch splice commit"
      | Error (_, err) ->
          Alcotest.failf "switch splice commit failed: %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "expected branch selection on Util_switch splice"

(* ------------------------------------------------------------------------- *)
(* 8. Splice feedback safety, port defaults, & template splice out_port      *)
(* ------------------------------------------------------------------------- *)

let test_splice_feedback_defaults_and_templates () =
  let base_ctx =
    empty_ctx
      ~cables:
        [
          cable "c1" "keeper:a.out.turn_closed" "keeper:b.in.inbox";
          cable "bc" "keeper:a.out.turn_closed" "group:reviewers.in.broadcast";
        ]
      ()
  in
  (* P2-1: Splicing bound keeper:a onto a->b closes self-loop a->a -> asks feedback! *)
  let self_drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_bound (FC.Mod_keeper "a"))
    |> Patchbay_sticky_dock.move_drag ~ctx:base_ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx:base_ctx self_drag with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string))
        "self-loop bound splice asks exclude_actor and wake_mode"
        [ "exclude_actor"; "wake_mode" ]
        (question_ids questions);
      match
        Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
          ~answers:[ ("wake_mode", Patchbay_drop_intake.Ans_string "at_tick") ]
          st
      with
      | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
          let m_in = List.nth commit.added_cables 0 in
          let m_out = List.nth commit.added_cables 1 in
          Alcotest.(check bool)
            "c_in self-loop defaults exclude_actor = true" true
            m_in.exclude_actor;
          Alcotest.(check string)
            "c_in uses answered wake at_tick" "at_tick"
            (FC.wake_mode_to_string m_in.wake);
          Alcotest.(check bool)
            "c_out non-loop keeps exclude_actor = false" false
            m_out.exclude_actor;
          Alcotest.(check string)
            "c_out non-loop keeps wake = now" "now"
            (FC.wake_mode_to_string m_out.wake)
      | Ok _ -> Alcotest.fail "expected Session_idle after self-loop splice"
      | Error (_, err) ->
          Alcotest.failf "self-loop splice commit failed: %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ ->
      Alcotest.fail "splicing keeper:a onto a->b must ask feedback questions");
  (* P2-1: Template splice Tpl_keeper answering "a" dynamically asks feedback before commit *)
  let tpl_k_drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_keeper)
    |> Patchbay_sticky_dock.move_drag ~ctx:base_ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx:base_ctx tpl_k_drag with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake _) -> (
      match
        Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
          ~answers:[ ("keeper_name", Patchbay_drop_intake.Ans_string "a") ]
          st
      with
      | Error (st_fb, Patchbay_drop_intake.Missing_required_answer "exclude_actor") -> (
          (match st_fb with
          | Patchbay_sticky_dock.Session_awaiting_intake { questions; _ } ->
              Alcotest.(check bool)
                "exclude_actor appended to questions" true
                (List.mem "exclude_actor" (question_ids questions))
          | Patchbay_sticky_dock.Session_idle | Patchbay_sticky_dock.Session_dragging _ ->
              Alcotest.fail "expected Session_awaiting_intake with feedback qs");
          match Patchbay_sticky_dock.submit_intake ~ctx:base_ctx ~answers:[] st_fb with
          | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
              let m_in = List.nth commit.added_cables 0 in
              Alcotest.(check bool)
                "tpl self-loop c_in exclude_actor = true" true
                m_in.exclude_actor
          | Ok _ -> Alcotest.fail "expected Session_idle on second submit"
          | Error (_, err) ->
              Alcotest.failf "second submit failed: %s"
                (Patchbay_drop_intake.intake_error_to_string err))
      | Ok _ ->
          Alcotest.fail
            "Tpl_keeper splice with keeper_name=a must prompt feedback first"
      | Error (_, err) ->
          Alcotest.failf "expected Missing_required_answer exclude_actor, got %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "expected intake for Tpl_keeper splice");
  (* P2-1: Acyclic splice applies per-port defaults (dispatch_one -> exclude_actor=true, broadcast -> at_tick) *)
  let grp_drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_bound (FC.Mod_group (slug_exn "builders")))
    |> Patchbay_sticky_dock.move_drag ~ctx:base_ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "bc" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx:base_ctx grp_drag with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake _) -> (
      match
        Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
          ~answers:
            [
              ("in_port", Patchbay_drop_intake.Ans_string "dispatch_one");
              ("out_port", Patchbay_drop_intake.Ans_string "task_submitted");
            ]
          st
      with
      | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
          let m_in = List.nth commit.added_cables 0 in
          let m_out = List.nth commit.added_cables 1 in
          Alcotest.(check bool)
            "dispatch_one c_in defaults exclude_actor = true" true
            m_in.exclude_actor;
          Alcotest.(check string)
            "dispatch_one c_in defaults wake = now" "now"
            (FC.wake_mode_to_string m_in.wake);
          Alcotest.(check bool)
            "broadcast c_out defaults exclude_actor = false" false
            m_out.exclude_actor;
          Alcotest.(check string)
            "broadcast c_out defaults wake = at_tick" "at_tick"
            (FC.wake_mode_to_string m_out.wake)
      | Ok _ -> Alcotest.fail "expected Session_idle for group splice"
      | Error (_, err) ->
          Alcotest.failf "group splice commit failed: %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "expected intake for bound group splice");
  (* P2-2: Tpl_utility_switch splice requires out_port, rejects bad branch, honors "fix" *)
  let tpl_sw_drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_utility_switch)
    |> Patchbay_sticky_dock.move_drag ~ctx:base_ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx:base_ctx tpl_sw_drag with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string))
        "Tpl_utility_switch splice asks utility_id, branches, out_port"
        [ "utility_id"; "branches"; "out_port" ]
        (question_ids questions);
      let st_missing =
        match
          Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
            ~answers:
              [
                ("utility_id", Patchbay_drop_intake.Ans_string "new-sw");
                ("branches", Patchbay_drop_intake.Ans_string_list [ "ok"; "fix" ]);
              ]
            st
        with
        | Error (s, Patchbay_drop_intake.Missing_required_answer "out_port") -> s
        | Ok _ ->
            Alcotest.fail "omitting out_port on Tpl_utility_switch must fail"
        | Error (_, err) ->
            Alcotest.failf "expected Missing_required_answer out_port, got %s"
              (Patchbay_drop_intake.intake_error_to_string err)
      in
      let st_bad =
        match
          Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
            ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string "unknown") ]
            st_missing
        with
        | Error (s, Patchbay_drop_intake.Invalid_answer { field_id = "out_port"; _ }) -> s
        | Ok _ -> Alcotest.fail "undeclared branch must fail"
        | Error (_, err) ->
            Alcotest.failf "expected Invalid_answer out_port, got %s"
              (Patchbay_drop_intake.intake_error_to_string err)
      in
      match
        Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
          ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string "fix") ]
          st_bad
      with
      | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
          let c_out = List.nth commit.added_cables 1 in
          Alcotest.(check string)
            "Tpl_utility_switch wires chosen branch:fix"
            "utility:new-sw.out.branch:fix"
            (FC.out_jack_to_string c_out.cable.BL.from_jack)
      | Ok _ -> Alcotest.fail "expected Session_idle for Tpl_utility_switch"
      | Error (_, err) ->
          Alcotest.failf "Tpl_utility_switch commit failed: %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "expected intake for Tpl_utility_switch");
  (* P2-2: Tpl_group splice asks out_port and wires chosen task_submitted *)
  let tpl_grp_drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_group)
    |> Patchbay_sticky_dock.move_drag ~ctx:base_ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  (match Patchbay_sticky_dock.drop_drag ~ctx:base_ctx tpl_grp_drag with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string))
        "Tpl_group splice asks group_id, in_port, quorum_k, out_port"
        [ "group_id"; "in_port"; "quorum_k"; "out_port" ]
        (question_ids questions);
      match
        Patchbay_sticky_dock.submit_intake ~ctx:base_ctx
          ~answers:
            [
              ("group_id", Patchbay_drop_intake.Ans_string "triage");
              ("in_port", Patchbay_drop_intake.Ans_string "dispatch_one");
              ("out_port", Patchbay_drop_intake.Ans_string "task_submitted");
            ]
          st
      with
      | Ok (Patchbay_sticky_dock.Session_idle, commit) ->
          let c_out = List.nth commit.added_cables 1 in
          Alcotest.(check string)
            "Tpl_group wires chosen out.task_submitted"
            "group:triage.out.task_submitted"
            (FC.out_jack_to_string c_out.cable.BL.from_jack)
      | Ok _ -> Alcotest.fail "expected Session_idle for Tpl_group splice"
      | Error (_, err) ->
          Alcotest.failf "Tpl_group splice commit failed: %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "expected intake for Tpl_group splice");
  (* P2-4 (CR 6233448260): splice payload-ref compatibility refusals *)
  let ref_ctx =
    empty_ctx
      ~cables:
        [
          cable "idle-c" "group:builders.out.all_idle" "keeper:b.in.inbox";
          cable "tick-c" "group:clock.out.all_idle" "keeper:b.in.inbox";
        ]
      ()
  in
  (match
     Patchbay_drop_target.evaluate_target_compatibility ~ctx:ref_ctx
       ~subject:(Patchbay_drop_board.Drag_module_bound (FC.Mod_fusion (slug_exn "joj")))
       (Patchbay_drop_board.Snap_cable_splice { cable_id = "idle-c" })
   with
  | Error (Patchbay_drop_board.Refuse_incompatible_payload_refs _) -> ()
  | Ok () -> Alcotest.fail "fusion splice onto all_idle cable must be refused"
  | Error r ->
      Alcotest.failf "expected Refuse_incompatible_payload_refs, got %s"
        (Patchbay_drop_board.refusal_reason_to_string r));
  let bad_grp_drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_group)
    |> Patchbay_sticky_dock.move_drag ~ctx:ref_ctx ~thresholds:default_thresholds
         ~pointer:{ x = 0.0; y = 0.0 }
         ~candidates:
           [
             {
               Patchbay_drop_board.target = Patchbay_drop_board.Snap_cable_splice { cable_id = "tick-c" };
               anchor = { x = 0.0; y = 0.0 };
             };
           ]
  in
  match Patchbay_sticky_dock.drop_drag ~ctx:ref_ctx bad_grp_drag with
  | Ok (st, Patchbay_sticky_dock.Drop_awaiting_intake _) -> (
      match
        Patchbay_sticky_dock.submit_intake ~ctx:ref_ctx
          ~answers:
            [
              ("group_id", Patchbay_drop_intake.Ans_string "triage");
              ("in_port", Patchbay_drop_intake.Ans_string "route_owner");
              ("out_port", Patchbay_drop_intake.Ans_string "task_submitted");
            ]
          st
      with
      | Error (_, Patchbay_drop_intake.Commit_refused (Patchbay_drop_board.Refuse_incompatible_payload_refs _)) ->
          ()
      | Ok _ ->
          Alcotest.fail
            "Tpl_group splice with route_owner onto group.all_idle must be refused"
      | Error (_, err) ->
          Alcotest.failf
            "expected Commit_refused Refuse_incompatible_payload_refs, got %s"
            (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ ->
      Alcotest.fail "expected intake for Tpl_group splice onto tick-c"

let test_tool_results_and_saved_wires () =
  let call = "tool:masc_transition.out.called" in
  let ctx = empty_ctx ~cables:[ cable "saved" call "keeper:b.in.inbox" ] () in
  let target = Patchbay_drop_board.Snap_in_card (FC.Mod_keeper "a") in
  let point : Patchbay_drop_board.point2d = { x = 0.0; y = 0.0 } in
  let drag =
    Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_cable_from_card (FC.Mod_tool "masc_transition"))
    |> Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds ~pointer:point
         ~candidates:[ { Patchbay_drop_board.target; anchor = point } ]
  in
  let awaiting =
    match Patchbay_sticky_dock.drop_drag ~ctx drag with
    | Ok (state, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        let question =
          List.find (fun (q : Patchbay_drop_intake.intake_question) -> q.field_id = "out_port") questions
        in
        (match question.kind with
        | Patchbay_drop_intake.Q_select_one { options; _ } ->
            let keys = List.map (fun (o : Patchbay_drop_intake.intake_option) -> o.key) options in
            Alcotest.(check (list string)) "only produced tool outcomes"
              [ "failed"; "succeeded" ] (List.sort String.compare keys)
        | _ -> Alcotest.fail "tool card needs an output choice");
        state
    | Ok _ | Error _ -> Alcotest.fail "tool card did not offer its results"
  in
  let submit port =
    Patchbay_sticky_dock.submit_intake ~ctx ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string port) ] awaiting
  in
  (match submit "called" with
  | Error (_, Patchbay_drop_intake.Invalid_answer { field_id = "out_port"; _ }) -> ()
  | Error _ | Ok _ -> Alcotest.fail "a stale tool call choice must be refused");
  (match submit "failed" with
  | Ok (_, commit) ->
      let sources =
        List.map (fun (c : BL.cable_edge) -> FC.out_jack_to_string c.from_jack) commit.cables
      in
      Alcotest.(check (list string)) "new result wire preserves the old call"
        [ call; "tool:masc_transition.out.failed" ] (List.sort String.compare sources)
  | Error (_, err) -> Alcotest.fail (Patchbay_drop_intake.intake_error_to_string err));
  match
    Patchbay_drop_target.evaluate_target_compatibility ~ctx
      ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn call)) target
  with
  | Error (Patchbay_drop_board.Refuse_no_compatible_ports _) -> ()
  | Error _ | Ok () -> Alcotest.fail "an event without a producer was offered"

let test_schedule_targets () =
  let source = FC.Mod_schedule "daily-radio" in
  let group = FC.Mod_group (slug_exn "builders") in
  let ctx = empty_ctx ~cables:[cable "clock" "schedule:daily-radio.out.tick" "keeper:a.in.inbox"] () in
  let check label subject target expected =
    Alcotest.(check bool) label expected
      (Result.is_ok (Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject target))
  in
  List.iter (fun subject ->
    check "group broadcast" subject (Patchbay_drop_board.Snap_in_jack (in_exn "group:builders.in.broadcast")) false;
    check "group card" subject (Patchbay_drop_board.Snap_in_card group) false;
    check "add-on card" subject
      (Patchbay_drop_board.Snap_in_card (FC.Mod_addon { run_id = "run1"; installation_id = "player" })) false;
    check "Keeper card" subject (Patchbay_drop_board.Snap_in_card (FC.Mod_keeper "b")) true)
    [ Patchbay_drop_board.Drag_cable_from_card source;
      Patchbay_drop_board.Drag_cable_from_jack (out_exn "schedule:daily-radio.out.tick");
      Patchbay_drop_board.Drag_cable_from_jack (out_exn "schedule:daily-radio.out.all") ];
  let splice = Patchbay_drop_board.Snap_cable_splice { cable_id = "clock" } in
  check "bound group splice" (Patchbay_drop_board.Drag_module_bound group) splice false;
  check "group template splice" (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_group) splice false;
  check "Keeper template splice" (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_keeper) splice true

let test_schedule_binding_uses_visible_catalog () =
  let ctx = empty_ctx ~is_admin:false () in
  let id = " DJ.out.밤\n" in
  let ctx = { ctx with known_schedules = [id; "DJ.out.밤"] } in
  let target = Patchbay_drop_board.Snap_bay_gap { insert_index = 0 } in
  let hidden = FC.Mod_schedule "private-radio" in
  let visible = FC.Mod_schedule id in
  let try_move ctx addr =
    Patchbay_drop_target.evaluate_target_compatibility ~ctx
      ~subject:(Patchbay_drop_board.Drag_module_bound addr) target
  in
  (match try_move ctx hidden with
  | Error (Patchbay_drop_board.Refuse_invalid_subject_target_pair _) -> ()
  | Error _ | Ok () -> Alcotest.fail "unlisted raw schedule binding must fail");
  let pinned = { BL.id = slug_exn "old-show"; title = "Old show"; modules = [ hidden ] } in
  (match try_move { ctx with bays = [ pinned ] } hidden with
  | Ok () -> ()
  | Error reason ->
      Alcotest.failf "pinned schedule must remain movable: %s"
        (Patchbay_drop_board.refusal_reason_to_string reason));
  let point : Patchbay_drop_board.point2d = { x = 0.0; y = 0.0 } in
  let drag = Patchbay_sticky_dock.start_drag (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_schedule) in
  let latched =
    Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds ~pointer:point
      ~candidates:[ { Patchbay_drop_board.target; anchor = point } ] drag
  in
  let awaiting =
    match Patchbay_sticky_dock.drop_drag ~ctx latched with
    | Ok (awaiting, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        Alcotest.(check (list string)) "schedule question" [ "schedule_id" ]
          (question_ids questions);
        awaiting
    | Ok _ | Error _ -> Alcotest.fail "schedule drop must ask which schedule"
  in
  let submit id =
    Patchbay_sticky_dock.submit_intake ~ctx ~answers:[ ("schedule_id", Patchbay_drop_intake.Ans_string id) ] awaiting
  in
  (match submit "private-radio" with
  | Error (_, Patchbay_drop_intake.Invalid_answer { field_id = "schedule_id"; _ }) -> ()
  | Error _ | Ok _ -> Alcotest.fail "unlisted schedule template binding must fail");
  match submit id with
  | Ok (_, { Patchbay_drop_intake.focus_module = Some addr; bays; _ }) ->
      Alcotest.(check bool) "visible schedule bound" true
        (FC.equal_module_addr visible addr);
      let doc = ok_str ~ctx:"schedule TOML" (Otoml_strings.parse (BL.render_bays_toml bays)) in
      (match BL.bays_of_toml (Otoml.find doc Otoml.get_value ["bays"]) with
       | Ok [ { BL.modules = [ stored ]; _ } ] ->
           Alcotest.(check bool) "preserved ID in pinned bay" true (FC.equal_module_addr visible stored)
       | Ok _ | Error _ -> Alcotest.fail "missing schedule in pinned bay")
  | Error _ | Ok _ -> Alcotest.fail "visible schedule must bind"

(* ------------------------------------------------------------------------- *)
(* Walk cards and a Keeper's guest jacks                                     *)
(* ------------------------------------------------------------------------- *)

let walk_decl id : Patchbay_drop_board.walk_decl = { Patchbay_drop_board.walk_id = slug_exn id }

let origin : Patchbay_drop_board.point2d = { x = 0.0; y = 0.0 }

let drop_on ~ctx subject target =
  Patchbay_sticky_dock.start_drag subject
  |> Patchbay_sticky_dock.move_drag ~ctx ~thresholds:default_thresholds ~pointer:origin
       ~candidates:[ { Patchbay_drop_board.target; anchor = origin } ]
  |> Patchbay_sticky_dock.drop_drag ~ctx

(* The keys a select question offers, or none when it is not asked. *)
let option_keys (questions : Patchbay_drop_intake.intake_question list) field_id =
  match
    List.find_opt
      (fun (q : Patchbay_drop_intake.intake_question) -> String.equal q.field_id field_id)
      questions
  with
  | Some { kind = Patchbay_drop_intake.Q_select_one { options; _ }; _ } ->
      List.map (fun (o : Patchbay_drop_intake.intake_option) -> o.key) options
  | Some _ | None -> []

let cable_strings (commit : Patchbay_drop_intake.dock_commit) =
  List.map
    (fun (c : BL.cable_edge) ->
      FC.out_jack_to_string c.from_jack ^ " -> " ^ FC.in_jack_to_string c.to_jack)
    commit.cables

let walk_card = FC.Mod_walk (slug_exn "guest")
let keeper_a = FC.Mod_keeper "a"

(* A walk card on the stages: a Keeper's Task runs the walk, and the walk's
   answer goes back to the Keeper's inbox. *)
let test_a_walk_is_wired_on_the_stages () =
  let walks = [ walk_decl "guest" ] in
  let ctx = empty_ctx ~operator_authority:true ~walks () in
  let to_walk =
    match drop_on ~ctx (Patchbay_drop_board.Drag_cable_from_card keeper_a) (Patchbay_drop_board.Snap_in_card walk_card) with
    | Ok (state, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) ->
        Alcotest.(check (list string)) "a walk has one input, so none is asked"
          [] (option_keys questions "in_port");
        state
    | Ok _ | Error _ -> Alcotest.fail "the walk card took no cable"
  in
  let wired_in =
    match
      Patchbay_sticky_dock.submit_intake ~ctx
        ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string "task_created") ]
        to_walk
    with
    | Ok (_, commit) ->
        Alcotest.(check (list string)) "a Task runs the walk"
          [ "keeper:a.out.task_created -> walk:guest.in.run" ]
          (cable_strings commit);
        commit
    | Error (_, err) -> Alcotest.fail (Patchbay_drop_intake.intake_error_to_string err)
  in
  let ctx = empty_ctx ~operator_authority:true ~walks ~cables:wired_in.cables () in
  (match drop_on ~ctx (Patchbay_drop_board.Drag_cable_from_card walk_card) (Patchbay_drop_board.Snap_in_card keeper_a) with
  | Ok (state, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string)) "what a walk did"
        [ "answered"; "blocked"; "failed" ]
        (option_keys questions "out_port");
      Alcotest.(check (list string)) "a walk's Keeper takes it in its inbox" []
        (option_keys questions "in_port");
      match
        Patchbay_sticky_dock.submit_intake ~ctx
          ~answers:[ ("out_port", Patchbay_drop_intake.Ans_string "answered") ]
          state
      with
      | Ok (_, commit) ->
          Alcotest.(check (list string)) "the answer goes back to the Keeper"
            [
              "keeper:a.out.task_created -> walk:guest.in.run";
              "walk:guest.out.answered -> keeper:a.in.inbox";
            ]
            (cable_strings commit)
      | Error (_, err) -> Alcotest.fail (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "the walk card gave no cable");
  (* Jack to jack: the walk's address resolves in the patch that declares it. *)
  let jack_to_jack ctx =
    Patchbay_drop_target.evaluate_target_compatibility ~ctx
      ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "keeper:a.out.task_created"))
      (Patchbay_drop_board.Snap_in_jack (in_exn "walk:guest.in.run"))
  in
  (match jack_to_jack (empty_ctx ~operator_authority:true ~walks ()) with
  | Ok () -> ()
  | Error reason -> Alcotest.fail (Patchbay_drop_board.refusal_reason_to_string reason));
  match jack_to_jack (empty_ctx ~operator_authority:true ()) with
  | Error (Patchbay_drop_board.Refuse_no_compatible_ports _) -> ()
  | Error _ | Ok () -> Alcotest.fail "a walk the patch does not declare took a cable"

(* The guest path of RFC connector-requests-and-human-approval
   §3.1, drawn on the stages one cable at a time: a Keeper's guest messages
   to its own guest turn, and the turn's answers to its own guests. *)
let test_a_guest_path_is_wired_on_the_stages () =
  let draw ctx ~out_port ~in_port =
    match drop_on ~ctx (Patchbay_drop_board.Drag_cable_from_card keeper_a) (Patchbay_drop_board.Snap_in_card keeper_a) with
    | Ok (state, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
        Alcotest.(check bool) "the Keeper offers its guests' words and its answers"
          true
          (List.for_all
             (fun key -> List.mem key (option_keys questions "out_port"))
             [ "connector_message"; "connector_answer" ]);
        Alcotest.(check (list string)) "the Keeper's inbox or its guest path"
          [ "inbox"; "connector_turn"; "connector_reply" ]
          (option_keys questions "in_port");
        match
          Patchbay_sticky_dock.submit_intake ~ctx
            ~answers:
              [ ("out_port", Patchbay_drop_intake.Ans_string out_port); ("in_port", Patchbay_drop_intake.Ans_string in_port) ]
            state
        with
        | Ok (_, commit) -> commit
        | Error (_, err) -> Alcotest.fail (Patchbay_drop_intake.intake_error_to_string err))
    | Ok _ | Error _ -> Alcotest.fail "the Keeper card took no cable to itself"
  in
  let to_turn =
    draw (empty_ctx ~operator_authority:true ()) ~out_port:"connector_message"
      ~in_port:"connector_turn"
  in
  Alcotest.(check (list string)) "the guests' words open the guest turn"
    [ "keeper:a.out.connector_message -> keeper:a.in.connector_turn" ]
    (cable_strings to_turn);
  let both =
    draw
      (empty_ctx ~operator_authority:true ~cables:to_turn.cables ())
      ~out_port:"connector_answer" ~in_port:"connector_reply"
  in
  Alcotest.(check (list string)) "the turn's answer goes to the guests"
    [
      "keeper:a.out.connector_message -> keeper:a.in.connector_turn";
      "keeper:a.out.connector_answer -> keeper:a.in.connector_reply";
    ]
    (cable_strings both);
  Alcotest.(check bool) "the patch stays an operator patch" true
    both.operator_authority;
  (* A reviewer on the answer cable does not make room for a second cable
     between the same two jacks. *)
  let reviewed =
    List.map
      (fun (cable : BL.cable_edge) ->
        match FC.with_connector_review cable.from_jack (slug_exn "check") with
        | Ok from_jack -> { cable with from_jack }
        | Error (_ : string) -> cable)
      both.cables
  in
  (match
     Patchbay_drop_target.evaluate_target_compatibility
       ~ctx:(empty_ctx ~operator_authority:true ~cables:reviewed ())
       ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "keeper:a.out.connector_answer"))
       (Patchbay_drop_board.Snap_in_jack (in_exn "keeper:a.in.connector_reply"))
   with
  | Error (Patchbay_drop_board.Refuse_duplicate_cable _) -> ()
  | Error reason -> Alcotest.fail (Patchbay_drop_board.refusal_reason_to_string reason)
  | Ok () -> Alcotest.fail "a second cable joined a reviewed answer cable's jacks");
  (* Jack to jack, as the TOML names them. *)
  let jack_to_jack ctx =
    Patchbay_drop_target.evaluate_target_compatibility ~ctx
      ~subject:(Patchbay_drop_board.Drag_cable_from_jack (out_exn "keeper:a.out.connector_message"))
      (Patchbay_drop_board.Snap_in_jack (in_exn "keeper:a.in.connector_turn"))
  in
  (match jack_to_jack (empty_ctx ~operator_authority:true ()) with
  | Ok () -> ()
  | Error reason -> Alcotest.fail (Patchbay_drop_board.refusal_reason_to_string reason));
  match jack_to_jack (empty_ctx ~is_admin:false ()) with
  | Error (Patchbay_drop_board.Refuse_operator_authority_required _) -> ()
  | Error _ | Ok () ->
      Alcotest.fail "a caller who cannot give operator authority wired a guest turn"

(* A guest jack is offered only on a cable from a Keeper back to itself, and
   only to a caller who can give the patch operator authority: a cable
   between two Keepers asks for no input, as before the guest path. *)
let test_guest_jacks_are_offered_on_the_keepers_own_cable () =
  let questions ctx src dst =
    match drop_on ~ctx (Patchbay_drop_board.Drag_cable_from_card src) (Patchbay_drop_board.Snap_in_card dst) with
    | Ok (_, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> questions
    | Ok _ | Error _ -> Alcotest.fail "a Keeper card offers several outputs"
  in
  let guest_outputs qs =
    List.filter
      (fun key -> List.mem key [ "connector_message"; "connector_answer" ])
      (option_keys qs "out_port")
  in
  let other = questions (empty_ctx ()) keeper_a (FC.Mod_keeper "b") in
  Alcotest.(check (list string)) "no guest output toward another Keeper" []
    (guest_outputs other);
  Alcotest.(check bool) "no input is asked of another Keeper" false
    (List.mem "in_port" (question_ids other));
  let not_admin = questions (empty_ctx ~is_admin:false ()) keeper_a keeper_a in
  Alcotest.(check (list string)) "no guest output without operator authority" []
    (guest_outputs not_admin);
  Alcotest.(check bool) "no guest input without operator authority" false
    (List.mem "in_port" (question_ids not_admin))

(* A Keeper spliced into a cable is woken by it: the splice asks for no
   input jack, and offers no guest jack. *)
let test_a_spliced_keeper_takes_its_inbox () =
  let ctx =
    empty_ctx ~operator_authority:true
      ~cables:[ cable "c1" "keeper:b.out.turn_closed" "keeper:c.in.inbox" ]
      ()
  in
  match
    drop_on ~ctx
      (Patchbay_drop_board.Drag_module_template Patchbay_drop_board.Tpl_keeper)
      (Patchbay_drop_board.Snap_cable_splice { cable_id = "c1" })
  with
  | Ok (state, Patchbay_sticky_dock.Drop_awaiting_intake { questions; _ }) -> (
      Alcotest.(check (list string)) "only the Keeper is asked"
        [ "keeper_name" ] (question_ids questions);
      match
        Patchbay_sticky_dock.submit_intake ~ctx
          ~answers:[ ("keeper_name", Patchbay_drop_intake.Ans_string "a") ]
          state
      with
      | Ok (_, commit) ->
          Alcotest.(check (list string)) "through the inbox"
            [
              "keeper:a.out.turn_closed -> keeper:c.in.inbox";
              "keeper:b.out.turn_closed -> keeper:a.in.inbox";
            ]
            (List.sort String.compare (cable_strings commit))
      | Error (_, err) -> Alcotest.fail (Patchbay_drop_intake.intake_error_to_string err))
  | Ok _ | Error _ -> Alcotest.fail "expected intake for the Keeper splice"

let () =
  Alcotest.run "patchbay_sticky_dock"
    [
      ( "sticky_snap",
        [
          Alcotest.test_case "Schmitt-trigger hysteresis & refusals" `Quick
            test_hysteresis_and_refusals;
        ] );
      ( "fast_path",
        [
          Alcotest.test_case "module drag gap & vertical bay slot" `Quick
            test_fast_path_module_drag;
          Alcotest.test_case "unambiguous cable drag" `Quick
            test_fast_path_cable_drag;
        ] );
      ( "sticky_intake",
        [
          Alcotest.test_case "tool outcomes and saved wires" `Quick
            test_tool_results_and_saved_wires;
          Alcotest.test_case "schedule binding uses the visible catalog" `Quick
            test_schedule_binding_uses_visible_catalog;
          Alcotest.test_case "schedule targets on jacks, cards and splices" `Quick
            test_schedule_targets;
          Alcotest.test_case "template drop freezes latch & keeps draft" `Quick
            test_template_sticky_intake_and_preservation;
          Alcotest.test_case "multi-port card drop (Group quorum)"
            `Quick test_multi_port_card_drop;
          Alcotest.test_case "operator authority promotion (in.act & fusion)"
            `Quick test_operator_authority_promotion;
          Alcotest.test_case "feedback safety prompt & inline cable splice"
            `Quick test_feedback_prompt_and_inline_splice;
          Alcotest.test_case
            "splice feedback safety, port defaults, & template out_port" `Quick
            test_splice_feedback_defaults_and_templates;
        ] );
      ( "walks",
        [
          Alcotest.test_case "a walk is wired on the stages" `Quick
            test_a_walk_is_wired_on_the_stages;
          Alcotest.test_case "a guest path is wired on the stages" `Quick
            test_a_guest_path_is_wired_on_the_stages;
          Alcotest.test_case "guest jacks are offered on the Keeper's own cable"
            `Quick test_guest_jacks_are_offered_on_the_keepers_own_cable;
          Alcotest.test_case "a spliced Keeper takes its inbox" `Quick
            test_a_spliced_keeper_takes_its_inbox;
        ] );
    ]
