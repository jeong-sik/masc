module ES = Fusion_evidence_store
module FR = Patchbay_fusion_receipt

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
         "masc-patchbay-fusion-test-%d-%d"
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

let sample_synthesis answer_text : Fusion_types.judge_synthesis =
  Fusion_types.
    { consensus =
        [ { text = "keep pointer-only cables"
          ; supporting_models = [ "model-a"; "model-b" ]
          }
        ]
    ; contradictions = []
    ; partial_coverage = []
    ; unique_insights = []
    ; blind_spots = []
    ; resolved_answer = answer_text
    ; decision = Answer answer_text
    }

let sample_evidence ?(answer_text = "adopt RFC 2.4") ()
  : Fusion_types.deliberation_evidence
  =
  let synth = sample_synthesis answer_text in
  let panel_usage : Fusion_types.usage =
    Fusion_types.{ input_tokens = 120; output_tokens = 45 }
  in
  let judge_usage : Fusion_types.usage =
    Fusion_types.{ input_tokens = 200; output_tokens = 60 }
  in
  Fusion_types.
    { question = "Should patchbay gate fusion with a 3-phase receipt?"
    ; panel =
        [ Answered { model = "model-a"; answer = "yes"; usage = panel_usage }
        ; Answered { model = "model-b"; answer = "yes"; usage = panel_usage }
        ]
    ; judge = Ok synth
    ; judges =
        [ Synthesized { role = Single; synthesis = synth; usage = judge_usage }
        ]
    ; judge_usage
    ; tool_trace = empty_tool_trace
    ; seat_routes =
        [ { seat = Panel_seat "model-a"
          ; route = "lane-fast"
          ; answered_by = Some "rt-a"
          ; failed_attempts = []
          }
        ]
    }

let write_raw_file path contents =
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc contents)

(* --- 1. Fusion_evidence_store tests --- *)

let test_settled_evidence_roundtrip () =
  with_temp_masc_dir (fun masc_dir ->
    let record : ES.terminal_record =
      ES.
        { run_id = "patchbay-fusion:settled-01"
        ; preset = "review-panel"
        ; target =
            Patchbay_signal_target
              { patch_id = "patch-alpha"; cable_id = "cable-1" }
        ; body = Settled_evidence (sample_evidence ())
        }
    in
    let (stored : ES.stored_evidence) =
      expect_ok "write settled" (ES.write_terminal ~masc_dir record)
    in
    Alcotest.(check int)
      "sha256 hex length"
      64
      (String.length stored.ES.revision_digest);
    Alcotest.(check string)
      "digest matches canonical_json"
      (ES.sha256_hex stored.ES.canonical_json)
      stored.ES.revision_digest;
    let (loaded : ES.stored_evidence) =
      expect_ok
        "read settled with expected_digest"
        (ES.read_terminal
           ~masc_dir
           ~run_id:record.ES.run_id
           ~expected_digest:stored.ES.revision_digest
           ())
    in
    Alcotest.(check bool)
      "record equals"
      true
      (ES.equal_terminal_record record loaded.ES.record);
    Alcotest.(check string)
      "loaded digest equals"
      stored.ES.revision_digest
      loaded.ES.revision_digest;
    let delivered = ES.read_delivery_result ~masc_dir ~run_id:record.run_id
        ~expected_digest:stored.revision_digest |> expect_ok "read the published judgement" in
    let answer = "adopt RFC 2.4" in
    Alcotest.(check bool) "only the final answer and decision are published" true
      (delivered = `Assoc ["outcome", `String "settled";
                           "decision", `Assoc ["kind", `String "answer"; "answer", `String answer];
                           "resolved_answer", `String answer]);
    ignore (ES.read_delivery_result ~masc_dir ~run_id:record.run_id ~expected_digest:"unrelated"
            |> expect_error "different evidence cannot be substituted");
    let keeper_record : ES.terminal_record =
      ES.
        { record with
          run_id = "keeper-fusion:01"
        ; target = Keeper_chat_lane "fusion-fixture-keeper"
        }
    in
    let (k_stored : ES.stored_evidence) =
      expect_ok "write keeper target" (ES.write_terminal ~masc_dir keeper_record)
    in
    ignore (ES.read_delivery_result ~masc_dir ~run_id:keeper_record.run_id
              ~expected_digest:k_stored.revision_digest |> expect_error "private Keeper result");
    let (k_loaded : ES.stored_evidence) =
      expect_ok
        "read keeper target"
        (ES.read_terminal
           ~masc_dir
           ~run_id:keeper_record.ES.run_id
           ~expected_digest:k_stored.ES.revision_digest
           ())
    in
    Alcotest.(check bool)
      "keeper record equals"
      true
      (ES.equal_terminal_record keeper_record k_loaded.ES.record))

let test_all_degrade_reasons_roundtrip () =
  with_temp_masc_dir (fun masc_dir ->
    let reasons =
      [ ( "gate-disabled"
        , ES.Gate_denied Fusion_types.Disabled )
      ; ( "gate-preset"
        , ES.Gate_denied (Fusion_types.Preset_unknown "missing-preset") )
      ; ( "quorum-none"
        , ES.Panel_quorum_skipped (Fusion_types.No_panel_answers { total = 3 })
        )
      ; ( "quorum-shortfall"
        , ES.Panel_quorum_skipped
            (Fusion_types.Quorum_shortfall { answered = 1; required = 2 }) )
      ; ( "judge-timeout"
        , ES.Judge_failed_terminal Fusion_types.Timeout )
      ; ( "judge-parse"
        , ES.Judge_failed_terminal (Fusion_types.Parse_error "bad schema") )
      ; ("invalid-graph", ES.Invalid_seat_graph "internal route detail")
      ; ("empty-refs", ES.Empty_payload_refs)
      ; ( "ref-failed"
        , ES.Ref_resolution_failed
            { ref_kind = "task"
            ; ref_id = "task-42"
            ; detail = "revision mismatch"
            } )
      ; ("interrupted", ES.Interrupted_unknown_outcome)
      ]
    in
    List.iter
      (fun (tag, reason) ->
         Alcotest.(check bool)
           ("non-empty label: " ^ tag)
           true
           (String.length (ES.degrade_reason_to_string reason) > 0);
         let run_id = "patchbay-fusion:deg-" ^ tag in
         let record : ES.terminal_record =
           { run_id
           ; preset = "triage"
           ; target =
               ES.Patchbay_signal_target
                 { patch_id = "p1"; cable_id = "c-" ^ tag }
           ; body = ES.Degraded_terminal reason
           }
         in
         let stored =
           expect_ok ("write " ^ tag) (ES.write_terminal ~masc_dir record)
         in
         let published = ES.read_delivery_result ~masc_dir ~run_id ~expected_digest:stored.revision_digest
             |> expect_ok ("read recipient result " ^ tag) in
         Alcotest.(check bool) ("delivered a typed failure " ^ tag) true
           (Yojson.Safe.Util.member "outcome" published = `String "degraded");
         if String.equal tag "judge-parse" then
           Alcotest.(check bool) "provider diagnostics are removed from the public outcome" true
             (Yojson.Safe.Util.member "reason" published =
                `Assoc ["kind", `String "judge_failed_terminal"; "cause", `String "parse_error"]);
         let loaded =
           expect_ok
             ("read " ^ tag)
             (ES.read_terminal
                ~masc_dir
                ~run_id
                ~expected_digest:stored.revision_digest
                ())
         in
         Alcotest.(check bool)
           ("roundtrip " ^ tag)
           true
           (ES.equal_terminal_record record loaded.record))
      reasons)

let test_evidence_immutability_and_validation () =
  with_temp_masc_dir (fun masc_dir ->
    let record1 : ES.terminal_record =
      { run_id = "patchbay-fusion:immut-1"
      ; preset = "review"
      ; target =
          ES.Patchbay_signal_target { patch_id = "p1"; cable_id = "c1" }
      ; body = ES.Settled_evidence (sample_evidence ~answer_text:"v1" ())
      }
    in
    let stored1 = expect_ok "first write" (ES.write_terminal ~masc_dir record1) in
    let stored_again =
      expect_ok "idempotent rewrite" (ES.write_terminal ~masc_dir record1)
    in
    Alcotest.(check string)
      "same digest on idempotent write"
      stored1.revision_digest
      stored_again.revision_digest;
    let conflicting : ES.terminal_record =
      { record1 with
        body = ES.Settled_evidence (sample_evidence ~answer_text:"v2" ())
      }
    in
    ignore
      (expect_error
         "conflicting overwrite refused"
         (ES.write_terminal ~masc_dir conflicting));
    let wrong_digest = String.make 64 '0' in
    ignore
      (expect_error
         "digest mismatch refused"
         (ES.read_terminal
            ~masc_dir
            ~run_id:record1.run_id
            ~expected_digest:wrong_digest
            ()));
    let json_with_extra_key =
      match ES.terminal_record_to_yojson record1 with
      | `Assoc fields -> `Assoc (("unexpected", `Bool true) :: fields)
      | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
        Alcotest.fail "expected object"
    in
    ignore
      (expect_error
         "unknown top-level key refused"
         (ES.terminal_record_of_yojson json_with_extra_key));
    let json_with_dup_key =
      `Assoc
        [ ("kind", `String "empty_payload_refs")
        ; ("kind", `String "empty_payload_refs")
        ]
    in
    ignore
      (expect_error
         "duplicate key refused"
         (ES.degrade_reason_of_yojson json_with_dup_key));
    List.iter
      (fun bad_id ->
         ignore
           (expect_error
              ("bad run_id refused: " ^ bad_id)
              (ES.validate_run_id bad_id));
         ignore
           (expect_error
              ("bad write run_id refused: " ^ bad_id)
              (ES.write_terminal ~masc_dir { record1 with run_id = bad_id })))
      [ ""; ".hidden"; "../evil"; "a/b"; "a..b"; "bad space"; String.make 161 'a' ];
    let missing =
      expect_ok
        "missing returns None"
        (ES.read_terminal_opt ~masc_dir ~run_id:"patchbay-fusion:absent" ())
    in
    Alcotest.(check bool) "missing is None" true (Option.is_none missing);
    ignore
      (expect_error
         "missing read_terminal errors"
         (ES.read_terminal ~masc_dir ~run_id:"patchbay-fusion:absent" ())))

(* --- 2. Request ID & invocation tests --- *)

let test_request_id_and_invocation () =
  let id1 =
    expect_ok
      "id1"
      (FR.make_request_id
         ~patch_id:"ab"
         ~cable_id:"c"
         ~preset_slug:"council"
         ~subject_key:"task:1"
         ~input_revision_digest:"rev-1")
  in
  let id1_repeat =
    expect_ok
      "id1 repeat"
      (FR.make_request_id
         ~patch_id:"ab"
         ~cable_id:"c"
         ~preset_slug:"council"
         ~subject_key:"task:1"
         ~input_revision_digest:"rev-1")
  in
  let id2 =
    expect_ok
      "id2"
      (FR.make_request_id
         ~patch_id:"a"
         ~cable_id:"bc"
         ~preset_slug:"council"
         ~subject_key:"task:1"
         ~input_revision_digest:"rev-1")
  in
  Alcotest.(check string) "deterministic request_id" id1 id1_repeat;
  Alcotest.(check bool)
    "prefix patchbay-fusion:"
    true
    (String.starts_with ~prefix:FR.request_id_prefix id1);
  Alcotest.(check int) "request_id length" (16 + 64) (String.length id1);
  let hex1 = expect_ok "hex_digest_of_request_id" (FR.hex_digest_of_request_id id1) in
  Alcotest.(check int) "hex digest length" 64 (String.length hex1);
  Alcotest.(check bool) "hex has no colon" false (String.contains hex1 ':');
  List.iter
    (fun bad_req ->
       ignore
         (expect_error
            ("malformed request_id rejected: " ^ bad_req)
            (FR.hex_digest_of_request_id bad_req)))
    [ "wrong-prefix:" ^ String.make 64 'a'
    ; FR.request_id_prefix ^ String.make 63 'a'
    ; FR.request_id_prefix ^ String.make 64 'A'
    ; FR.request_id_prefix ^ String.make 64 'g'
    ];
  Alcotest.(check bool)
    "length-prefixed injectivity (ab,c) <> (a,bc)"
    true
    (not (String.equal id1 id2));
  Alcotest.(check string)
    "len_prefixed exact framing"
    "2:ab1:c"
    (FR.len_prefixed [ "ab"; "c" ]);
  ignore
    (expect_error
       "blank patch_id rejected"
       (FR.make_request_id
          ~patch_id:"   "
          ~cable_id:"c"
          ~preset_slug:"council"
          ~subject_key:"task:1"
          ~input_revision_digest:"rev-1"));
  let (inv : FR.patchbay_fusion_invocation) =
    expect_ok
      "build_invocation"
      (FR.build_invocation
         ~request_id:id1
         ~patch_id:"ab"
         ~cable_id:"c"
         ~preset_slug:"council"
         ~prompt:"Deliberate over task:1@rev-1")
  in
  Alcotest.(check string) "inv.run_id" id1 inv.FR.run_id;
  Alcotest.(check bool)
    "inv.target is Patchbay_signal_target"
    true
    (ES.equal_fusion_delivery_target
       inv.FR.target
       (ES.Patchbay_signal_target { patch_id = "ab"; cable_id = "c" }));
  Alcotest.(check string) "inv.preset" "council" inv.FR.preset;
  Alcotest.(check bool) "inv.web_tools = false" false inv.FR.web_tools;
  Alcotest.(check bool)
    "inv.roster = preset_roster"
    true
    (Fusion_types.equal_roster inv.FR.roster Fusion_types.preset_roster);
  Alcotest.(check bool)
    "inv.depth = Top"
    true
    (Fusion_types.Fusion_depth.equal inv.FR.depth Fusion_types.Fusion_depth.Top);
  Alcotest.(check bool)
    "inv.trigger = Operator_requested"
    true
    (Fusion_types.equal_fusion_trigger
       inv.FR.trigger
       Fusion_types.Operator_requested);
  ignore
    (expect_error
       "blank prompt rejected"
       (FR.build_invocation
          ~request_id:id1
          ~patch_id:"ab"
          ~cable_id:"c"
          ~preset_slug:"council"
          ~prompt:"  \t\n "))

(* --- 3. 3-phase receipt FSM lifecycle --- *)

let test_three_phase_lifecycle () =
  with_temp_masc_dir (fun masc_dir ->
    let admission =
      expect_ok
        "acquire new"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"patch-1"
           ~cable_id:"cable-delib"
           ~preset_slug:"council"
           ~subject_key:"goal:g-9"
           ~input_revision_digest:"sha-in-1")
    in
    let (r0 : FR.receipt) =
      match admission with
      | FR.Admit_new_dispatch r -> r
      | FR.Skip_already_emitted _ -> Alcotest.fail "unexpected Skip_already_emitted"
      | FR.Needs_signal_reemit _ -> Alcotest.fail "unexpected Needs_signal_reemit"
      | FR.Interrupted_during_prior_run _ ->
        Alcotest.fail "unexpected Interrupted_during_prior_run"
    in
    let r0_path =
      expect_ok
        "receipt_path"
        (FR.receipt_path ~masc_dir ~request_id:r0.FR.request_id)
    in
    let r0_base = Filename.basename r0_path in
    Alcotest.(check int) "receipt basename is <64-hex>.json" 69 (String.length r0_base);
    Alcotest.(check bool)
      "receipt basename has no colon"
      false
      (String.contains r0_base ':');
    Alcotest.(check bool)
      "receipt basename ends in .json"
      true
      (Filename.check_suffix r0_base ".json");
    Alcotest.(check bool)
      "phase is Dispatched"
      true
      (FR.equal_receipt_phase r0.FR.phase FR.Dispatched);
    ignore
      (expect_error
         "Dispatched -> Emitted rejected"
         (FR.mark_emitted ~masc_dir ~request_id:r0.request_id));
    let dup_while_dispatched =
      expect_ok
        "re-acquire while Dispatched"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"patch-1"
           ~cable_id:"cable-delib"
           ~preset_slug:"council"
           ~subject_key:"goal:g-9"
           ~input_revision_digest:"sha-in-1")
    in
    (match dup_while_dispatched with
     | FR.Interrupted_during_prior_run _ -> ()
     | FR.Admit_new_dispatch _ -> Alcotest.fail "must not re-admit Dispatched"
     | FR.Skip_already_emitted _ -> Alcotest.fail "not emitted yet"
     | FR.Needs_signal_reemit _ -> Alcotest.fail "not terminal yet");
    let ev = sample_evidence () in
    let r1, stored =
      expect_ok
        "record_settled"
        (FR.record_settled ~masc_dir ~request_id:r0.request_id ~evidence:ev)
    in
    Alcotest.(check bool)
      "phase is Terminal_pending_emit(settled)"
      true
      (FR.equal_receipt_phase
         r1.phase
         (FR.Terminal_pending_emit
            { port = FR.Emit_settled
            ; evidence_revision_digest = stored.revision_digest
            }));
    let r1_retry, _ =
      expect_ok
        "idempotent record_settled"
        (FR.record_settled ~masc_dir ~request_id:r0.request_id ~evidence:ev)
    in
    Alcotest.(check bool)
      "idempotent receipt equal"
      true
      (FR.equal_receipt r1 r1_retry);
    ignore
      (expect_error
         "conflicting record_degraded after settled refused"
         (FR.record_degraded
            ~masc_dir
            ~request_id:r0.request_id
            ~reason:ES.Empty_payload_refs));
    let r2 =
      expect_ok
        "mark_emitted"
        (FR.mark_emitted ~masc_dir ~request_id:r0.request_id)
    in
    Alcotest.(check bool)
      "phase is Emitted(settled)"
      true
      (FR.equal_receipt_phase
         r2.phase
         (FR.Emitted
            { port = FR.Emit_settled
            ; evidence_revision_digest = stored.revision_digest
            }));
    let r2_retry =
      expect_ok
        "idempotent mark_emitted"
        (FR.mark_emitted ~masc_dir ~request_id:r0.request_id)
    in
    Alcotest.(check bool)
      "idempotent mark_emitted equal"
      true
      (FR.equal_receipt r2 r2_retry);
    ignore
      (expect_error
         "record_settled after Emitted refused"
         (FR.record_settled ~masc_dir ~request_id:r0.request_id ~evidence:ev));
    let after_emit =
      expect_ok
        "acquire after Emitted"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"patch-1"
           ~cable_id:"cable-delib"
           ~preset_slug:"council"
           ~subject_key:"goal:g-9"
           ~input_revision_digest:"sha-in-1")
    in
    match after_emit with
    | FR.Skip_already_emitted _ -> ()
    | FR.Admit_new_dispatch _ -> Alcotest.fail "must skip already emitted"
    | FR.Needs_signal_reemit _ -> Alcotest.fail "already emitted"
    | FR.Interrupted_during_prior_run _ -> Alcotest.fail "already emitted")

(* --- 4. Crash recovery scenarios --- *)

let test_recover_empty_dir () =
  with_temp_masc_dir (fun masc_dir ->
    let pending = expect_ok "recover missing dir" (FR.recover_all ~masc_dir) in
    Alcotest.(check int) "no pending items" 0 (List.length pending))

let test_recover_dispatched_without_evidence () =
  with_temp_masc_dir (fun masc_dir ->
    let admission =
      expect_ok
        "acquire"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"p-crash-1"
           ~cable_id:"c1"
           ~preset_slug:"council"
           ~subject_key:"task:101"
           ~input_revision_digest:"rev-101")
    in
    let (r : FR.receipt) =
      match admission with
      | FR.Admit_new_dispatch r -> r
      | FR.Skip_already_emitted _
      | FR.Needs_signal_reemit _
      | FR.Interrupted_during_prior_run _ -> Alcotest.fail "expected admit"
    in
    (* Drop Fs_compat atomic temp, .tmp, and .tmp.json orphans to verify recover_all skips them. *)
    write_raw_file
      (Filename.concat (FR.receipts_dir ~masc_dir) ".atomic_orphan.tmp")
      "{not valid json";
    write_raw_file
      (Filename.concat (FR.receipts_dir ~masc_dir) "orphan.tmp")
      "{not valid json";
    write_raw_file
      (Filename.concat (FR.receipts_dir ~masc_dir) "orphan.tmp.json")
      "{not valid json";
    let pending = expect_ok "recover_all" (FR.recover_all ~masc_dir) in
    Alcotest.(check int) "exactly 1 pending" 1 (List.length pending);
    let (item : FR.pending_emission) = List.hd pending in
    Alcotest.(check string) "request_id" r.FR.request_id item.FR.request_id;
    Alcotest.(check string) "fusion_run_id" r.FR.request_id item.FR.fusion_run_id;
    Alcotest.(check bool)
      "port is Emit_degraded"
      true
      (FR.equal_emit_port item.FR.port FR.Emit_degraded);
    let (ev : ES.stored_evidence) =
      expect_ok
        "stored degraded evidence"
        (ES.read_terminal
           ~masc_dir
           ~run_id:r.FR.request_id
           ~expected_digest:item.FR.evidence_revision_digest
           ())
    in
    Alcotest.(check bool)
      "body is Interrupted_unknown_outcome"
      true
      (ES.equal_terminal_body
         ev.ES.record.ES.body
         (ES.Degraded_terminal ES.Interrupted_unknown_outcome));
    ignore
      (expect_ok "mark_emitted" (FR.mark_emitted ~masc_dir ~request_id:r.request_id));
    let pending_after =
      expect_ok "recover_all after emit" (FR.recover_all ~masc_dir)
    in
    Alcotest.(check int) "0 pending after emit" 0 (List.length pending_after))

let test_recover_dispatched_with_prewritten_settled_evidence () =
  with_temp_masc_dir (fun masc_dir ->
    let admission =
      expect_ok
        "acquire"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"p-crash-2"
           ~cable_id:"c2"
           ~preset_slug:"council"
           ~subject_key:"task:202"
           ~input_revision_digest:"rev-202")
    in
    let (r : FR.receipt) =
      match admission with
      | FR.Admit_new_dispatch r -> r
      | FR.Skip_already_emitted _
      | FR.Needs_signal_reemit _
      | FR.Interrupted_during_prior_run _ -> Alcotest.fail "expected admit"
    in
    (* Simulate crash right after Fusion_evidence_store.write_terminal and before
       updating receipt from Dispatched to Terminal_pending_emit. *)
    let ev = sample_evidence ~answer_text:"computed before crash" () in
    let (pre_stored : ES.stored_evidence) =
      expect_ok
        "pre-write settled evidence"
        (ES.write_terminal
           ~masc_dir
           ES.
             { run_id = r.FR.request_id
             ; preset = r.FR.preset_slug
             ; target =
                 Patchbay_signal_target
                   { patch_id = r.FR.patch_id; cable_id = r.FR.cable_id }
             ; body = Settled_evidence ev
             })
    in
    let pending = expect_ok "recover_all" (FR.recover_all ~masc_dir) in
    Alcotest.(check int) "1 pending emission" 1 (List.length pending);
    let (item : FR.pending_emission) = List.hd pending in
    Alcotest.(check bool)
      "preserves Emit_settled"
      true
      (FR.equal_emit_port item.FR.port FR.Emit_settled);
    Alcotest.(check string)
      "preserves revision_digest"
      pre_stored.ES.revision_digest
      item.FR.evidence_revision_digest;
    let (reloaded_receipt : FR.receipt) =
      match
        expect_ok
          "read_receipt"
          (FR.read_receipt ~masc_dir ~request_id:r.FR.request_id)
      with
      | Some x -> x
      | None -> Alcotest.fail "expected receipt"
    in
    Alcotest.(check bool)
      "receipt promoted to Terminal_pending_emit(settled)"
      true
      (FR.equal_receipt_phase
         reloaded_receipt.FR.phase
         (FR.Terminal_pending_emit
            { port = FR.Emit_settled
            ; evidence_revision_digest = pre_stored.ES.revision_digest
            }));
    ignore
      (expect_ok "mark_emitted" (FR.mark_emitted ~masc_dir ~request_id:r.request_id));
    let done_pending = expect_ok "recover_all post-emit" (FR.recover_all ~masc_dir) in
    Alcotest.(check int) "empty after emit" 0 (List.length done_pending))

let test_recover_terminal_pending_emit_reemits_until_marked () =
  with_temp_masc_dir (fun masc_dir ->
    let r =
      match
        expect_ok
          "acquire"
          (FR.acquire_dispatch
             ~masc_dir
             ~patch_id:"p-crash-3"
             ~cable_id:"c3"
             ~preset_slug:"council"
             ~subject_key:"task:303"
             ~input_revision_digest:"rev-303")
      with
      | FR.Admit_new_dispatch r -> r
      | FR.Skip_already_emitted _
      | FR.Needs_signal_reemit _
      | FR.Interrupted_during_prior_run _ -> Alcotest.fail "expected admit"
    in
    let _, stored =
      expect_ok
        "record_settled"
        (FR.record_settled
           ~masc_dir
           ~request_id:r.request_id
           ~evidence:(sample_evidence ()))
    in
    let reacquire =
      expect_ok
        "acquire while Terminal_pending_emit"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"p-crash-3"
           ~cable_id:"c3"
           ~preset_slug:"council"
           ~subject_key:"task:303"
           ~input_revision_digest:"rev-303")
    in
    (match reacquire with
     | FR.Needs_signal_reemit { port; evidence_revision_digest; _ } ->
       Alcotest.(check bool)
         "reemit port settled"
         true
         (FR.equal_emit_port port FR.Emit_settled);
       Alcotest.(check string)
         "reemit digest matches"
         stored.revision_digest
         evidence_revision_digest
     | FR.Admit_new_dispatch _
     | FR.Skip_already_emitted _
     | FR.Interrupted_during_prior_run _ ->
       Alcotest.fail "expected Needs_signal_reemit");
    let first_scan = expect_ok "first scan" (FR.recover_all ~masc_dir) in
    let second_scan = expect_ok "second scan" (FR.recover_all ~masc_dir) in
    Alcotest.(check int) "first scan has 1" 1 (List.length first_scan);
    Alcotest.(check int) "second scan still has 1" 1 (List.length second_scan);
    Alcotest.(check bool)
      "identical pending emission"
      true
      (FR.equal_pending_emission (List.hd first_scan) (List.hd second_scan));
    ignore
      (expect_ok "mark_emitted" (FR.mark_emitted ~masc_dir ~request_id:r.request_id));
    let third_scan = expect_ok "third scan" (FR.recover_all ~masc_dir) in
    Alcotest.(check int) "cleared after mark_emitted" 0 (List.length third_scan))

(* --- 5. Sample & Hold ledger tests --- *)

let test_sample_hold_ledger () =
  let l0 = FR.empty_sample_hold in
  Alcotest.(check int) "starts empty" 0 (FR.sample_hold_size l0);
  let targets =
    [ (FR.Sh_keeper, "c-keeper")
    ; (FR.Sh_group, "c-group")
    ; (FR.Sh_addon, "c-addon")
    ; (FR.Sh_fusion, "c-fusion")
    ]
  in
  let l1 =
    List.fold_left
      (fun acc (target, cable_id) ->
         match
           expect_ok
             ("first forward " ^ cable_id)
             (FR.evaluate_sample_hold
                acc
                ~target
                ~patch_id:"p1"
                ~cable_id
                ~subject_key:"task:1"
                ~revision_digest:"dig-v1")
         with
         | FR.Forward_and_latch next -> next
         | FR.Suppress_duplicate_stalled ->
           Alcotest.fail ("unexpected suppress for " ^ cable_id))
      l0
      targets
  in
  Alcotest.(check int) "4 latched cables" 4 (FR.sample_hold_size l1);
  (* Duplicate digest on each cable is suppressed. *)
  List.iter
    (fun (target, cable_id) ->
       match
         expect_ok
           ("dup suppress " ^ cable_id)
           (FR.evaluate_sample_hold
              l1
              ~target
              ~patch_id:"p1"
              ~cable_id
              ~subject_key:"task:1"
              ~revision_digest:"dig-v1")
       with
       | FR.Suppress_duplicate_stalled -> ()
       | FR.Forward_and_latch _ ->
         Alcotest.fail ("expected duplicate suppression for " ^ cable_id))
    targets;
  (* Distinct revision_digest on Sh_fusion advances and latches. *)
  let l2 =
    match
      expect_ok
        "advance fusion digest"
        (FR.evaluate_sample_hold
           l1
           ~target:FR.Sh_fusion
           ~patch_id:"p1"
           ~cable_id:"c-fusion"
           ~subject_key:"task:1"
           ~revision_digest:"dig-v2")
    with
    | FR.Forward_and_latch next -> next
    | FR.Suppress_duplicate_stalled -> Alcotest.fail "expected advance"
  in
  (* Distinct cable with same digest dig-v1 forwards cleanly. *)
  let l3 =
    match
      expect_ok
        "distinct fusion cable forwards"
        (FR.evaluate_sample_hold
           l2
           ~target:FR.Sh_fusion
           ~patch_id:"p1"
           ~cable_id:"c-fusion-2"
           ~subject_key:"task:1"
           ~revision_digest:"dig-v1")
    with
    | FR.Forward_and_latch next -> next
    | FR.Suppress_duplicate_stalled ->
      Alcotest.fail "distinct cable must forward"
  in
  Alcotest.(check int) "5 latched cables" 5 (FR.sample_hold_size l3);
  let json = FR.sample_hold_to_yojson l3 in
  let decoded = expect_ok "sample_hold roundtrip" (FR.sample_hold_of_yojson json) in
  Alcotest.(check int) "decoded size" 5 (FR.sample_hold_size decoded);
  (match
     FR.sample_hold_digest_opt
       decoded
       ~patch_id:"p1"
       ~cable_id:"c-fusion"
       ~subject_key:"task:1"
   with
   | Some (t, d) ->
     Alcotest.(check bool)
       "target is Sh_fusion"
       true
       (FR.equal_sample_hold_target t FR.Sh_fusion);
     Alcotest.(check string) "digest is dig-v2" "dig-v2" d
   | None -> Alcotest.fail "missing decoded fusion entry");
  (* Unknown JSON key and duplicate entry rejected. *)
  let bad_json =
    match json with
    | `Assoc fields -> `Assoc (("extra", `Int 1) :: fields)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      Alcotest.fail "expected object"
  in
  ignore (expect_error "extra key rejected" (FR.sample_hold_of_yojson bad_json));
  let dup_entry =
    `Assoc
      [ ("target", `String "fusion")
      ; ("patch_id", `String "p1")
      ; ("cable_id", `String "c1")
      ; ("subject_key", `String "s1")
      ; ("revision_digest", `String "d1")
      ]
  in
  let dup_ledger =
    `Assoc
      [ ("schema_version", `Int FR.schema_version)
      ; ("entries", `List [ dup_entry; dup_entry ])
      ]
  in
  ignore
    (expect_error "duplicate entry rejected" (FR.sample_hold_of_yojson dup_ledger));
  ignore
    (expect_error
       "blank digest rejected"
       (FR.evaluate_sample_hold
          l3
          ~target:FR.Sh_fusion
          ~patch_id:"p1"
          ~cable_id:"c-fusion"
          ~subject_key:"task:1"
          ~revision_digest:"  "))

let test_prior_queued_receipt_preserves_its_actual_source () =
  with_temp_masc_dir (fun masc_dir ->
    let event : Patchbay_signal.trigger_envelope = {event_id="original-event";
      source=Patchbay_first_class.Mod_tasks;subject_key="task-original";
      fact=Patchbay_signal.Task_submitted;refs=[];actor=None;
      causes=[{root_event_id="original-root";revision_digest="original-revision";visits=[]}]} in
    let row = expect_ok "enqueue" (FR.enqueue ~masc_dir ~patch_id:"p" ~cable_id:"c"
      ~preset_slug:"review" ~subject_key:event.subject_key ~input_revision_digest:"input"
      ~inputs:[] ~event) |> Option.get in
    let old_json = match FR.receipt_to_yojson row with
      | `Assoc fields -> `Assoc (List.remove_assoc "source_event" fields)
      | _ -> Alcotest.fail "receipt is not an object" in
    let restored = expect_ok "read existing v1 queued" (FR.receipt_of_yojson old_json) in
    Alcotest.(check bool) "only the event actually stored in the queue supplies provenance" true
      (restored.source_event=Some event);
    let invalid = match old_json with `Assoc fields -> `Assoc (("source_event",`Null)::fields)
      | _ -> assert false in
    ignore (expect_error "malformed explicit source is not absent" (FR.receipt_of_yojson invalid)))

let () =
  Alcotest.run
    "patchbay_fusion"
    [ ( "fusion_evidence_store"
      , [ Alcotest.test_case
            "settled evidence roundtrip"
            `Quick
            test_settled_evidence_roundtrip
        ; Alcotest.test_case
            "all 6 degrade reasons roundtrip"
            `Quick
            test_all_degrade_reasons_roundtrip
        ; Alcotest.test_case
            "immutability, digest, closed JSON, run_id validation"
            `Quick
            test_evidence_immutability_and_validation
        ] )
    ; ( "request_id_and_invocation"
      , [ Alcotest.test_case
            "deterministic injective request_id and invocation invariants"
            `Quick
            test_request_id_and_invocation
        ] )
    ; ( "receipt_fsm"
      , [ Alcotest.test_case
            "3-phase lifecycle and illegal transition rejection"
            `Quick
            test_three_phase_lifecycle
        ; Alcotest.test_case "existing v1 queued source is retained without invention" `Quick
            test_prior_queued_receipt_preserves_its_actual_source
        ] )
    ; ( "crash_recovery"
      , [ Alcotest.test_case
            "missing receipts dir returns empty list"
            `Quick
            test_recover_empty_dir
        ; Alcotest.test_case
            "Dispatched without evidence becomes Interrupted_unknown_outcome"
            `Quick
            test_recover_dispatched_without_evidence
        ; Alcotest.test_case
            "Dispatched with pre-written Settled_evidence preserves settled"
            `Quick
            test_recover_dispatched_with_prewritten_settled_evidence
        ; Alcotest.test_case
            "Terminal_pending_emit re-emits until mark_emitted"
            `Quick
            test_recover_terminal_pending_emit_reemits_until_marked
        ] )
    ; ( "sample_hold"
      , [ Alcotest.test_case
            "per-cable latch across keeper/group/addon/fusion and JSON roundtrip"
            `Quick
            test_sample_hold_ledger
        ] )
    ]
