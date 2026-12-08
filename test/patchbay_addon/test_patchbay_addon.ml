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

(* --- 2. Request ID shape & colon-free receipt path --- *)

(* The engine makes the request id (RFC rule 2); these stand in for one. *)
let request_id_of_char c = AC.request_id_prefix ^ String.make 64 c

let test_request_id_and_receipt_path () =
  with_temp_masc_dir (fun masc_dir ->
    Alcotest.(check string) "prefix of RFC rule 2" "patchbay:" AC.request_id_prefix;
    let id1 = request_id_of_char 'a' in
    Alcotest.(check string)
      "hex stem"
      (String.make 64 'a')
      (expect_ok "hex stem" (AC.hex_digest_of_request_id id1));
    let path = expect_ok "receipt_path" (AC.receipt_path ~masc_dir ~request_id:id1) in
    let base = Filename.basename path in
    Alcotest.(check int) "basename is <64-hex>.json" 69 (String.length base);
    Alcotest.(check bool) "no colon in filename" false (String.contains base ':');
    ignore
      (expect_error
         "uppercase hex rejected"
         (AC.hex_digest_of_request_id (AC.request_id_prefix ^ String.make 64 'A')));
    ignore
      (expect_error
         "another prefix rejected"
         (AC.hex_digest_of_request_id ("patchbay-addon:" ^ String.make 64 'a')));
    ignore
      (expect_error
         "short digest rejected"
         (AC.hex_digest_of_request_id (AC.request_id_prefix ^ String.make 63 'a'))))

(* --- 3. Exact Lane_addon_runtime wire protocol --- *)

let acquire_receipt
    ~masc_dir
    ~request_id
    ?(cable_id = "c-verify")
    ?(instance_id = "inst-a")
    ?(subject_key = "task-7")
    ()
  =
  AC.acquire_dispatch
    ~masc_dir
    ~request_id
    ~patch_id:"p-chain"
    ~cable_id
    ~run_id:"run-1"
    ~installation_id:"judge"
    ~instance_id
    ~action_id:"verify"
    ~subject_key
    ~input_revision_digest:"rev-1"

let admit label admission =
  match expect_ok label admission with
  | AC.Admit_prepare r -> r
  | AC.Already_in_flight _
  | AC.Pending_terminal_settlement _
  | AC.Skip_already_emitted _ -> Alcotest.failf "%s: expected Admit_prepare" label

let assoc_fields label (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields -> fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Alcotest.failf "%s: expected object" label

let string_member label fields key =
  match List.assoc_opt key fields with
  | Some (`String value) -> value
  | Some _ | None -> Alcotest.failf "%s: expected string member %s" label key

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
  let req_id = request_id_of_char 'c' in
  let task_ref : AC.payload_ref =
    AC.{ kind = FC.Task_ref; id = "task-7"; revision_digest = "rev-7" }
  in
  with_temp_masc_dir (fun masc_dir ->
    let (receipt : AC.chain_receipt) =
      admit "acquire for wire" (acquire_receipt ~masc_dir ~request_id:req_id ())
    in
    let act_fields =
      assoc_fields
        "Act"
        (expect_ok
           "build_act_request"
           (AC.build_act_request ~receipt ~source_event_id:"evt-42" ~refs:[ task_ref ]))
    in
    Alcotest.(check (list string))
      "4 closed Act keys"
      [ "instance_id"; "expected_incarnation"; "request_id"; "action" ]
      (List.map fst act_fields);
    Alcotest.(check string)
      "Act goes to the receipt's instance"
      "inst-a"
      (string_member "Act" act_fields "instance_id");
    Alcotest.(check string)
      "expected_incarnation equals instance_id"
      "inst-a"
      (string_member "Act" act_fields "expected_incarnation");
    Alcotest.(check string)
      "request_id forwarded verbatim"
      req_id
      (string_member "Act" act_fields "request_id");
    let action_fields =
      match List.assoc_opt "action" act_fields with
      | Some action -> assoc_fields "Act.action" action
      | None -> Alcotest.fail "Act has no action"
    in
    Alcotest.(check (list string))
      "standard action body members"
      [ "action_id"; "refs"; "subject_key"; "source_event_id"; "patch_id"; "cable_id" ]
      (List.map fst action_fields);
    Alcotest.(check string)
      "action_id"
      "verify"
      (string_member "action" action_fields "action_id");
    Alcotest.(check string)
      "subject_key"
      "task-7"
      (string_member "action" action_fields "subject_key");
    Alcotest.(check string)
      "source_event_id"
      "evt-42"
      (string_member "action" action_fields "source_event_id");
    Alcotest.(check string)
      "patch_id"
      "p-chain"
      (string_member "action" action_fields "patch_id");
    Alcotest.(check string)
      "cable_id"
      "c-verify"
      (string_member "action" action_fields "cable_id");
    (match List.assoc_opt "refs" action_fields with
     | Some (`List [ ref_json ]) ->
       let decoded = expect_ok "ref decode" (AC.payload_ref_of_yojson ref_json) in
       Alcotest.(check bool) "ref is the pointer" true (AC.equal_payload_ref task_ref decoded)
     | Some _ | None -> Alcotest.fail "expected one ref");
    ignore
      (expect_error
         "blank source_event_id rejected"
         (AC.build_act_request ~receipt ~source_event_id:" " ~refs:[ task_ref ]));
    let status_fields =
      assoc_fields "Action_status" (AC.build_action_status_request ~receipt)
    in
    Alcotest.(check (list string))
      "2 closed Action_status keys"
      [ "instance_id"; "request_id" ]
      (List.map fst status_fields);
    Alcotest.(check string)
      "status asks the receipt's instance"
      "inst-a"
      (string_member "Action_status" status_fields "instance_id"));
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
             ())));
  ignore
    (expect_error
       "another instance's receipt rejected"
       (AC.decode_lane_action_receipt
          ~expected_instance_id:"inst-a"
          ~expected_request_id:req_id
          (make_lane_receipt_json ~instance_id:"inst-b" ~request_id:req_id ~state:"queued" ())))

(* --- 4. 4-phase lifecycle & crash recovery --- *)

let test_chain_receipt_lifecycle_and_recovery () =
  with_temp_masc_dir (fun masc_dir ->
    Alcotest.(check int)
      "empty dir recovers 0"
      0
      (List.length (expect_ok "recover missing" (AC.recover_all ~masc_dir)));
    let acquire ~request_id ~cable_id ~subject_key =
      admit
        ("acquire " ^ cable_id)
        (acquire_receipt ~masc_dir ~request_id ~cable_id ~instance_id:"inst-1" ~subject_key ())
    in
    (* Case A: Preparing_dispatch -> Reconcile_preparing *)
    let (r_prep : AC.chain_receipt) =
      acquire ~request_id:(request_id_of_char 'a') ~cable_id:"c-prep" ~subject_key:"t1"
    in
    ignore
      (expect_error
         "cannot mark Preparing emitted"
         (AC.mark_emitted ~masc_dir ~request_id:r_prep.AC.request_id));
    (* Case B: Dispatched_to_worker -> Poll_worker_status *)
    let (r_poll : AC.chain_receipt) =
      acquire ~request_id:(request_id_of_char 'b') ~cable_id:"c-poll" ~subject_key:"t2"
    in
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
    let (r_conf : AC.chain_receipt) =
      acquire ~request_id:(request_id_of_char 'c') ~cable_id:"c-conf" ~subject_key:"t3"
    in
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
    (* Case D: the instance refused Act -> Finalize_aborted *)
    let (r_abort : AC.chain_receipt) =
      acquire ~request_id:(request_id_of_char 'd') ~cable_id:"c-abort" ~subject_key:"t4"
    in
    ignore
      (expect_ok
         "abort_before_worker"
         (AC.abort_before_worker
            ~masc_dir
            ~request_id:r_abort.AC.request_id
            ~reason:"act_refused:schema"));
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
        | AC.Reconcile_preparing (receipt : AC.chain_receipt) ->
          Alcotest.(check string)
            "preparing receipt keeps its instance"
            "inst-1"
            receipt.AC.instance_id;
          saw_prep := true
        | AC.Poll_worker_status (receipt : AC.chain_receipt) ->
          Alcotest.(check string) "poll instance" "inst-1" receipt.AC.instance_id;
          saw_poll := true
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
        | AC.Finalize_aborted _ -> saw_abort := true
        | AC.Unreadable_receipt { file; reason } ->
          Alcotest.failf "unexpected unreadable receipt %s: %s" file reason)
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
         (acquire_receipt
            ~masc_dir
            ~request_id:r_conf.AC.request_id
            ~cable_id:"c-conf"
            ~instance_id:"inst-1"
            ~subject_key:"t3"
            ())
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
               (AC.Action_aborted { reason = "outcome_unknown:reply lost" })))
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready"))

(* The server stops after [Act] left for the worker and before the ledger
   recorded the answer. The receipt must still name the instance it was sent
   to, and no later call may move it to another one. *)
let test_interrupted_dispatch_keeps_its_instance () =
  with_temp_masc_dir (fun masc_dir ->
    let stored request_id =
      match expect_ok "read_receipt" (AC.read_receipt ~masc_dir ~request_id) with
      | Some (r : AC.chain_receipt) -> r
      | None -> Alcotest.fail "receipt missing"
    in
    let req_held = request_id_of_char '1' in
    let req_lost = request_id_of_char '2' in
    ignore
      (admit
         "acquire held"
         (acquire_receipt ~masc_dir ~request_id:req_held ~instance_id:"inst-old" ()));
    ignore
      (admit
         "acquire lost"
         (acquire_receipt
            ~masc_dir
            ~request_id:req_lost
            ~cable_id:"c-lost"
            ~instance_id:"inst-old"
            ()));
    (* Restart: both receipts are still Preparing_dispatch and still name the
       old instance. *)
    let actions = expect_ok "recover_all" (AC.recover_all ~masc_dir) in
    Alcotest.(check (list string))
      "both reconcile against the recorded instance"
      [ "inst-old"; "inst-old" ]
      (List.map
         (function
           | AC.Reconcile_preparing (receipt : AC.chain_receipt) ->
             string_member
               "status request"
               (assoc_fields "status request" (AC.build_action_status_request ~receipt))
               "instance_id"
           | AC.Poll_worker_status _
           | AC.Reemit_action_completed _
           | AC.Finalize_aborted _
           | AC.Unreadable_receipt _ -> Alcotest.fail "expected Reconcile_preparing")
         actions);
    (* The same firing arrives again after the worker came back as a new
       incarnation. The stored instance stays. *)
    (match
       expect_ok
         "reacquire with a newer instance"
         (acquire_receipt ~masc_dir ~request_id:req_held ~instance_id:"inst-new" ())
     with
     | AC.Already_in_flight (existing : AC.chain_receipt) ->
       Alcotest.(check string) "instance not replaced" "inst-old" existing.AC.instance_id
     | AC.Admit_prepare _
     | AC.Pending_terminal_settlement _
     | AC.Skip_already_emitted _ -> Alcotest.fail "expected Already_in_flight");
    let confirmed =
      AC.Worker_confirmed
        { result_json = `Assoc [ ("ok", `Bool true) ]
        ; result_revision_digest = "dig-held"
        }
    in
    ignore
      (expect_error
         "another instance's state is refused while preparing"
         (AC.settle_from_worker_state
            ~masc_dir
            ~request_id:req_held
            ~instance_id:"inst-new"
            ~worker_state:confirmed));
    ignore
      (expect_error
         "another instance cannot be marked dispatched"
         (AC.mark_dispatched_to_worker
            ~masc_dir
            ~request_id:req_held
            ~instance_id:"inst-new"));
    Alcotest.(check bool)
      "refusals left the receipt as it was"
      true
      (AC.equal_chain_phase (stored req_held).AC.phase AC.Preparing_dispatch);
    (* The old instance holds the request: its answer settles the receipt. *)
    (match
       expect_ok
         "old instance confirms"
         (AC.settle_from_worker_state
            ~masc_dir
            ~request_id:req_held
            ~instance_id:"inst-old"
            ~worker_state:confirmed)
     with
     | AC.Settled_ready (r : AC.chain_receipt) ->
       Alcotest.(check bool)
         "confirmed"
         true
         (AC.equal_chain_phase
            r.AC.phase
            (AC.Settled_pending_emit
               (AC.Action_confirmed { result_revision_digest = "dig-held" })))
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready");
    (* The old instance does not know the other request: it never queued it,
       so the receipt closes as aborted and is not sent anywhere else. *)
    let (aborted : AC.chain_receipt) =
      expect_ok
        "abort unknown request"
        (AC.abort_before_worker
           ~masc_dir
           ~request_id:req_lost
           ~reason:"request_unknown_to_worker")
    in
    Alcotest.(check string) "aborted receipt keeps its instance" "inst-old" aborted.AC.instance_id;
    Alcotest.(check bool)
      "aborted"
      true
      (AC.equal_chain_phase
         aborted.AC.phase
         (AC.Settled_pending_emit
            (AC.Action_aborted { reason = "request_unknown_to_worker" })));
    ignore
      (expect_error
         "a settled receipt is not aborted afterwards"
         (AC.abort_before_worker ~masc_dir ~request_id:req_held ~reason:"late"));
    ignore
      (expect_error
         "the same request_id cannot name another cable"
         (acquire_receipt
            ~masc_dir
            ~request_id:req_held
            ~cable_id:"c-other"
            ~instance_id:"inst-old"
            ())))

(* One receipt that cannot be read must not stop the others from being
   recovered. *)
let test_unreadable_receipts_do_not_stop_recovery () =
  with_temp_masc_dir (fun masc_dir ->
    let req_good = request_id_of_char '1' in
    let req_done = request_id_of_char '9' in
    ignore (admit "acquire good" (acquire_receipt ~masc_dir ~request_id:req_good ()));
    ignore
      (admit
         "acquire done"
         (acquire_receipt ~masc_dir ~request_id:req_done ~cable_id:"c-done" ()));
    ignore
      (expect_ok
         "settle done"
         (AC.settle_from_worker_state
            ~masc_dir
            ~request_id:req_done
            ~instance_id:"inst-a"
            ~worker_state:
              (AC.Worker_confirmed
                 { result_json = `Assoc [ ("ok", `Bool true) ]
                 ; result_revision_digest = "dig-done"
                 })));
    let dir = AC.receipts_dir ~masc_dir in
    let file_of c = String.make 64 c ^ ".json" in
    let (good : AC.chain_receipt) =
      match expect_ok "read good" (AC.read_receipt ~masc_dir ~request_id:req_good) with
      | Some r -> r
      | None -> Alcotest.fail "good receipt missing"
    in
    let good_json = Yojson.Safe.to_string (AC.chain_receipt_to_yojson good) in
    (* Broken JSON. *)
    write_raw_file (Filename.concat dir (file_of '3')) "{bad";
    (* Another schema version. *)
    write_raw_file
      (Filename.concat dir (file_of '4'))
      {|{"schema_version":2,"request_id":"x"}|};
    (* A body that names another request than its filename. *)
    write_raw_file (Filename.concat dir (file_of '5')) good_json;
    (* A directory where a receipt file should be: opening it for reading fails. *)
    Fs_compat.mkdir_p (Filename.concat dir (file_of '6'));
    (* A name that is not 64 hex characters. *)
    write_raw_file (Filename.concat dir "notes.json") "{}";
    let actions = expect_ok "recover_all" (AC.recover_all ~masc_dir) in
    let unreadable =
      List.filter_map
        (function
          | AC.Unreadable_receipt { file; reason } ->
            Alcotest.(check bool) ("reason given for " ^ file) true (String.length reason > 0);
            Some file
          | AC.Reconcile_preparing _
          | AC.Poll_worker_status _
          | AC.Reemit_action_completed _
          | AC.Finalize_aborted _ -> None)
        actions
    in
    Alcotest.(check (list string))
      "each unreadable entry is reported by filename"
      [ file_of '3'; file_of '4'; file_of '5'; file_of '6'; "notes.json" ]
      unreadable;
    let recovered =
      List.filter_map
        (function
          | AC.Reconcile_preparing (receipt : AC.chain_receipt) ->
            Some ("reconcile:" ^ receipt.AC.request_id)
          | AC.Reemit_action_completed { receipt; _ } ->
            Some ("reemit:" ^ receipt.AC.request_id)
          | AC.Poll_worker_status _ | AC.Finalize_aborted _ | AC.Unreadable_receipt _ -> None)
        actions
    in
    Alcotest.(check (list string))
      "the readable receipts are still recovered"
      [ "reconcile:" ^ req_good; "reemit:" ^ req_done ]
      recovered;
    ignore
      (expect_error
         "reading the directory entry is an error, not an exception"
         (AC.read_receipt ~masc_dir ~request_id:(request_id_of_char '6'))))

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
            "patchbay:<64-hex> shape and colon-free <64-hex>.json"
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
        ; Alcotest.test_case
            "a dispatch interrupted before its record keeps the instance it was sent to"
            `Quick
            test_interrupted_dispatch_keeps_its_instance
        ; Alcotest.test_case
            "an unreadable receipt is reported and the others are still recovered"
            `Quick
            test_unreadable_receipts_do_not_stop_recovery
        ] )
    ; ( "workflow_chain_templates"
      , [ Alcotest.test_case
            "3-stage and 4-stage plain-Korean N-Bay chains with ref/cycle validation"
            `Quick
            test_workflow_chain_templates
        ] )
    ]
