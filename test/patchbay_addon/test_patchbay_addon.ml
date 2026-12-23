module AC = Patchbay_addon_chain
module AD = Patchbay_addon_driver

(* The time every receipt in these tests settles at. *)
let test_now = 1_765_700_000.
module FC = Patchbay_first_class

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
  let (act_ref : FC.payload_ref) =
    expect_ok
      "action ref"
      (AC.make_action_completed_ref
         ~run_id:"run-1"
         ~installation_id:"judge"
         ~action_id:"verify"
         ~revision_digest:"sha-act-1")
  in
  Alcotest.(check string) "action ref id" "run-1/judge:act:verify" act_ref.FC.id;
  Alcotest.(check bool)
    "kind is Addon_output_ref"
    true
    (FC.equal_payload_ref_kind act_ref.FC.kind FC.Addon_output_ref);
  let (obs_ref : FC.payload_ref) =
    expect_ok
      "obs ref"
      (AC.make_observation_output_ref
         ~run_id:"run-1"
         ~installation_id:"judge"
         ~output_id:"verdicts"
         ~revision_digest:"sha-obs-1")
  in
  Alcotest.(check string) "obs ref id" "run-1/judge:verdicts" obs_ref.FC.id;
  let roundtrip =
    expect_ok
      "payload_ref roundtrip"
      (AC.payload_ref_of_yojson (AC.payload_ref_to_yojson act_ref))
  in
  Alcotest.(check bool) "roundtrip eq" true (FC.equal_payload_ref act_ref roundtrip);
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
    ?(action_id = "verify")
    ?(subject_key = "task-7")
    ?(input_revision_digest = "rev-1")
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
    ~action_id
    ~subject_key
    ~input_revision_digest

let admit label admission =
  match expect_ok label admission with
  | AC.Opened r -> r
  | AC.Held _ -> Alcotest.failf "%s: expected Opened" label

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
  let task_ref : FC.payload_ref =
    { FC.kind = FC.Task_ref; id = "task-7"; revision_digest = "rev-7" }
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
       Alcotest.(check bool) "ref is the pointer" true (FC.equal_payload_ref task_ref decoded)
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
    (match
       expect_ok
         "the worker queued it"
         (AC.settle_from_worker_state
            ~masc_dir
            ~now:test_now
            ~request_id:r_poll.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:AC.Worker_queued)
     with
     | AC.Still_in_progress _ -> ()
     | AC.Settled_ready _ -> Alcotest.fail "expected Still_in_progress");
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
        (AC.settle_from_worker_state
           ~masc_dir
           ~now:test_now
           ~request_id:r_conf.AC.request_id
           ~instance_id:"inst-1"
           ~worker_state:AC.Worker_queued)
    in
    (match
       expect_ok
         "settle running stays in progress"
         (AC.settle_from_worker_state
            ~masc_dir
            ~now:test_now
            ~request_id:r_conf.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:AC.Worker_running)
     with
     | AC.Still_in_progress _ -> ()
     | AC.Settled_ready _ -> Alcotest.fail "expected Still_in_progress");
    let confirmed =
      AC.Worker_confirmed
        { result_json = `Assoc [ ("ok", `Bool true) ]
        ; result_revision_digest = "dig-ok-1"
        }
    in
    (match
       expect_ok
         "settle confirmed"
         (AC.settle_from_worker_state
            ~masc_dir
            ~now:test_now
            ~request_id:r_conf.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:confirmed)
     with
     | AC.Settled_ready _ -> ()
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready");
    (* The same answer read again later keeps the time it first settled. *)
    (match
       expect_ok
         "settle confirmed again"
         (AC.settle_from_worker_state
            ~masc_dir
            ~now:(test_now +. 100.)
            ~request_id:r_conf.AC.request_id
            ~instance_id:"inst-1"
            ~worker_state:confirmed)
     with
     | AC.Settled_ready (r : AC.chain_receipt) ->
       Alcotest.(check bool)
         "first settle time kept"
         true
         (AC.equal_chain_phase
            r.AC.phase
            (AC.Settled_pending_emit
               { outcome = AC.Action_confirmed { result_revision_digest = "dig-ok-1" }
               ; settled_at = test_now
               }))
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
            ~now:test_now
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
            output_ref.FC.id;
          Alcotest.(check string)
            "output_ref digest"
            "dig-ok-1"
            output_ref.FC.revision_digest;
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
    (* Mark confirmed & aborted emitted: the same request finds its closed receipt *)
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
     | AC.Held { AC.phase = AC.Emitted _; _ } -> ()
     | AC.Held
         { AC.phase =
             ( AC.Preparing_dispatch | AC.Dispatched_to_worker
             | AC.Settled_pending_emit _ )
         ; _
         }
     | AC.Opened _ -> Alcotest.fail "expected the closed receipt");
    (* Crash-window reconciliation: Preparing_dispatch discovers Outcome_unknown -> non-retry abort *)
    (match
       expect_ok
         "reconcile unknown outcome"
         (AC.settle_from_worker_state
            ~masc_dir
            ~now:test_now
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
               { outcome = AC.Action_aborted { reason = "outcome_unknown:reply lost" }; settled_at = test_now }))
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready"))

(* One request id names one action on one input. The operator can point a
   cable at another action while its event is still to be handed over again. *)
let test_a_request_for_another_action_is_refused () =
  with_temp_masc_dir (fun masc_dir ->
    let request_id = request_id_of_char '9' in
    let opened = admit "acquire" (acquire_receipt ~masc_dir ~request_id ()) in
    let refused label admission =
      ignore (expect_error label admission);
      match expect_ok label (AC.read_receipt ~masc_dir ~request_id) with
      | Some stored ->
        Alcotest.(check bool)
          (label ^ ": the receipt is as it was")
          true
          (AC.equal_chain_receipt opened stored)
      | None -> Alcotest.failf "%s: receipt missing" label
    in
    refused
      "another action"
      (acquire_receipt ~masc_dir ~request_id ~action_id:"publish" ());
    refused
      "another input"
      (acquire_receipt ~masc_dir ~request_id ~input_revision_digest:"rev-2" ()))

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
     | AC.Held (existing : AC.chain_receipt) ->
       Alcotest.(check string) "instance not replaced" "inst-old" existing.AC.instance_id;
       Alcotest.(check bool)
         "the receipt still waits for its worker"
         true
         (AC.equal_chain_phase existing.AC.phase AC.Preparing_dispatch)
     | AC.Opened _ -> Alcotest.fail "expected the receipt already there");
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
            ~now:test_now
            ~request_id:req_held
            ~instance_id:"inst-new"
            ~worker_state:confirmed));
    ignore
      (expect_error
         "another instance cannot be marked dispatched"
         (AC.settle_from_worker_state
            ~masc_dir
            ~now:test_now
            ~request_id:req_held
            ~instance_id:"inst-new"
            ~worker_state:AC.Worker_queued));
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
            ~now:test_now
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
               { outcome = AC.Action_confirmed { result_revision_digest = "dig-held" }; settled_at = test_now }))
     | AC.Still_in_progress _ -> Alcotest.fail "expected Settled_ready");
    (* The old instance does not know the other request: it never queued it,
       so the receipt closes as aborted and is not sent anywhere else. *)
    let (aborted : AC.chain_receipt) =
      expect_ok
        "abort unknown request"
        (AC.abort_before_worker
           ~masc_dir
           ~now:test_now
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
            { outcome = AC.Action_aborted { reason = "request_unknown_to_worker" }; settled_at = test_now }));
    ignore
      (expect_error
         "a settled receipt is not aborted afterwards"
         (AC.abort_before_worker ~masc_dir ~now:test_now ~request_id:req_held ~reason:"late"));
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
            ~now:test_now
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
    (* Another schema version: the one before receipts kept [subject_ref]. *)
    write_raw_file
      (Filename.concat dir (file_of '4'))
      {|{"schema_version":1,"request_id":"x"}|};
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

(* --- 5. Patchbay_addon_driver: one dispatch through the ledger --- *)

type lane_script =
  { mutable live : string list
  ; mutable inspect_calls : int
  ; mutable act_bodies : Yojson.Safe.t list
  ; mutable status_calls : (string * string) list
  ; mutable act_answer : unit -> (Yojson.Safe.t, AD.act_error) result
  ; mutable status_answer : unit -> (Yojson.Safe.t AC.lane_reading, string) result
  }

let new_lane_script ~live =
  { live
  ; inspect_calls = 0
  ; act_bodies = []
  ; status_calls = []
  ; act_answer = (fun () -> Alcotest.fail "Act was not expected")
  ; status_answer = (fun () -> Alcotest.fail "Action_status was not expected")
  }

let inspect_snapshot live : Yojson.Safe.t =
  `Assoc
    [ ( "instances"
      , `List
          (List.map
             (fun instance_id ->
                `Assoc
                  [ ("instance_id", `String instance_id)
                  ; ("run_id", `String "run-1")
                  ; ("runtime_presence", `String "live")
                  ; ("configuration", `Assoc [ ("id", `String "judge") ])
                  ])
             live) )
    ]

let scripted_lane (script : lane_script) : AD.lane =
  { inspect =
      (fun () ->
        script.inspect_calls <- script.inspect_calls + 1;
        Ok (inspect_snapshot script.live))
  ; act =
      (fun body ->
        script.act_bodies <- body :: script.act_bodies;
        script.act_answer ())
  ; action_status =
      (fun ~instance_id ~request_id ->
        script.status_calls <- (instance_id, request_id) :: script.status_calls;
        script.status_answer ())
  }

let driver_request ~request_id : AD.request =
  { request_id
  ; patch_id = "p-chain"
  ; cable_id = "c-verify"
  ; run_id = "run-1"
  ; installation_id = "judge"
  ; action_id = "verify"
  ; subject_key = "task-7"
  ; input_revision_digest = "rev-1"
  ; source_event_id = "pb-task-1"
  ; refs = [ { FC.kind = FC.Task_ref; id = "task-7"; revision_digest = "rev-1" } ]
  }

let worker_answer ?(instance_id = "inst-a") ~request_id ?result ?detail state =
  make_lane_receipt_json ~instance_id ~request_id ~state ?result ?detail ()

let stored_phase label ~masc_dir ~request_id =
  match expect_ok label (AC.read_receipt ~masc_dir ~request_id) with
  | Some (r : AC.chain_receipt) -> r.phase
  | None -> Alcotest.failf "%s: expected a stored receipt" label

let check_phase label expected actual =
  Alcotest.(check bool) label true (AC.equal_chain_phase expected actual)

let waiting label = function
  | AD.Waiting_on_worker r -> r
  | AD.Owes_completed_signal _ | AD.Closed _ ->
    Alcotest.failf "%s: expected Waiting_on_worker" label

let closed label = function
  | AD.Closed r -> r
  | AD.Waiting_on_worker _ | AD.Owes_completed_signal _ ->
    Alcotest.failf "%s: expected Closed" label

let dispatched label result =
  match expect_ok label result with
  | AD.Dispatched progress -> progress
  | AD.Continued _ -> Alcotest.failf "%s: expected a first dispatch, a receipt already named it" label
  | AD.Not_dispatched _ -> Alcotest.failf "%s: expected Dispatched" label

(* The same request again: its receipt is continued and nothing is sent. *)
let continued label result =
  match expect_ok label result with
  | AD.Continued progress -> progress
  | AD.Dispatched _ -> Alcotest.failf "%s: expected the receipt to be continued, it was sent anew" label
  | AD.Not_dispatched _ -> Alcotest.failf "%s: expected Continued" label

let advanced label result =
  match expect_ok label result with
  | Some progress -> progress
  | None -> Alcotest.failf "%s: expected a receipt to advance" label

let test_driver_dispatch_to_completion () =
  with_temp_masc_dir (fun masc_dir ->
    let request_id = request_id_of_char 'a' in
    let script = new_lane_script ~live:[ "inst-a" ] in
    let lane = scripted_lane script in
    let req = driver_request ~request_id in
    script.act_answer <- (fun () -> Ok (worker_answer ~request_id "queued"));
    let first = waiting "dispatch" (dispatched "dispatch" (AD.dispatch ~masc_dir ~now:test_now ~lane req)) in
    Alcotest.(check string) "fixed to the one live instance" "inst-a" first.instance_id;
    check_phase "worker holds it" AC.Dispatched_to_worker first.phase;
    Alcotest.(check int) "one Inspect" 1 script.inspect_calls;
    (match script.act_bodies with
     | [ body ] ->
       let fields = assoc_fields "act body" body in
       Alcotest.(check string) "act instance" "inst-a" (string_member "act body" fields "instance_id");
       Alcotest.(check string) "act request" request_id (string_member "act body" fields "request_id")
     | [] | _ :: _ :: _ -> Alcotest.fail "expected exactly one Act");
    Alcotest.(check int) "no status call yet" 0 (List.length script.status_calls);
    (* The worker is still running it. *)
    script.status_answer <- (fun () -> Ok (AC.Holds (worker_answer ~request_id "running")));
    let still =
      waiting "running" (advanced "running" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id))
    in
    check_phase "still with the worker" AC.Dispatched_to_worker still.phase;
    (* The worker confirms. *)
    let result = `Assoc [ ("verdict", `String "pass") ] in
    let digest = AC.sha256_hex (Yojson.Safe.to_string result) in
    script.status_answer
    <- (fun () -> Ok (AC.Holds (worker_answer ~request_id ~result "confirmed")));
    (match advanced "confirmed" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id) with
     | AD.Owes_completed_signal { receipt; out_jack; output_ref; settled_at = _ } ->
       Alcotest.(check string) "out jack" "addon:run-1/judge.out.action_completed:verify"
         (FC.out_jack_to_string out_jack);
       Alcotest.(check string) "pointer id" "run-1/judge:act:verify" output_ref.FC.id;
       Alcotest.(check string) "pointer revision" digest output_ref.FC.revision_digest;
       check_phase "settled, signal owed"
         (AC.Settled_pending_emit { outcome = AC.Action_confirmed { result_revision_digest = digest }; settled_at = test_now })
         receipt.phase
     | AD.Waiting_on_worker _ | AD.Closed _ -> Alcotest.fail "expected Owes_completed_signal");
    (* Until the host records the signal, the same step is owed and the worker
       is not asked again. *)
    let status_before = List.length script.status_calls in
    (match advanced "owed again" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id) with
     | AD.Owes_completed_signal _ -> ()
     | AD.Waiting_on_worker _ | AD.Closed _ -> Alcotest.fail "expected the signal to stay owed");
    Alcotest.(check int) "no further status call" status_before (List.length script.status_calls);
    let _ = expect_ok "mark emitted" (AC.mark_emitted ~masc_dir ~request_id) in
    let done_ = closed "closed" (advanced "closed" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id)) in
    check_phase "emitted"
      (AC.Emitted (AC.Action_confirmed { result_revision_digest = digest }))
      done_.phase;
    (* The same request again starts nothing. *)
    script.live <- [ "inst-z" ];
    let _ = closed "replay" (continued "replay" (AD.dispatch ~masc_dir ~now:test_now ~lane req)) in
    Alcotest.(check int) "Inspect not repeated" 1 script.inspect_calls;
    Alcotest.(check int) "Act not repeated" 1 (List.length script.act_bodies);
    Alcotest.(check bool) "an unknown request has nothing to advance" true
      (Option.is_none
         (expect_ok "unknown"
            (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id:(request_id_of_char 'f')))))

let test_driver_needs_exactly_one_live_instance () =
  with_temp_masc_dir (fun masc_dir ->
    let request_id = request_id_of_char 'a' in
    let req = driver_request ~request_id in
    let none = new_lane_script ~live:[] in
    (match expect_ok "no instance" (AD.dispatch ~masc_dir ~now:test_now ~lane:(scripted_lane none) req) with
     | AD.Not_dispatched AD.No_live_instance -> ()
     | AD.Not_dispatched (AD.Ambiguous_instances _) | AD.Dispatched _ | AD.Continued _ ->
       Alcotest.fail "expected No_live_instance");
    let two = new_lane_script ~live:[ "inst-b"; "inst-a" ] in
    (match expect_ok "two instances" (AD.dispatch ~masc_dir ~now:test_now ~lane:(scripted_lane two) req) with
     | AD.Not_dispatched (AD.Ambiguous_instances ids) ->
       Alcotest.(check (list string)) "both named" [ "inst-a"; "inst-b" ] ids
     | AD.Not_dispatched AD.No_live_instance | AD.Dispatched _ | AD.Continued _ ->
       Alcotest.fail "expected Ambiguous_instances");
    Alcotest.(check int) "no Act without an instance" 0 (List.length none.act_bodies);
    Alcotest.(check int) "no Act with two instances" 0 (List.length two.act_bodies);
    Alcotest.(check bool) "no receipt was written" true
      (Option.is_none (expect_ok "read" (AC.read_receipt ~masc_dir ~request_id))))

let test_driver_refused_and_unanswered_act () =
  with_temp_masc_dir (fun masc_dir ->
    let script = new_lane_script ~live:[ "inst-a" ] in
    let lane = scripted_lane script in
    (* Refused: the worker does not hold the request, so the receipt closes. *)
    let refused_id = request_id_of_char 'a' in
    script.act_answer <- (fun () -> Error (AD.Act_refused "action worker is stopped or detaching"));
    let refused =
      closed "refused" (dispatched "refused" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:refused_id)))
    in
    check_phase "aborted with the worker's reason"
      (AC.Emitted (AC.Action_aborted { reason = "action worker is stopped or detaching" }))
      refused.phase;
    let _ =
      closed "refused replay"
        (continued "refused replay" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:refused_id)))
    in
    Alcotest.(check int) "a refused request is not sent again" 1 (List.length script.act_bodies);
    (* Unanswered: nothing is known, so the receipt stays where it was. *)
    let lost_id = request_id_of_char 'b' in
    script.act_answer <- (fun () -> Error (AD.Act_failed "receipt write failed"));
    let _ = expect_error "unanswered" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:lost_id)) in
    check_phase "still preparing" AC.Preparing_dispatch
      (stored_phase "unanswered" ~masc_dir ~request_id:lost_id);
    (* Later the recorded instance says it never held the request. *)
    script.live <- [ "inst-z" ];
    script.status_answer <- (fun () -> Ok AC.Holds_none);
    let lost =
      closed "never reached" (advanced "never reached" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id:lost_id))
    in
    check_phase "aborted, never reached the worker"
      (AC.Emitted (AC.Action_aborted { reason = "the worker holds no such request" }))
      lost.phase;
    (match script.status_calls with
     | (instance_id, asked) :: _ ->
       Alcotest.(check string) "the recorded instance was asked" "inst-a" instance_id;
       Alcotest.(check string) "for this request" lost_id asked
     | [] -> Alcotest.fail "expected a status call");
    (* Or it turns out to hold the request after all. *)
    script.live <- [ "inst-a" ];
    let held_id = request_id_of_char 'c' in
    script.act_answer <- (fun () -> Error (AD.Act_failed "reply lost"));
    let _ = expect_error "reply lost" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:held_id)) in
    let result = `Assoc [ ("verdict", `String "pass") ] in
    script.status_answer
    <- (fun () -> Ok (AC.Holds (worker_answer ~request_id:held_id ~result "confirmed")));
    (match advanced "held after all" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id:held_id) with
     | AD.Owes_completed_signal _ -> ()
     | AD.Waiting_on_worker _ | AD.Closed _ -> Alcotest.fail "expected Owes_completed_signal"))

let test_driver_keeps_instance_and_closes_lost_requests () =
  with_temp_masc_dir (fun masc_dir ->
    let script = new_lane_script ~live:[ "inst-a" ] in
    let lane = scripted_lane script in
    let request_id = request_id_of_char 'a' in
    let req = driver_request ~request_id in
    script.act_answer <- (fun () -> Ok (worker_answer ~request_id "queued"));
    let _ = waiting "dispatch" (dispatched "dispatch" (AD.dispatch ~masc_dir ~now:test_now ~lane req)) in
    (* The same trigger again while the worker runs it: another instance is
       live now, and the recorded one is still the one asked. *)
    script.live <- [ "inst-z" ];
    script.status_answer <- (fun () -> Ok (AC.Holds (worker_answer ~request_id "running")));
    let again = waiting "in flight" (continued "in flight" (AD.dispatch ~masc_dir ~now:test_now ~lane req)) in
    Alcotest.(check string) "instance unchanged" "inst-a" again.instance_id;
    Alcotest.(check int) "Inspect not repeated" 1 script.inspect_calls;
    Alcotest.(check int) "Act not repeated" 1 (List.length script.act_bodies);
    (match script.status_calls with
     | (instance_id, _) :: _ -> Alcotest.(check string) "asked inst-a" "inst-a" instance_id
     | [] -> Alcotest.fail "expected a status call");
    (* The worker no longer holds a request it once accepted. *)
    script.status_answer <- (fun () -> Ok AC.Holds_none);
    let gone = closed "lost" (advanced "lost" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id)) in
    check_phase "aborted, outcome unknown"
      (AC.Emitted
         (AC.Action_aborted
            { reason = "outcome_unknown:the worker no longer holds this request" }))
      gone.phase;
    (* A worker that failed before any effect closes the receipt too. *)
    let failed_id = request_id_of_char 'b' in
    script.live <- [ "inst-a" ];
    script.act_answer
    <- (fun () ->
         Ok
           (worker_answer
              ~request_id:failed_id
              ~detail:(`String "worker lifetime ended while request was queued")
              "failed_before_effect"));
    let failed =
      closed "failed" (dispatched "failed" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:failed_id)))
    in
    check_phase "aborted before effect"
      (AC.Emitted
         (AC.Action_aborted
            { reason = "failed_before_effect:worker lifetime ended while request was queued" }))
      failed.phase;
    (* An answer naming another instance is refused and nothing moves. *)
    let other_id = request_id_of_char 'c' in
    script.act_answer
    <- (fun () -> Ok (worker_answer ~instance_id:"inst-z" ~request_id:other_id "queued"));
    let _ = expect_error "other instance" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:other_id)) in
    check_phase "still preparing" AC.Preparing_dispatch
      (stored_phase "other instance" ~masc_dir ~request_id:other_id))

(* The recorded instance's records are gone, so nothing says whether it took
   the request. The receipt closes without a result and never as a request
   that did not reach a worker. *)
let test_driver_closes_removed_records_as_unknown () =
  with_temp_masc_dir (fun masc_dir ->
    let script = new_lane_script ~live:[ "inst-a" ] in
    let lane = scripted_lane script in
    script.status_answer <- (fun () -> Ok AC.Records_gone);
    (* Before the worker's answer reached the receipt. *)
    let unanswered_id = request_id_of_char 'a' in
    script.act_answer <- (fun () -> Error (AD.Act_failed "reply lost"));
    let _ =
      expect_error "reply lost" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:unanswered_id))
    in
    check_phase "still preparing" AC.Preparing_dispatch
      (stored_phase "reply lost" ~masc_dir ~request_id:unanswered_id);
    let unanswered =
      closed "unanswered"
        (advanced "unanswered" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id:unanswered_id))
    in
    check_phase "aborted, outcome unknown"
      (AC.Emitted
         (AC.Action_aborted { reason = "outcome_unknown:the instance's records were removed" }))
      unanswered.phase;
    (* After the worker accepted it. *)
    let accepted_id = request_id_of_char 'b' in
    script.act_answer <- (fun () -> Ok (worker_answer ~request_id:accepted_id "queued"));
    let _ =
      waiting "accepted"
        (dispatched "accepted" (AD.dispatch ~masc_dir ~now:test_now ~lane (driver_request ~request_id:accepted_id)))
    in
    let accepted =
      closed "accepted"
        (advanced "accepted" (AD.advance_request ~masc_dir ~now:test_now ~lane ~request_id:accepted_id))
    in
    check_phase "aborted, outcome unknown"
      (AC.Emitted
         (AC.Action_aborted
            { reason = "outcome_unknown:the worker no longer holds this request" }))
      accepted.phase;
    Alcotest.(check int) "neither request is sent again" 2 (List.length script.act_bodies))

(* [read_worker] called as the driver calls it, with reasons of its own. *)
let test_read_worker_closes_by_phase_and_reading () =
  with_temp_masc_dir (fun masc_dir ->
    let read ?(instance_id = "inst-1") ?(never_reached = "never reached") request_id reading =
      AC.read_worker
        ~masc_dir
        ~now:test_now
        ~request_id
        ~instance_id
        ~never_reached
        ~no_longer_held:"no longer held"
        ~records_removed:"records removed"
        reading
    in
    let preparing c =
      let request_id = request_id_of_char c in
      ignore
        (admit
           "acquire"
           (acquire_receipt ~masc_dir ~request_id ~cable_id:(String.make 1 c) ~instance_id:"inst-1" ()));
      request_id
    in
    let dispatched c =
      let request_id = preparing c in
      (match expect_ok "queued" (read request_id (AC.Holds AC.Worker_queued)) with
       | AC.Still_in_progress (r : AC.chain_receipt) ->
         check_phase "the worker holds it" AC.Dispatched_to_worker r.phase
       | AC.Settled_ready _ -> Alcotest.fail "expected Still_in_progress");
      request_id
    in
    let aborted label reason result =
      match expect_ok label result with
      | AC.Settled_ready (r : AC.chain_receipt) ->
        check_phase
          label
          (AC.Settled_pending_emit { outcome = AC.Action_aborted { reason }; settled_at = test_now })
          r.phase
      | AC.Still_in_progress _ -> Alcotest.failf "%s: expected Settled_ready" label
    in
    aborted "preparing, the instance holds none" "never reached" (read (preparing 'a') AC.Holds_none);
    aborted "preparing, its records are gone" "outcome_unknown:records removed"
      (read (preparing 'b') AC.Records_gone);
    aborted "dispatched, the instance holds none" "outcome_unknown:no longer held"
      (read (dispatched 'c') AC.Holds_none);
    aborted "dispatched, its records are gone" "outcome_unknown:no longer held"
      (read (dispatched 'd') AC.Records_gone);
    (* A reading that cannot be applied moves nothing. *)
    let kept = preparing 'e' in
    ignore (expect_error "a blank never_reached" (read ~never_reached:" " kept AC.Holds_none));
    ignore (expect_error "another instance" (read ~instance_id:"inst-2" kept AC.Holds_none));
    check_phase "still preparing" AC.Preparing_dispatch (stored_phase "kept" ~masc_dir ~request_id:kept);
    (* An outcome once recorded stays, whatever is read afterwards. *)
    let settled = preparing 'f' in
    aborted "first reading" "never reached" (read settled AC.Holds_none);
    aborted "a later reading" "never reached" (read settled AC.Records_gone))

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
            "a request id that names another action or input is refused"
            `Quick
            test_a_request_for_another_action_is_refused
        ; Alcotest.test_case
            "a dispatch interrupted before its record keeps the instance it was sent to"
            `Quick
            test_interrupted_dispatch_keeps_its_instance
        ; Alcotest.test_case
            "an unreadable receipt is reported and the others are still recovered"
            `Quick
            test_unreadable_receipts_do_not_stop_recovery
        ] )
    ; ( "driver"
      , [ Alcotest.test_case
            "one live instance: Act, running, confirmed, signal owed, closed"
            `Quick
            test_driver_dispatch_to_completion
        ; Alcotest.test_case
            "no live instance or several: no receipt and no Act"
            `Quick
            test_driver_needs_exactly_one_live_instance
        ; Alcotest.test_case
            "a refused Act closes the receipt; an unanswered one waits for the worker's word"
            `Quick
            test_driver_refused_and_unanswered_act
        ; Alcotest.test_case
            "the recorded instance is kept, and a request the worker lost is closed"
            `Quick
            test_driver_keeps_instance_and_closes_lost_requests
        ; Alcotest.test_case
            "an instance whose records are gone closes the receipt as unknown, never as never reached"
            `Quick
            test_driver_closes_removed_records_as_unknown
        ; Alcotest.test_case
            "read_worker closes by phase and reading, and refuses a blank reason or another instance"
            `Quick
            test_read_worker_closes_by_phase_and_reading
        ] )
    ]
