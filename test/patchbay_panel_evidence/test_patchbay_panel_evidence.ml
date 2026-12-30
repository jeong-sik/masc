module ES = Panel_evidence_store
module FR = Patchbay_panel_receipt

(* The time every end in these tests is recorded at. *)
let test_now = 1_765_700_000.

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
         "masc-patchbay-panel-test-%d-%d"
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

let sample_synthesis answer_text : Panel_types.judge_synthesis =
  Panel_types.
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
  : Panel_types.deliberation_evidence
  =
  let synth = sample_synthesis answer_text in
  let panel_usage : Panel_types.usage =
    Panel_types.reported_usage ~input:120 ~output:45
  in
  let judge_usage : Panel_types.usage =
    Panel_types.reported_usage ~input:200 ~output:60
  in
  Panel_types.
    { question = "Should patchbay gate panel with a 3-phase receipt?"
    ; panel =
        [ Answered { model = "model-a"; answer = "yes"; usage = panel_usage }
        ; Answered { model = "model-b"; answer = "yes"; usage = panel_usage }
        ]
    ; output = Returned (Judge_seat (Comparison "summary"))
    ; judges =
        [ Synthesized { role = Comparison "summary"; synthesis = synth; usage = judge_usage }
        ]
    ; panel_usage = Panel_types.add_usage panel_usage panel_usage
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

(* --- 1. Panel_evidence_store tests --- *)

let read_selected render ~masc_dir ~run_id ~expected_digest =
  Result.bind (ES.read_terminal ~masc_dir ~run_id ~expected_digest ())
    (fun (stored:ES.stored_evidence) -> render stored.record.body)

let read_delivery_text = read_selected ES.selected_text
let read_delivery_result = read_selected ES.selected_json

let test_settled_evidence_roundtrip () =
  with_temp_masc_dir (fun masc_dir ->
    let record : ES.terminal_record =
      ES.
        { run_id = "patchbay-panel:settled-01"
        ; preset = "review-panel"
        ; target =
            Patchbay_signal_target
              { patch_id = "patch-alpha"; cable_id = "cable-1" }
        ; body = Run_evidence (sample_evidence ())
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
      (Agent_core_sha256.hex stored.ES.canonical_json)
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
      (record = loaded.ES.record);
    Alcotest.(check string)
      "loaded digest equals"
      stored.ES.revision_digest
      loaded.ES.revision_digest;
    let delivered = read_delivery_result ~masc_dir ~run_id:record.run_id
        ~expected_digest:stored.revision_digest |> expect_ok "read the published judgement" in
    let answer = "adopt RFC 2.4" in
    Alcotest.(check bool) "only the final answer and decision are published" true
      (delivered = `Assoc ["outcome", `String "settled";
                           "decision", `Assoc ["kind", `String "answer"; "answer", `String answer];
                           "resolved_answer", `String answer]);
    ignore (read_delivery_result ~masc_dir ~run_id:record.run_id ~expected_digest:"unrelated"
            |> expect_error "different evidence cannot be substituted");
    Alcotest.(check string) "a Keeper is told the same answer and nothing else of the evidence"
      answer
      (read_delivery_text ~masc_dir ~run_id:record.run_id
         ~expected_digest:stored.revision_digest |> expect_ok "read the answer as text");
    ignore (read_delivery_text ~masc_dir ~run_id:record.run_id ~expected_digest:"unrelated"
            |> expect_error "the text is read at the pointer's digest too"))

let test_explicit_outputs () =
  let module T = Panel_types in
  with_temp_masc_dir (fun masc_dir ->
    let example = sample_evidence () in
    let record run_id evidence : ES.terminal_record =
      {run_id; preset="review"; target=ES.Patchbay_signal_target {patch_id="p"; cable_id="review"};
       body=ES.Run_evidence evidence} in
    let deliver run_id evidence =
      let stored = ES.write_terminal ~masc_dir (record run_id evidence) |> expect_ok "write" in
      let expected_digest = stored.revision_digest in
      read_delivery_result ~masc_dir ~run_id ~expected_digest |> expect_ok "JSON",
      read_delivery_text ~masc_dir ~run_id ~expected_digest |> expect_ok "Keeper text" in
    let model = T.Panel_seat "model-b" and comparison = T.Judge_seat (T.Comparison "summary") in
    let raw, text = deliver "model" {example with output=T.Returned model} in
    Alcotest.(check bool) "a comparison elsewhere cannot add a decision" true
      (raw = `Assoc ["outcome", `String "settled"; "resolved_answer", `String "yes"]);
    Alcotest.(check string) "only the selected model" "yes" text;
    let collection ?(missing=[]) responses = T.Collected {responses; missing} in
    let batch, text = deliver "mixed" {example with output=collection [comparison; model]} in
    let responses = `List [
      `Assoc ["id", `String "summary"; "answer", `String "adopt RFC 2.4";
              "decision", `Assoc ["kind", `String "answer"; "answer", `String "adopt RFC 2.4"]];
      `Assoc ["id", `String "model-b"; "answer", `String "yes"]] in
    let check_delivery missing_count batch text =
      let fields = ["responses", responses; "missing_count", `Int missing_count] in
      Alcotest.(check bool) "only the selected responses and direct omission count" true
        (Yojson.Safe.equal batch (`Assoc (("outcome", `String "settled") :: fields)));
      Alcotest.(check bool) "same ordered values and count to a Keeper" true
        (Yojson.Safe.equal (`Assoc fields) (Yojson.Safe.from_string text))
    in
    check_delivery 0 batch text;
    let lost = T.Panel_seat "unavailable" in
    let missing : T.missing_input = {input_id="unavailable"; blocked_by=Failed_input lost} in
    let panel = T.Failed {failed_model="unavailable"; reason=Provider_error "private";
                          usage=T.unreported_usage} :: example.panel in
    let partial = {example with panel; panel_usage=T.panel_total panel;
                             output=collection ~missing:[missing] [comparison; model]} in
    let batch, text = deliver "partial" partial in
    check_delivery 1 batch text;
    let deferred = {(sample_synthesis "") with
      decision=Insufficient {missing_for_decision=["an observation"]}} in
    let _, text = deliver "insufficient" {example with
      judges = [Synthesized {role=Comparison "summary"; synthesis=deferred; usage=example.judge_usage}]} in
    Alcotest.(check string) "deferral carries its reason" "Missing: an observation" text;
    let invalid evidence =
      let record = record "bad" evidence in
      ignore (ES.write_terminal ~masc_dir record |> expect_error "refuse invalid output at write");
      ignore (ES.terminal_record_to_yojson record |> ES.terminal_record_of_yojson
              |> expect_error "refuse invalid persisted output at read") in
    List.iter (fun output -> invalid {example with output})
      [collection []; collection [model; model]; collection ~missing:[missing] [model];
       T.Returned (T.Panel_seat "summary");
       T.Returned (T.Panel_seat "missing"); T.Blocked (T.Failed_input model);
       T.Blocked (T.Failed_input (T.Panel_seat "gone"));
       T.Blocked (T.Too_few_inputs {collector="model-b"; shortage=T.No_panel_answers {total=2}})];
    List.iter (fun missing -> invalid {partial with output=collection ~missing [model]})
      [[missing; missing]; [{missing with input_id="model-a"}];
       [{missing with input_id="model-b"}]; [{missing with blocked_by=Failed_input comparison}]];
    invalid {example with panel_usage=T.empty_usage};
    invalid {example with judge_usage=T.unreported_usage};
    let duplicate = example.panel @ example.panel in
    invalid {example with panel=duplicate; panel_usage=T.panel_total duplicate};
    let failed = [T.Failed {failed_model="model-b"; reason=T.Timeout; usage=example.panel_usage}] in
    invalid {example with panel=failed; output=T.Returned model})

let test_all_degrade_reasons_roundtrip () =
  with_temp_masc_dir (fun masc_dir ->
    let reasons =
      [ ( "invalid", ES.Invalid_seat_graph "missing input" )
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
         let run_id = "patchbay-panel:deg-" ^ tag in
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
         let published = read_delivery_result ~masc_dir ~run_id ~expected_digest:stored.revision_digest
             |> expect_ok ("read recipient result " ^ tag) in
         Alcotest.(check bool) ("delivered a typed failure " ^ tag) true
           (Yojson.Safe.Util.member "outcome" published = `String "degraded");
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
           (record = loaded.record))
      reasons)

let test_blocked_output_recovery () =
  let module T = Panel_types in
  let cases : (string * T.blocked_cause * string) list =
    [ "failed", Call_failed (Provider_error "private"), "model_call_failed cause=provider_error"
    ; "timeout", Comparison_failed Timeout, "judge_failed_terminal cause=timeout"
    ; "parse", Comparison_failed (Parse_error "private"), "judge_failed_terminal cause=parse_error"
    ; "empty", Collection_shortfall (No_panel_answers {total=2}),
      "panel_quorum_skipped cause=no_panel_answers total=2"
    ; "short", Collection_shortfall (Quorum_shortfall {answered=1;required=2}),
      "panel_quorum_skipped cause=quorum_shortfall answered=1 required=2" ] in
  List.iter (fun (event_id, cause, public) ->
    with_temp_masc_dir (fun masc_dir ->
      let preset = "review" and patch_id = "p" and cable_id = "in" in
      let request_id =
        match FR.acquire_dispatch ~masc_dir ~patch_id ~cable_id ~preset_slug:preset
                ~subject_key:"subject" ~event_id |> expect_ok "dispatch" with
        | FR.Admit_new_dispatch receipt -> receipt.request_id
        | _ -> Alcotest.fail "fresh dispatch required" in
      let before = sample_evidence () in
      let evidence = match cause with
        | T.Call_failed reason ->
            let failed_model = "attempt" in
            let panel = T.Failed {failed_model;reason;usage=T.unreported_usage} :: before.panel in
            {before with panel; panel_usage=T.panel_total panel;
                         output=T.Blocked (T.Failed_input (T.Panel_seat failed_model))}
        | T.Comparison_failed failure ->
            let failed_role = T.Comparison "attempt" in
            let judges = T.Judge_failed {failed_role;failure;usage=T.unreported_usage} :: before.judges in
            {before with judges; judge_usage=T.judge_total judges;
                         output=T.Blocked (T.Failed_input (T.Judge_seat failed_role))}
        | T.Collection_shortfall shortage ->
            {before with output=T.Blocked (T.Too_few_inputs {collector="inputs";shortage})} in
      let body = ES.Run_evidence evidence in
      let receipt, stored = FR.record_terminal ~masc_dir ~now:test_now ~request_id ~body
          |> expect_ok "retain blocked execution" in
      let expected_digest = stored.revision_digest in
      (match receipt.phase with
       | FR.Terminal_pending_emit {port=FR.Emit_degraded; _} -> ()
       | _ -> Alcotest.fail "create a degraded receipt from the blocked output");
      let actual = ES.read_terminal ~masc_dir ~run_id:request_id ~expected_digest ()
        |> expect_ok "read blocked execution" in
      Alcotest.(check bool) "all prior observations remain available for audit" true
        (actual.record.body = body);
      let text = read_delivery_text ~masc_dir ~run_id:request_id ~expected_digest
          |> expect_ok "blocked delivery" in
      Alcotest.(check string) "only the public cause is sent" ("Degraded: " ^ public) text;
      let json = read_delivery_result ~masc_dir ~run_id:request_id ~expected_digest
          |> expect_ok "blocked receiver" in
      Alcotest.(check bool) "no earlier answer is sent" true
        (match json with
         | `Assoc ["outcome", `String "degraded"; "reason", `Assoc fields] ->
             List.for_all (fun (key, _) -> List.mem key ["kind";"cause";"total";"answered";"required"]) fields
         | _ -> false);
      ignore (FR.mark_emitted ~masc_dir ~request_id |> expect_ok "mark emitted")))
    cases

let test_evidence_immutability_and_validation () =
  with_temp_masc_dir (fun masc_dir ->
    let record1 : ES.terminal_record =
      { run_id = "patchbay-panel:immut-1"
      ; preset = "review"
      ; target =
          ES.Patchbay_signal_target { patch_id = "p1"; cable_id = "c1" }
      ; body = ES.Run_evidence (sample_evidence ~answer_text:"v1" ())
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
        body = ES.Run_evidence (sample_evidence ~answer_text:"v2" ())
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
        [ ("kind", `String "interrupted_unknown_outcome")
        ; ("kind", `String "interrupted_unknown_outcome")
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
        (ES.read_terminal_opt ~masc_dir ~run_id:"patchbay-panel:absent" ())
    in
    Alcotest.(check bool) "missing is None" true (Option.is_none missing);
    ignore
      (expect_error
         "missing read_terminal errors"
         (ES.read_terminal ~masc_dir ~run_id:"patchbay-panel:absent" ())))

(* --- 2. Request ID tests --- *)

let test_request_id () =
  let id1 =
    expect_ok
      "id1"
      (FR.make_request_id
         ~patch_id:"ab"
         ~cable_id:"c"
         ~preset_slug:"council"
         ~subject_key:"task:1"
         ~event_id:"rev-1")
  in
  let id1_repeat =
    expect_ok
      "id1 repeat"
      (FR.make_request_id
         ~patch_id:"ab"
         ~cable_id:"c"
         ~preset_slug:"council"
         ~subject_key:"task:1"
         ~event_id:"rev-1")
  in
  let id2 =
    expect_ok
      "id2"
      (FR.make_request_id
         ~patch_id:"a"
         ~cable_id:"bc"
         ~preset_slug:"council"
         ~subject_key:"task:1"
         ~event_id:"rev-1")
  in
  Alcotest.(check string) "deterministic request_id" id1 id1_repeat;
  Alcotest.(check bool)
    "prefix patchbay-panel:"
    true
    (String.starts_with ~prefix:FR.request_id_prefix id1);
  Alcotest.(check int) "request_id length" (String.length FR.request_id_prefix + 64)
    (String.length id1);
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
    "exact framing"
    "2:ab1:c"
    (String_util.length_prefixed [ "ab"; "c" ]);
  ignore
    (expect_error
       "blank patch_id rejected"
       (FR.make_request_id
          ~patch_id:"   "
          ~cable_id:"c"
          ~preset_slug:"council"
          ~subject_key:"task:1"
          ~event_id:"rev-1"))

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
           ~event_id:"sha-in-1")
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
      (r0.FR.phase = FR.Dispatched);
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
           ~event_id:"sha-in-1")
    in
    (match dup_while_dispatched with
     | FR.Interrupted_during_prior_run _ -> ()
     | FR.Admit_new_dispatch _ -> Alcotest.fail "must not re-admit Dispatched"
     | FR.Skip_already_emitted _ -> Alcotest.fail "not emitted yet"
     | FR.Needs_signal_reemit _ -> Alcotest.fail "not terminal yet");
    let ev = sample_evidence () in
    let r1, stored =
      expect_ok
        "record_terminal"
        (FR.record_terminal ~masc_dir ~now:test_now ~request_id:r0.request_id ~body:(ES.Run_evidence ev))
    in
    Alcotest.(check bool)
      "phase is Terminal_pending_emit(settled)"
      true
      (r1.phase
         = (FR.Terminal_pending_emit
            { port = FR.Emit_settled
            ; evidence_revision_digest = stored.revision_digest
            ; ended_at = test_now
            }));
    (* Recorded again later, the end keeps the time it was first recorded. *)
    let r1_retry, _ =
      expect_ok
        "idempotent record_terminal"
        (FR.record_terminal ~masc_dir ~now:(test_now +. 100.) ~request_id:r0.request_id ~body:(ES.Run_evidence ev))
    in
    Alcotest.(check bool)
      "idempotent receipt equal"
      true
      (r1 = r1_retry);
    ignore
      (expect_error
         "a conflicting failure after a settled result is refused"
         (FR.record_terminal
            ~masc_dir
            ~now:test_now
            ~request_id:r0.request_id
            ~body:(ES.Degraded_terminal ES.Interrupted_unknown_outcome)));
    let r2 =
      expect_ok
        "mark_emitted"
        (FR.mark_emitted ~masc_dir ~request_id:r0.request_id)
    in
    Alcotest.(check bool)
      "phase is Emitted(settled)"
      true
      (r2.phase
         = (FR.Emitted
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
      (r2 = r2_retry);
    ignore
      (expect_error
         "record_terminal after Emitted refused"
         (FR.record_terminal ~masc_dir ~now:test_now ~request_id:r0.request_id ~body:(ES.Run_evidence ev)));
    let after_emit =
      expect_ok
        "acquire after Emitted"
        (FR.acquire_dispatch
           ~masc_dir
           ~patch_id:"patch-1"
           ~cable_id:"cable-delib"
           ~preset_slug:"council"
           ~subject_key:"goal:g-9"
           ~event_id:"sha-in-1")
    in
    match after_emit with
    | FR.Skip_already_emitted _ -> ()
    | FR.Admit_new_dispatch _ -> Alcotest.fail "must skip already emitted"
    | FR.Needs_signal_reemit _ -> Alcotest.fail "already emitted"
    | FR.Interrupted_during_prior_run _ -> Alcotest.fail "already emitted")

(* --- 4. Crash recovery scenarios --- *)

let test_recover_empty_dir () =
  with_temp_masc_dir (fun masc_dir ->
    let pending = (expect_ok "recover missing dir" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed in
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
           ~event_id:"rev-101")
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
    (* A receipt that does not parse is listed, and the scan goes on. *)
    let broken = String.make 64 '0' in
    write_raw_file
      (Filename.concat (FR.receipts_dir ~masc_dir) (broken ^ ".json"))
      "{not valid json";
    let scan = expect_ok "recover_all" (FR.recover_all ~masc_dir ~now:test_now) in
    Alcotest.(check (list string))
      "the broken receipt is listed"
      [ "patchbay-panel:" ^ broken ]
      (List.map fst scan.FR.unread);
    let pending = scan.FR.owed in
    Alcotest.(check int) "exactly 1 pending" 1 (List.length pending);
    let (item : FR.pending_emission) = List.hd pending in
    Alcotest.(check string) "request_id" r.FR.request_id item.FR.request_id;
    Alcotest.(check string) "panel_run_id" r.FR.request_id item.FR.panel_run_id;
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
      (ev.ES.record.ES.body
         = (ES.Degraded_terminal ES.Interrupted_unknown_outcome));
    ignore
      (expect_ok "mark_emitted" (FR.mark_emitted ~masc_dir ~request_id:r.request_id));
    let pending_after =
      (expect_ok "recover_all after emit" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed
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
           ~event_id:"rev-202")
    in
    let (r : FR.receipt) =
      match admission with
      | FR.Admit_new_dispatch r -> r
      | FR.Skip_already_emitted _
      | FR.Needs_signal_reemit _
      | FR.Interrupted_during_prior_run _ -> Alcotest.fail "expected admit"
    in
    (* Simulate crash right after Panel_evidence_store.write_terminal and before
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
             ; body = Run_evidence ev
             })
    in
    let pending = (expect_ok "recover_all" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed in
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
      (reloaded_receipt.FR.phase
         = (FR.Terminal_pending_emit
            { port = FR.Emit_settled
            ; evidence_revision_digest = pre_stored.ES.revision_digest
            ; ended_at = test_now
            }));
    let again = expect_ok "recover pending" (FR.recover_all ~masc_dir ~now:test_now) in
    Alcotest.(check int) "pending signal remains deliverable" 1 (List.length again.owed);
    let digest = (List.hd again.owed).FR.evidence_revision_digest in
    let delivery = expect_ok "consume the original" (read_delivery_result
        ~masc_dir ~run_id:r.request_id ~expected_digest:digest) in
    let answer = "computed before crash" in
    Alcotest.(check bool) "original answer and decision" true
      (delivery = `Assoc ["outcome", `String "settled";
                          "decision", `Assoc ["kind",`String "answer"; "answer",`String answer];
                          "resolved_answer", `String answer]);
    Alcotest.(check bool) "a different digest cannot deliver" true
      (Result.is_error (read_delivery_result ~masc_dir ~run_id:r.request_id ~expected_digest:"other"));
    ignore
      (expect_ok "mark_emitted" (FR.mark_emitted ~masc_dir ~request_id:r.request_id));
    let done_pending = (expect_ok "recover_all post-emit" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed in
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
             ~event_id:"rev-303")
      with
      | FR.Admit_new_dispatch r -> r
      | FR.Skip_already_emitted _
      | FR.Needs_signal_reemit _
      | FR.Interrupted_during_prior_run _ -> Alcotest.fail "expected admit"
    in
    let _, stored =
      expect_ok
        "record_terminal"
        (FR.record_terminal
           ~masc_dir
           ~now:test_now
           ~request_id:r.request_id
           ~body:(ES.Run_evidence (sample_evidence ())))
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
           ~event_id:"rev-303")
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
    let first_scan = (expect_ok "first scan" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed in
    let second_scan = (expect_ok "second scan" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed in
    Alcotest.(check int) "first scan has 1" 1 (List.length first_scan);
    Alcotest.(check int) "second scan still has 1" 1 (List.length second_scan);
    Alcotest.(check bool)
      "identical pending emission"
      true
      ((List.hd first_scan) = (List.hd second_scan));
    ignore
      (expect_ok "mark_emitted" (FR.mark_emitted ~masc_dir ~request_id:r.request_id));
    let third_scan = (expect_ok "third scan" (FR.recover_all ~masc_dir ~now:test_now)).FR.owed in
    Alcotest.(check int) "cleared after mark_emitted" 0 (List.length third_scan))

let () =
  Alcotest.run
    "patchbay_panel"
    [ ( "panel_evidence_store"
      , [ Alcotest.test_case
            "settled evidence roundtrip"
            `Quick
            test_settled_evidence_roundtrip
        ; Alcotest.test_case "select one or many confirmed outputs" `Quick test_explicit_outputs
        ; Alcotest.test_case "record blocked calls privately and deliver the cause"
            `Quick test_blocked_output_recovery
        ; Alcotest.test_case
            "all 6 degrade reasons roundtrip"
            `Quick
            test_all_degrade_reasons_roundtrip
        ; Alcotest.test_case
            "immutability, digest, closed JSON, run_id validation"
            `Quick
            test_evidence_immutability_and_validation
        ] )
    ; ( "request_id"
      , [ Alcotest.test_case
            "deterministic injective request_id"
            `Quick
            test_request_id
        ] )
    ; ( "receipt_fsm"
      , [ Alcotest.test_case
            "3-phase lifecycle and illegal transition rejection"
            `Quick
            test_three_phase_lifecycle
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
            "Dispatched with pre-written Run_evidence preserves settled"
            `Quick
            test_recover_dispatched_with_prewritten_settled_evidence
        ; Alcotest.test_case
            "Terminal_pending_emit re-emits until mark_emitted"
            `Quick
            test_recover_terminal_pending_emit_reemits_until_marked
        ] )
    ]
