module AC = Patchbay_addon_chain
module FC = Patchbay_first_class
module BL = Patchbay_bay_layout

let dir_counter = ref 0

let rec rm_rf path =
  match Fs_compat.path_kind ~follow:false path with
  | Fs_compat.Missing -> ()
  | Fs_compat.Other ->
    (try Unix.unlink path with
     | Unix.Unix_error _ -> ())
  | Fs_compat.Directory ->
    (try
       let entries = Sys.readdir path in
       Array.iter (fun name -> rm_rf (Filename.concat path name)) entries;
       Unix.rmdir path
     with
     | Sys_error _ | Unix.Unix_error _ -> ())

let with_temp_masc_dir f =
  incr dir_counter;
  let base =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc-patchbay-addon-test-%d-%d"
         (Unix.getpid ())
         !dir_counter)
  in
  rm_rf base;
  let masc_dir = Filename.concat base ".masc" in
  Fs_compat.mkdir_p masc_dir;
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f masc_dir)

let expect_ok label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: expected Ok, got Error (%s)" label msg

let expect_error label = function
  | Ok _ -> Alcotest.failf "%s: expected Error, got Ok" label
  | Error msg -> msg

let write_raw_file path contents =
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc contents)

let make_lane_receipt_json
    ~instance_id
    ?(incarnation = instance_id)
    ~request_id
    ~state
    ?(result = `Null)
    ?(detail = `Null)
    ()
  : Yojson.Safe.t
  =
  `Assoc
    [ ("instance_id", `String instance_id)
    ; ("incarnation", `String incarnation)
    ; ("request_id", `String request_id)
    ; ("requester", `String "patchbay_runtime")
    ; ("executor", `Null)
    ; ("input_sha256", `String (String.make 64 'b'))
    ; ("action", `Assoc [ ("action_id", `String "check") ])
    ; ("state", `String state)
    ; ("result", result)
    ; ("detail", detail)
    ]

(* --- 1. Canonical Addon_output_ref pointers --- *)

let test_addon_output_refs () =
  let (act_ref : AC.payload_ref) =
    expect_ok
      "action ref"
      (AC.make_action_completed_ref
         ~run_id:"run-1"
         ~installation_id:"judge"
         ~action_id:"verify"
         ~revision_digest:"sha-act-1")
  in
  Alcotest.(check string) "action ref id" "run-1/judge:act:verify" act_ref.AC.id;
  Alcotest.(check bool)
    "kind is Addon_output_ref"
    true
    (FC.equal_payload_ref_kind act_ref.AC.kind FC.Addon_output_ref);
  let (obs_ref : AC.payload_ref) =
    expect_ok
      "obs ref"
      (AC.make_observation_output_ref
         ~run_id:"run-1"
         ~installation_id:"judge"
         ~output_id:"verdicts"
         ~revision_digest:"sha-obs-1")
  in
  Alcotest.(check string) "obs ref id" "run-1/judge:verdicts" obs_ref.AC.id;
  let roundtrip =
    expect_ok
      "payload_ref roundtrip"
      (AC.payload_ref_of_yojson (AC.payload_ref_to_yojson act_ref))
  in
  Alcotest.(check bool) "roundtrip eq" true (AC.equal_payload_ref act_ref roundtrip);
  ignore
    (expect_error
       "obs output_id starting with act: rejected"
       (AC.make_observation_output_ref
          ~run_id:"run-1"
          ~installation_id:"judge"
          ~output_id:"act:verify"
          ~revision_digest:"sha-obs-1"));
  ignore
    (expect_error
       "slash in run_id rejected"
       (AC.make_action_completed_ref
          ~run_id:"run/1"
          ~installation_id:"judge"
          ~action_id:"verify"
          ~revision_digest:"sha-1"));
  ignore
    (expect_error
       "unknown key in payload_ref rejected"
       (AC.payload_ref_of_yojson
          (`Assoc
             [ ("kind", `String "addon_output")
             ; ("id", `String "r/i:o")
             ; ("revision_digest", `String "d")
             ; ("extra", `Bool true)
             ])))

(* --- 2. Request ID & colon-free receipt path --- *)

let test_request_id_and_receipt_path () =
  with_temp_masc_dir (fun masc_dir ->
    let id1 =
      expect_ok
        "id1"
        (AC.make_request_id
           ~patch_id:"ab"
           ~cable_id:"c"
           ~run_id:"run-1"
           ~installation_id:"inst-1"
           ~action_id:"verify"
           ~subject_key:"task:1"
           ~input_revision_digest:"rev-1")
    in
    let id1_again =
      expect_ok
        "id1 again"
        (AC.make_request_id
           ~patch_id:"ab"
           ~cable_id:"c"
           ~run_id:"run-1"
           ~installation_id:"inst-1"
           ~action_id:"verify"
           ~subject_key:"task:1"
           ~input_revision_digest:"rev-1")
    in
    let id2 =
      expect_ok
        "id2"
        (AC.make_request_id
           ~patch_id:"a"
           ~cable_id:"bc"
           ~run_id:"run-1"
           ~installation_id:"inst-1"
           ~action_id:"verify"
           ~subject_key:"task:1"
           ~input_revision_digest:"rev-1")
    in
    Alcotest.(check string) "deterministic" id1 id1_again;
    Alcotest.(check bool)
      "injective (ab,c) <> (a,bc)"
      true
      (not (String.equal id1 id2));
    Alcotest.(check bool)
      "prefix patchbay-addon:"
      true
      (String.starts_with ~prefix:AC.request_id_prefix id1);
    let path = expect_ok "receipt_path" (AC.receipt_path ~masc_dir ~request_id:id1) in
    let base = Filename.basename path in
    Alcotest.(check int) "basename is <64-hex>.json" 69 (String.length base);
    Alcotest.(check bool) "no colon in filename" false (String.contains base ':');
    ignore
      (expect_error
         "uppercase hex rejected"
         (AC.hex_digest_of_request_id (AC.request_id_prefix ^ String.make 64 'A'))))

(* --- 3. Exact Lane_addon_runtime wire protocol --- *)

let test_lane_addon_wire_protocol () =
  let inspect_json : Yojson.Safe.t =
    `Assoc
      [ ( "instances"
        , `List
            [ `Assoc
                [ ("instance_id", `String "inst-b")
                ; ("runtime_presence", `String "live")
                ; ("run_id", `String "run-1")
                ; ("configuration", `Assoc [ ("id", `String "judge") ])
                ]
            ; `Assoc
                [ ("instance_id", `String "inst-retained")
                ; ("runtime_presence", `String "retained")
                ; ("run_id", `String "run-1")
                ; ("configuration", `Assoc [ ("id", `String "judge") ])
                ]
            ; `Assoc
                [ ("instance_id", `String "inst-a")
                ; ("runtime_presence", `String "live")
                ; ("run_id", `String "run-1")
                ; ("configuration", `Assoc [ ("id", `String "judge") ])
                ]
            ; `Assoc
                [ ("instance_id", `String "inst-other")
                ; ("runtime_presence", `String "live")
                ; ("run_id", `String "run-2")
                ; ("configuration", `Assoc [ ("id", `String "judge") ])
                ]
            ] )
      ]
  in
  let live =
    expect_ok
      "resolve_live_instances"
      (AC.resolve_live_instances ~run_id:"run-1" ~installation_id:"judge" inspect_json)
  in
  Alcotest.(check (list string)) "sorted live ids" [ "inst-a"; "inst-b" ] live;
  let req_id = AC.request_id_prefix ^ String.make 64 'c' in
  let task_ref : AC.payload_ref =
    AC.{ kind = FC.Task_ref; id = "task-7"; revision_digest = "rev-7" }
  in
  let act_json =
    expect_ok
      "build_act_request"
      (AC.build_act_request
         ~instance_id:"inst-a"
         ~request_id:req_id
         ~action_id:"verify"
         ~subject_key:"task-7"
         ~refs:[ task_ref ])
  in
  (match act_json with
   | `Assoc fields ->
     Alcotest.(check int) "4 closed Act keys" 4 (List.length fields);
     Alcotest.(check bool)
       "expected_incarnation equals instance_id"
       true
       (match List.assoc_opt "expected_incarnation" fields with
        | Some (`String "inst-a") -> true
        | Some _ | None -> false)
   | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
     Alcotest.fail "expected object");
  let status_json =
    expect_ok
      "build_action_status_request"
      (AC.build_action_status_request ~instance_id:"inst-a" ~request_id:req_id)
  in
  (match status_json with
   | `Assoc fields -> Alcotest.(check int) "2 status keys" 2 (List.length fields)
   | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
     Alcotest.fail "expected object");
  let q =
    expect_ok
      "queued"
      (AC.decode_lane_action_receipt
         ~expected_instance_id:"inst-a"
         ~expected_request_id:req_id
         (make_lane_receipt_json ~instance_id:"inst-a" ~request_id:req_id ~state:"queued" ()))
  in
  Alcotest.(check bool) "is queued" true (AC.equal_lane_worker_state q AC.Worker_queued);
  let r =
    expect_ok
      "running"
      (AC.decode_lane_action_receipt
         ~expected_instance_id:"inst-a"
         ~expected_request_id:req_id
         (make_lane_receipt_json ~instance_id:"inst-a" ~request_id:req_id ~state:"running" ()))
  in
  Alcotest.(check bool) "is running" true (AC.equal_lane_worker_state r AC.Worker_running);
  let res_obj = `Assoc [ ("verdict", `String "pass") ] in
  let c =
    expect_ok
      "confirmed"
      (AC.decode_lane_action_receipt
         ~expected_instance_id:"inst-a"
         ~expected_request_id:req_id
         (make_lane_receipt_json
            ~instance_id:"inst-a"
            ~request_id:req_id
            ~state:"confirmed"
            ~result:res_obj
            ()))
  in
  (match c with
   | AC.Worker_confirmed { result_revision_digest; _ } ->
     Alcotest.(check string)
       "result digest matches sha256"
       (AC.sha256_hex (Yojson.Safe.to_string res_obj))
       result_revision_digest
   | AC.Worker_queued
   | AC.Worker_running
   | AC.Worker_failed_before_effect _
   | AC.Worker_outcome_unknown _ -> Alcotest.fail "expected confirmed");
  let f =
    expect_ok
      "failed_before_effect"
      (AC.decode_lane_action_receipt
         ~expected_instance_id:"inst-a"
         ~expected_request_id:req_id
         (make_lane_receipt_json
            ~instance_id:"inst-a"
            ~request_id:req_id
            ~state:"failed_before_effect"
            ~detail:(`String "bad input")
            ()))
  in
  Alcotest.(check bool)
    "is failed_before_effect"
    true
    (AC.equal_lane_worker_state f (AC.Worker_failed_before_effect (Some "bad input")));
  let u =
    expect_ok
      "outcome_unknown"
      (AC.decode_lane_action_receipt
         ~expected_instance_id:"inst-a"
         ~expected_request_id:req_id
         (make_lane_receipt_json
            ~instance_id:"inst-a"
            ~request_id:req_id
            ~state:"outcome_unknown"
            ()))
  in
  Alcotest.(check bool)
    "is outcome_unknown"
    true
    (AC.equal_lane_worker_state u (AC.Worker_outcome_unknown None));
  ignore
    (expect_error
       "confirmed with null result rejected"
       (AC.decode_lane_action_receipt
          ~expected_instance_id:"inst-a"
          ~expected_request_id:req_id
          (make_lane_receipt_json
             ~instance_id:"inst-a"
             ~request_id:req_id
             ~state:"confirmed"
             ~result:`Null
             ())));
  ignore
    (expect_error
       "stale incarnation rejected"
       (AC.decode_lane_action_receipt
          ~expected_instance_id:"inst-a"
          ~expected_request_id:req_id
          (make_lane_receipt_json
             ~instance_id:"inst-a"
             ~incarnation:"inst-old"
             ~request_id:req_id
             ~state:"queued"
             ())))

(* --- 4. 4-phase lifecycle & crash recovery --- *)

let test_chain_receipt_lifecycle_and_recovery () =
  with_temp_masc_dir (fun masc_dir ->
    Alcotest.(check int)
      "empty dir recovers 0"
      0
      (List.length (expect_ok "recover missing" (AC.recover_all ~masc_dir)));
    let acquire ~cable_id ~subject_key =
      match
        expect_ok
          ("acquire " ^ cable_id)
          (AC.acquire_dispatch
             ~masc_dir
             ~patch_id:"p-chain"
             ~cable_id
             ~run_id:"run-1"
             ~installation_id:"judge"
             ~action_id:"verify"
             ~subject_key
             ~input_revision_digest:"rev-1")
      with
      | AC.Admit_prepare r -> r
      | AC.Already_in_flight _
      | AC.Pending_terminal_settlement _
      | AC.Skip_already_emitted _ -> Alcotest.fail "expected Admit_prepare"
    in
    (* Case A: Preparing_dispatch -> Reconcile_preparing *)
    let (r_prep : AC.chain_receipt) = acquire ~cable_id:"c-prep" ~subject_key:"t1" in
    ignore
      (expect_error
         "cannot mark Preparing emitted"
         (AC.mark_emitted ~masc_dir ~request_id:r_prep.AC.request_id));
    (* Case B: Dispatched_to_worker -> Poll_worker_status *)
    let (r_poll : AC.chain_receipt) = acquire ~cable_id:"c-poll" ~subject_key:"t2" in
    let (r_poll : AC.chain_receipt) =
      expect_ok
        "mark_dispatched"
        (AC.mark_dispatched_to_worker
           ~masc_dir
           ~request_id:r_poll.AC.request_id
           ~instance_id:"inst-1")
    in
    ignore
      (expect_error
         "cannot mark Dispatched emitted"
         (AC.mark_emitted ~masc_dir ~request_id:r_poll.AC.request_id));
    (* Case C: Settled_pending_emit(Confirmed) -> Reemit_action_completed *)
    let (r_conf : AC.chain_receipt) = acquire ~cable_id:"c-conf" ~subject_key:"t3" in
    let _ =
      expect_ok
        "dispatch conf"
        (AC.mark_dispatched_to_worker
           ~masc_dir
           ~request_id:r_conf.AC.request_id
           ~instance_id:"inst-1")
    in
    (match
       expect_ok
         "settle running stays in progress"
         (AC.settle_from_worker_state
            ~masc_dir
            ~request_id:r_conf.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:AC.Worker_running)
     with
     | AC.Still_in_progress _ -> ()
     | AC.Settled_ready _ -> Alcotest.fail "expected Still_in_progress");
    (match
       expect_ok
         "settle confirmed"
         (AC.settle_from_worker_state
            ~masc_dir
            ~request_id:r_conf.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:
              (AC.Worker_confirmed
                 { result_json = `Assoc [ ("ok", `Bool true) ]
                 ; result_revision_digest = "dig-ok-1"
                 }))
     with
     | AC.Settled_ready _ -> ()
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready");
    (* Case D: Aborted before worker -> Finalize_aborted *)
    let (r_abort : AC.chain_receipt) = acquire ~cable_id:"c-abort" ~subject_key:"t4" in
    ignore
      (expect_ok
         "abort_before_worker"
         (AC.abort_before_worker
            ~masc_dir
            ~request_id:r_abort.AC.request_id
            ~reason:"target_not_live"));
    (* Drop temp orphan files that recover_all must skip. *)
    write_raw_file
      (Filename.concat (AC.receipts_dir ~masc_dir) ".atomic_orphan.tmp")
      "{bad";
    write_raw_file
      (Filename.concat (AC.receipts_dir ~masc_dir) "orphan.tmp")
      "{bad";
    write_raw_file
      (Filename.concat (AC.receipts_dir ~masc_dir) "orphan.tmp.json")
      "{bad";
    let actions = expect_ok "recover_all" (AC.recover_all ~masc_dir) in
    Alcotest.(check int) "4 pending recovery actions" 4 (List.length actions);
    let saw_prep = ref false in
    let saw_poll = ref false in
    let saw_reemit = ref false in
    let saw_abort = ref false in
    List.iter
      (function
        | AC.Reconcile_preparing _ -> saw_prep := true
        | AC.Poll_worker_status { instance_id = "inst-1"; _ } -> saw_poll := true
        | AC.Poll_worker_status _ -> Alcotest.fail "wrong instance_id"
        | AC.Reemit_action_completed { output_ref; out_jack; _ } ->
          Alcotest.(check string)
            "output_ref id"
            "run-1/judge:act:verify"
            output_ref.AC.id;
          Alcotest.(check string)
            "output_ref digest"
            "dig-ok-1"
            output_ref.AC.revision_digest;
          Alcotest.(check bool)
            "out_jack port"
            true
            (FC.equal_out_port
               out_jack.FC.port
               (FC.Out_addon_action_completed "verify"));
          saw_reemit := true
        | AC.Finalize_aborted _ -> saw_abort := true)
      actions;
    Alcotest.(check bool) "saw Reconcile_preparing" true !saw_prep;
    Alcotest.(check bool) "saw Poll_worker_status" true !saw_poll;
    Alcotest.(check bool) "saw Reemit_action_completed" true !saw_reemit;
    Alcotest.(check bool) "saw Finalize_aborted" true !saw_abort;
    (* Mark confirmed & aborted emitted -> Skip_already_emitted *)
    ignore (expect_ok "emit conf" (AC.mark_emitted ~masc_dir ~request_id:r_conf.AC.request_id));
    ignore (expect_ok "emit abort" (AC.mark_emitted ~masc_dir ~request_id:r_abort.AC.request_id));
    (match
       expect_ok
         "reacquire conf"
         (AC.acquire_dispatch
            ~masc_dir
            ~patch_id:"p-chain"
            ~cable_id:"c-conf"
            ~run_id:"run-1"
            ~installation_id:"judge"
            ~action_id:"verify"
            ~subject_key:"t3"
            ~input_revision_digest:"rev-1")
     with
     | AC.Skip_already_emitted _ -> ()
     | AC.Admit_prepare _
     | AC.Already_in_flight _
     | AC.Pending_terminal_settlement _ ->
       Alcotest.fail "expected Skip_already_emitted");
    (* Crash-window reconciliation: Preparing_dispatch discovers Outcome_unknown -> non-retry abort *)
    (match
       expect_ok
         "reconcile unknown outcome"
         (AC.settle_from_worker_state
            ~masc_dir
            ~request_id:r_prep.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:(AC.Worker_outcome_unknown (Some "reply lost")))
     with
     | AC.Settled_ready (r_done : AC.chain_receipt) ->
       Alcotest.(check bool)
         "aborted with outcome_unknown"
         true
         (AC.equal_chain_phase
            r_done.AC.phase
            (AC.Settled_pending_emit
               { instance_id = Some "inst-1"
               ; outcome = AC.Action_aborted { reason = "outcome_unknown:reply lost" }
               }))
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready"))

(* --- 5. Plain-Korean workflow chain templates --- *)

let assert_no_synth_jargon text =
  let forbidden = [ "노이즈 게이트"; "프리앰프"; "리미터"; "Send/Return" ] in
  List.iter
    (fun word ->
       let len_t = String.length text in
       let len_w = String.length word in
       let rec found i =
         if i + len_w > len_t
         then false
         else if String.sub text i len_w = word
         then true
         else found (i + 1)
       in
       Alcotest.(check bool)
         ("no synth jargon: " ^ word)
         false
         (found 0))
    forbidden

let test_workflow_chain_templates () =
  let (obs_tpl : AC.workflow_chain_template) =
    expect_ok
      "3-stage observation chain"
      (AC.build_observation_delivery_chain
         ~schedule_id:"hourly-check"
         ~addon_run_id:"candle-appraiser"
         ~addon_installation_id:"main"
         ~output_id:"summary"
         ~team_group:"reviewers")
  in
  Alcotest.(check bool)
    "3-stage does not require operator_authority"
    false
    obs_tpl.AC.requires_operator_authority;
  Alcotest.(check int) "3 bays" 3 (List.length obs_tpl.AC.layout.BL.bays);
  Alcotest.(check int) "2 cables" 2 (List.length obs_tpl.AC.layout.BL.cables);
  assert_no_synth_jargon (obs_tpl.AC.title ^ " " ^ obs_tpl.AC.summary);
  List.iter
    (fun (rc : BL.routed_cable) ->
       match rc.BL.geometry with
       | BL.Forward_span { span = 1; _ } -> ()
       | BL.Forward_span _ | BL.Intra_bay_vertical _ | BL.Feedback_return _ ->
         Alcotest.fail "expected adjacent Forward_span { span = 1 }")
    obs_tpl.AC.layout.BL.cables;
  let (ver_tpl : AC.workflow_chain_template) =
    expect_ok
      "4-stage verification-deliberation chain"
      (AC.build_verification_deliberation_chain
         ~addon_run_id:"hitl-auto-judge"
         ~addon_installation_id:"main"
         ~action_id:"judge"
         ~fusion_preset:"council"
         ~team_group:"reviewers")
  in
  Alcotest.(check bool)
    "4-stage requires operator_authority"
    true
    ver_tpl.AC.requires_operator_authority;
  Alcotest.(check int) "4 bays" 4 (List.length ver_tpl.AC.layout.BL.bays);
  Alcotest.(check int) "3 cables" 3 (List.length ver_tpl.AC.layout.BL.cables);
  assert_no_synth_jargon (ver_tpl.AC.title ^ " " ^ ver_tpl.AC.summary);
  List.iter
    (fun (rc : BL.routed_cable) ->
       match rc.BL.geometry with
       | BL.Forward_span { span = 1; _ } -> ()
       | BL.Forward_span _ | BL.Intra_bay_vertical _ | BL.Feedback_return _ ->
         Alcotest.fail "expected adjacent Forward_span { span = 1 }")
    ver_tpl.AC.layout.BL.cables;
  ignore
    (expect_error
       "invalid team slug rejected"
       (AC.build_observation_delivery_chain
          ~schedule_id:"hourly-check"
          ~addon_run_id:"candle-appraiser"
          ~addon_installation_id:"main"
          ~output_id:"summary"
          ~team_group:"BAD_SLUG"))

let () =
  Alcotest.run
    "patchbay_addon"
    [ ( "addon_output_ref"
      , [ Alcotest.test_case
            "canonical action/observation pointers and reserved act: guard"
            `Quick
            test_addon_output_refs
        ] )
    ; ( "request_id"
      , [ Alcotest.test_case
            "deterministic injective request_id and colon-free <64-hex>.json"
            `Quick
            test_request_id_and_receipt_path
        ] )
    ; ( "lane_addon_wire"
      , [ Alcotest.test_case
            "Inspect live resolution, Act/Action_status builders, 5-state receipt decode"
            `Quick
            test_lane_addon_wire_protocol
        ] )
    ; ( "receipt_lifecycle"
      , [ Alcotest.test_case
            "4-phase FSM, illegal transitions, orphan skip, and crash recovery"
            `Quick
            test_chain_receipt_lifecycle_and_recovery
        ] )
    ; ( "workflow_chain_templates"
      , [ Alcotest.test_case
            "3-stage and 4-stage plain-Korean N-Bay chains with ref/cycle validation"
            `Quick
            test_workflow_chain_templates
        ] )
    ]
