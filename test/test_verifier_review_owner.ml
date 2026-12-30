module AR = Masc.Task.Anti_rationalization
module V = Masc.Verifier_review_original
module O = Masc.Verifier_review_owner

let string_of_retain_error = function
  | O.Original_invalid detail -> "Original_invalid: " ^ detail
  | O.Identity_mismatch detail -> "Identity_mismatch: " ^ detail
  | O.Retain_store_unavailable detail -> "Retain_store_unavailable: " ^ detail
  | O.Already_retained request_id -> "Already_retained: " ^ request_id
;;

let string_of_load_error = function
  | O.Load_store_unavailable detail -> "Load_store_unavailable: " ^ detail
  | O.Not_found -> "Not_found"
  | O.Corrupt_original detail -> "Corrupt_original: " ^ detail
;;

let sample_image : AR.evidence_image =
  { image_reference = "artifact:evidence/shot.png"
  ; image_sha256 = "def456"
  ; image_bytes = 7
  ; image_media_type = "image/png"
  ; image_body_base64 = "d29ybGQ="
  }

let sample_request : AR.review_request =
  { task_title = "Task"
  ; task_description = "Desc"
  ; completion_notes = "Notes"
  ; agent_name = "agent"
  ; task_id = "task-1"
  ; evidence_refs = [ "note:a" ]
  ; evidence_images = [ sample_image ]
  }

let sample_question : AR.verdict_question =
  { completion_contract = None
  ; required_evidence = [ "green" ]
  ; evidence_posture = AR.Note_only
  ; few_shot_block = ""; confirmation = None
  }

let sample_root : AR.lookup_root = AR.Producer_tree [ "a"; "b" ]
let sample_schemas = [ "lookup_read" ]

let sample_lookup : V.lookup =
  { V.granted_root = sample_root
  ; granted_tools = sample_schemas
  ; question_digest = String.make 64 'a'
  ; authority_digest = String.make 64 'b'
  }

let prepare_original ~request ~verification_id ~attempt =
  match
    V.prepare ~generator_runtime:None
      ~verification_id
      ~attempt
      ~question:sample_question
      ~lookup:sample_lookup
      request
  with
  | Ok original -> original
  | Error detail -> failwith ("prepare failed: " ^ detail)

let make_original ~verification_id ~attempt =
  prepare_original ~request:sample_request ~verification_id ~attempt

let with_workspace f =
  let base_path = Filename.temp_dir "verifier-owner-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path; Fs_compat.clear_fs ())
    (fun () -> f base_path)

let tmp_store base_path =
  Masc.Lane_addon_store.create ~root:(Filename.concat base_path "request-ownership")

let test_round_trip () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let original = make_original ~verification_id:"vrf-x" ~attempt:0 in
  (match O.retain ~store ~verification_id:"vrf-x" ~attempt:0 ~installation_id:"masc.verifier" ~package_id:"masc.verifier.review" original with
   | Ok () -> ()
   | Error err -> failwith ("retain failed: " ^ string_of_retain_error err));
  match O.load ~store ~verification_id:"vrf-x" ~attempt:0 with
  | Ok loaded ->
    assert (V.verification_id loaded = "vrf-x");
    assert (V.attempt loaded = 0);
    (match V.lookup_root loaded with
     | AR.Producer_tree paths -> assert (paths = [ "a"; "b" ])
     | _ -> failwith "lookup_root not preserved");
    let req = V.review_request loaded in
    (match req.evidence_images with
     | [ img ] -> assert (img.image_sha256 = "def456")
     | _ -> failwith "evidence image not preserved")
  | Error err -> failwith ("load failed after retain: " ^ string_of_load_error err)

let test_retain_is_idempotent () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let original = make_original ~verification_id:"vrf-y" ~attempt:0 in
  let once = O.retain ~store ~verification_id:"vrf-y" ~attempt:0 ~installation_id:"i" ~package_id:"p" original in
  let twice = O.retain ~store ~verification_id:"vrf-y" ~attempt:0 ~installation_id:"i" ~package_id:"p" original in
  (match once, twice with
   | Ok (), Ok () -> ()
   | _ -> failwith "same original should retain idempotently")

let test_different_original_at_same_key_rejected () =
  (* The conflict is about the same attempt slot holding a different body.
     Keep verification_id and attempt identical and change only the request
     body, so the conflict is [Already_retained], not [Identity_mismatch]. *)
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let first = make_original ~verification_id:"vrf-z" ~attempt:0 in
  let different =
    prepare_original
      ~request:{ sample_request with AR.task_description = "Different original" }
      ~verification_id:"vrf-z"
      ~attempt:0
  in
  (match O.retain ~store ~verification_id:"vrf-z" ~attempt:0 ~installation_id:"i" ~package_id:"p" first with
   | Ok () -> ()
   | Error err -> failwith ("first retain failed: " ^ string_of_retain_error err));
  (match O.retain ~store ~verification_id:"vrf-z" ~attempt:0 ~installation_id:"i" ~package_id:"p" different with
   | Ok () -> failwith "different body at same key must be rejected as Already_retained"
   | Error (O.Already_retained _) -> ()
   | Error err -> failwith ("wrong rejection: " ^ string_of_retain_error err));
  (* the original body must still be the one stored, not the rejected body *)
  (match O.load ~store ~verification_id:"vrf-z" ~attempt:0 with
   | Ok loaded ->
     let req = V.review_request loaded in
     assert (req.AR.task_description = "Desc")
   | Error err -> failwith ("readback after conflict failed: " ^ string_of_load_error err))

let test_retry_is_new_attempt () =
  (* a retry under a fresh attempt key must not clobber the prior attempt *)
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let first = make_original ~verification_id:"vrf-r" ~attempt:0 in
  (match O.retain ~store ~verification_id:"vrf-r" ~attempt:0 ~installation_id:"i" ~package_id:"p" first with
   | Ok () -> ()
   | Error err -> failwith ("retain attempt 0 failed: " ^ string_of_retain_error err));
  (* attempt 1 is a different key, so it stores independently *)
  let retried = make_original ~verification_id:"vrf-r" ~attempt:1 in
  (match O.retain ~store ~verification_id:"vrf-r" ~attempt:1 ~installation_id:"i" ~package_id:"p" retried with
   | Ok () -> ()
   | Error err -> failwith ("retain attempt 1 failed: " ^ string_of_retain_error err));
  (* both are readable independently *)
  (match O.load ~store ~verification_id:"vrf-r" ~attempt:0 with
   | Ok v -> assert (V.attempt v = 0)
   | Error err -> failwith ("attempt 0 lost: " ^ string_of_load_error err));
  (match O.load ~store ~verification_id:"vrf-r" ~attempt:1 with
   | Ok v -> assert (V.attempt v = 1)
   | Error err -> failwith ("attempt 1 lost: " ^ string_of_load_error err))

let test_load_not_found () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  match O.load ~store ~verification_id:"vrf-none" ~attempt:0 with
  | Error O.Not_found -> ()
  | _ -> failwith "absent key must be Not_found"

let test_different_destination_rejected () =
  (* The durable owner compares the whole record, not just the request body.
     Retaining the same original under a different installation or package
     must not silently pass: it is an [Already_retained] conflict, never an
     overwrite of the first destination. *)
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let original = make_original ~verification_id:"vrf-d" ~attempt:0 in
  (match O.retain ~store ~verification_id:"vrf-d" ~attempt:0 ~installation_id:"masc.verifier" ~package_id:"masc.verifier.review" original with
   | Ok () -> ()
   | Error err -> failwith ("first retain failed: " ^ string_of_retain_error err));
  (match O.retain ~store ~verification_id:"vrf-d" ~attempt:0 ~installation_id:"other.install" ~package_id:"masc.verifier.review" original with
  | Ok () -> failwith "same original under a different installation must not pass"
  | Error (O.Already_retained _) -> ()
  | Error err -> failwith ("wrong rejection: " ^ string_of_retain_error err));
  (* the first destination must still accept the same original afterwards *)
  (match O.retain ~store ~verification_id:"vrf-d" ~attempt:0 ~installation_id:"masc.verifier" ~package_id:"masc.verifier.review" original with
   | Ok () -> ()
   | Error err -> failwith ("original destination must still accept after rejected overwrite: " ^ string_of_retain_error err))

module Raw_owner = Masc.Lane_addon_tool_request_owner
module Store = Masc.Lane_addon_store
let fixture_scope = "verifier-reviews"
let fixture_get = function Ok value -> value | Error _ -> failwith "routing fixture preparation failed"
let replace_field key value = function
  | `Assoc fields -> `Assoc (List.map (fun (name,old) -> name,if name=key then value else old) fields)
  | _ -> assert false

let routing_fixture ?(summary_edit=Fun.id) ?(body_edit=Fun.id) ?(supported=false)
    store ~key_id ~summary_id ~body_id () =
  let original = make_original ~verification_id:body_id ~attempt:0 in
  let request = if supported then V.to_json original else
    replace_field "schema" (`String "unrecognised-review-original") (V.to_json original) in
  let request = body_edit request in
  let request = fixture_get (Masc.Lane_addon_action.canonical request) in
  let digest = fixture_get (Raw_owner.request_digest request) in
  let schema = Yojson.Safe.Util.member "schema" request in
  let summary = summary_edit (`Assoc ["schema",schema;"verification_id",`String summary_id;
    "attempt",`Int 0;"original_digest",`String digest]) in
  let request_id = fixture_get (O.attempt_request_id ~verification_id:key_id ~attempt:0) in
  (match Raw_owner.retain ~store ~scope:fixture_scope ~request_id ~installation_id:"i"
      ~package_id:"p" ~tool:"verifier_review" ~summary ~request with
   | Ok () -> () | Error _ -> failwith "raw routing fixture retain failed");
  request_id,digest

let selected_next store id = O.next_attempt ~store ~verification_id:id ~installation_id:"i" ~package_id:"p"
  ~lookup:(fun () -> Error "finding the attempts must not prepare lookup authority")
let refused what = function
  | Error (O.Corrupt_original _ | O.Load_store_unavailable _) -> ()
  | Error O.Not_found | Ok _ -> failwith (what ^ ": a record that cannot be read must not read as nothing")
let next_refused what = function
  | Error (O.Load (O.Corrupt_original _ | O.Load_store_unavailable _)) -> ()
  | Error (O.Load O.Not_found | O.Lookup_unavailable _ | O.Question_changed) | Ok _ ->
    failwith (what ^ ": a record that cannot be read must not open an attempt")

let stored_file store directory name =
  Filename.concat (Store.root store)
    (Filename.concat directory (Filename.concat (Agent_core_sha256.hex fixture_scope) (name ^ ".json")))
let write path text =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc text)

(* The ways a record at the key of ["damaged"] can fail to be the original its
   key names, and the ways its files can fail to be read. *)
let damaged_records = [
  "a body of an unknown schema", (fun store ->
    ignore (routing_fixture store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" ()));
  "a summary of another verification", (fun store ->
    ignore (routing_fixture ~supported:true store ~key_id:"damaged" ~summary_id:"other" ~body_id:"damaged" ()));
  "a body of another verification", (fun store ->
    ignore (routing_fixture ~supported:true store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"other" ()));
  "a summary of another attempt", (fun store ->
    ignore (routing_fixture ~supported:true ~summary_edit:(replace_field "attempt" (`Int 1))
      store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" ()));
  "a summary of another digest", (fun store ->
    ignore (routing_fixture ~supported:true
      ~summary_edit:(replace_field "original_digest" (`String (String.make 64 '0')))
      store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" ()));
  "a body with a blank runtime", (fun store ->
    ignore (routing_fixture ~supported:true ~body_edit:(replace_field "generator_runtime" (`String " "))
      store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" ()));
  "a body that is gone", (fun store ->
    let _,digest = routing_fixture ~supported:true store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" () in
    Sys.remove (stored_file store "tool-request-bodies" digest));
  "a body that is a directory", (fun store ->
    let _,digest = routing_fixture ~supported:true store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" () in
    let path = stored_file store "tool-request-bodies" digest in
    Sys.remove path; Unix.mkdir path 0o700);
  "a body with other bytes", (fun store ->
    let _,digest = routing_fixture ~supported:true store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" () in
    write (stored_file store "tool-request-bodies" digest) "{}");
  "a record that is not JSON", (fun store ->
    let request_id,_ = routing_fixture ~supported:true store ~key_id:"damaged" ~summary_id:"damaged" ~body_id:"damaged" () in
    write (stored_file store "tool-request-owners" (Agent_core_sha256.hex request_id)) "{")
]

(* A record that cannot be read stops the review it belongs to and no other. *)
let test_a_damaged_record_stops_its_own_review_only () =
  List.iter (fun (what,damage) ->
    with_workspace @@ fun base_path ->
    let store = tmp_store base_path in
    damage store;
    let commits verification_id = O.retained_commits ~store ~verification_id ~installation_id:"i" ~package_id:"p" in
    next_refused what (selected_next store "damaged");
    refused what (commits "damaged");
    refused what (O.frontier_retained ~store ~verification_id:"damaged" ~installation_id:"i" ~package_id:"p");
    refused what (O.load ~store ~verification_id:"damaged" ~attempt:0);
    let target = make_original ~verification_id:"target" ~attempt:0 in
    (match O.retain ~store ~verification_id:"target" ~attempt:0 ~installation_id:"i" ~package_id:"p" target with
     | Ok () -> () | Error err -> failwith (what ^ ": " ^ string_of_retain_error err));
    assert (selected_next store "target" = Ok 0);
    assert (selected_next store "never-reviewed" = Ok 0);
    assert (commits "target" = Ok [])) damaged_records

module Progress = Masc.Lane_addon_request_progress

(* The lookup authority current at the next attempt: other tools, another
   root and another authority digest for the same question. *)
let current_lookup : V.lookup =
  { V.granted_root = AR.Producer_namespace { root = "/current" }
  ; granted_tools = [ "lookup_read"; "lookup_grep" ]
  ; question_digest = sample_lookup.question_digest
  ; authority_digest = String.make 64 'c'
  }

(* A definite execution refusal that names one runtime to review again. *)
let definite_refusal =
  let result : AR.review_result =
    { AR.verdict = None
    ; evaluator_runtime = "rt-a"
    ; generator_runtime = None
    ; evaluator_execution = None
    ; gate = AR.Evaluator_unavailable
    ; fallback_reason = Some "the reviewer refused before reporting"
    ; retryable_runtimes = [ "rt-a" ]
    ; model_absent_runtimes = []
    }
  in
  `Assoc
    [ "schema", `String "verifier_review_refusal/v1"
    ; "certainty", `String "definite"
    ; "observations", `List [ `Assoc [ "fact", `String "definite_refusal"
        ; "runtime_id", `String "rt-a"; "error_category", `String "provider" ] ]
    ; "result", O.result_to_json result
    ]

let loaded_or_fail = function
  | Ok value -> value
  | Error err -> failwith (string_of_load_error err)

let refused_first ~store ~verification_id =
  let original = make_original ~verification_id ~attempt:0 in
  (match O.retain ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p" original with
   | Ok () -> ()
   | Error err -> failwith ("retain failed: " ^ string_of_retain_error err));
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  ignore (loaded_or_fail (O.advance_events ~store retained
    [ Progress.Dispatch_intended
    ; Progress.Refused { stage = Progress.Execution; evidence = definite_refusal } ]));
  original

let next_with ~lookup store verification_id =
  O.next_attempt ~store ~verification_id ~installation_id:"i" ~package_id:"p" ~lookup

let must_not_prepare () = Error "restoring an attempt must not prepare lookup authority"

let test_retry_successor_asks_with_current_lookup () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let parent = refused_first ~store ~verification_id:"vrf-next" in
  let prepared = ref 0 in
  let lookup () = incr prepared; Ok current_lookup in
  assert (next_with ~lookup store "vrf-next" = Ok 1);
  assert (!prepared = 1);
  let child = loaded_or_fail (O.load ~store ~verification_id:"vrf-next" ~attempt:1) in
  assert (V.is_successor_of ~parent child);
  assert (String.equal (V.question_binding child) (V.question_binding parent));
  assert (String.equal (V.authority_binding child) current_lookup.authority_digest);
  assert (V.lookup_schemas child = current_lookup.granted_tools);
  assert (V.lookup_root child = current_lookup.granted_root);
  (* the next wake restores attempt 1 without preparing authority again *)
  assert (next_with ~lookup:must_not_prepare store "vrf-next" = Ok 1)

let test_retry_with_a_changed_question_opens_nothing () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ignore (refused_first ~store ~verification_id:"vrf-moved");
  let moved = { current_lookup with V.question_digest = String.make 64 'd' } in
  (match next_with ~lookup:(fun () -> Ok moved) store "vrf-moved" with
   | Error O.Question_changed -> ()
   | Ok _ | Error (O.Load _ | O.Lookup_unavailable _) ->
     failwith "a changed question must not open the next attempt");
  (match O.load ~store ~verification_id:"vrf-moved" ~attempt:1 with
   | Error O.Not_found -> ()
   | Ok _ | Error _ -> failwith "no next attempt may be retained for a changed question");
  let parent = loaded_or_fail
    (O.load_retained ~store ~verification_id:"vrf-moved" ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  match Progress.phase (O.progress parent) with
  | Progress.Rejected { stage = Progress.Execution; _ } -> ()
  | _ -> failwith "the refused attempt must stay refused"

let test_retry_without_lookup_authority_opens_nothing () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ignore (refused_first ~store ~verification_id:"vrf-down");
  (match next_with ~lookup:(fun () -> Error "route unavailable") store "vrf-down" with
   | Error (O.Lookup_unavailable "route unavailable") -> ()
   | Ok _ | Error (O.Load _ | O.Lookup_unavailable _ | O.Question_changed) ->
     failwith "unavailable lookup authority must not open the next attempt");
  match O.load ~store ~verification_id:"vrf-down" ~attempt:1 with
  | Error O.Not_found -> ()
  | Ok _ | Error _ -> failwith "no next attempt may be retained without lookup authority"

let test_intended_successor_is_restored_without_preparing_authority () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let parent = refused_first ~store ~verification_id:"vrf-cut" in
  (* The process stopped after the parent recorded its successor intent and
     before the child was retained. *)
  let child = match V.successor ~lookup:current_lookup parent with
    | Ok child -> child
    | Error _ -> failwith "successor fixture failed" in
  let request_id = fixture_get (O.attempt_request_id ~verification_id:"vrf-cut" ~attempt:1) in
  let successor = fixture_get
    (Raw_owner.prepare_successor ~store ~scope:O.scope ~request_id ~request:(V.to_json child)) in
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id:"vrf-cut" ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  ignore (loaded_or_fail (O.advance ~store retained (Progress.Successor_intended successor)));
  assert (next_with ~lookup:must_not_prepare store "vrf-cut" = Ok 1);
  let restored = loaded_or_fail (O.load ~store ~verification_id:"vrf-cut" ~attempt:1) in
  assert (Yojson.Safe.equal (V.to_json restored) (V.to_json child))

(* An attempt that stopped right after its judgment was retained. *)
let judged_record ~store ~verification_id =
  let original = make_original ~verification_id ~attempt:0 in
  (match O.retain ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p" original with
   | Ok () -> ()
   | Error err -> failwith ("retain failed: " ^ string_of_retain_error err));
  let retained =
    match O.load_retained ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p" with
    | Ok retained -> retained
    | Error err -> failwith (string_of_load_error err) in
  let result : AR.review_result =
    { AR.verdict = Some (AR.Reject { reason = "the contract is not met"; flaws = None })
    ; evaluator_runtime = "rt-a"
    ; generator_runtime = None
    ; evaluator_execution = None
    ; gate = AR.Structured_tool
    ; fallback_reason = None
    ; retryable_runtimes = []
    ; model_absent_runtimes = []
    } in
  let judgment =
    match O.judgment_to_json ~original ~notes:"notes" result with
    | Ok judgment -> judgment
    | Error detail -> failwith ("judgment fixture failed: " ^ detail) in
  (match O.advance_events ~store retained
    [ Progress.Dispatch_intended; Progress.Judgment_retained judgment ] with
   | Ok _ -> ()
   | Error err -> failwith (string_of_load_error err))

(* The commits of a verification are decided from its records as they were
   read: the destination must be the caller's, and a record must still hold the
   original its key names. *)
let test_retained_commits_check_each_record_they_read () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  judged_record ~store ~verification_id:"vrf-read";
  (match O.retained_commits ~store ~verification_id:"vrf-read" ~installation_id:"i" ~package_id:"p" with
   | Ok [retained] -> assert (V.verification_id (O.original retained) = "vrf-read")
   | Ok _ -> failwith "one judged attempt must be one retained commit"
   | Error err -> failwith ("the destination's own record was refused: " ^ string_of_load_error err));
  (match O.retained_commits ~store ~verification_id:"vrf-read" ~installation_id:"other" ~package_id:"p" with
   | Error (O.Corrupt_original _) -> ()
   | Ok _ -> failwith "a record of another destination was kept as a commit"
   | Error (O.Not_found | O.Load_store_unavailable _) ->
       failwith "another destination is a wrong record, not a store failure");
  (* The record at attempt 0 now names the body of another attempt. *)
  let request_id = fixture_get (O.attempt_request_id ~verification_id:"vrf-read" ~attempt:0) in
  let record =
    match Store.load_tool_request_owner store ~scope:O.scope ~request_id with
    | Ok (Some record) -> record
    | Ok None | Error _ -> failwith "the judged record is not there" in
  let body =
    fixture_get (Masc.Lane_addon_action.canonical (V.to_json (make_original ~verification_id:"vrf-read" ~attempt:1)))
    |> Yojson.Safe.to_string in
  let request_digest = Agent_core_sha256.hex body in
  ignore (fixture_get (Store.save_tool_request_body store ~scope:O.scope ~request_digest body));
  (match Store.save_tool_request_owner store ~scope:O.scope ~request_id
    (replace_field "request_digest" (`String request_digest) record) with
   | Ok () -> ()
   | Error detail -> failwith ("record edit failed: " ^ detail));
  (match O.retained_commits ~store ~verification_id:"vrf-read" ~installation_id:"i" ~package_id:"p" with
   | Error (O.Corrupt_original _) -> ()
   | Ok _ -> failwith "a record whose body is another attempt's original was kept as a commit"
   | Error (O.Not_found | O.Load_store_unavailable _) ->
       failwith "a record that holds another attempt is a wrong record, not a missing one")

module Change = Masc.Verifier_review_authority_change

(* The worker recorded a before-dispatch refusal and the process stopped before
   any successor intent. *)
let refused_before_dispatch ~store ~verification_id evidence =
  let original = make_original ~verification_id ~attempt:0 in
  (match O.retain ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p" original with
   | Ok () -> ()
   | Error err -> failwith ("retain failed: " ^ string_of_retain_error err));
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  ignore (loaded_or_fail (O.advance ~store retained
    (Progress.Refused { stage = Progress.Before_dispatch; evidence })));
  original

(* The evidence the worker records when an attempt that held [from] meets the
   current lookup authority under an unchanged answer format. *)
let authority_moved ?(from = sample_lookup.authority_digest) () =
  let format = V.canonical_output_contract () in
  match Change.between ~retained_authority:from ~current_authority:current_lookup.authority_digest
      ~retained_format:format ~current_format:format with
  | Ok (Some change) -> Change.to_json change
  | Ok None | Error _ -> failwith "the change fixture moved nothing"

let test_before_dispatch_refusal_opens_the_next_attempt_with_current_lookup () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let parent = refused_before_dispatch ~store ~verification_id:"vrf-moved" (authority_moved ()) in
  assert (next_with ~lookup:(fun () -> Ok current_lookup) store "vrf-moved" = Ok 1);
  let child = loaded_or_fail (O.load ~store ~verification_id:"vrf-moved" ~attempt:1) in
  assert (V.is_successor_of ~parent child);
  assert (String.equal (V.authority_binding child) current_lookup.authority_digest);
  assert (V.lookup_schemas child = current_lookup.granted_tools);
  let refused = loaded_or_fail
    (O.load_retained ~store ~verification_id:"vrf-moved" ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  (match Progress.phase (O.progress refused) with
   | Progress.Subdivided ({ stage = Progress.Before_dispatch; _ }, _) -> ()
   | _ -> failwith "the refused attempt must link its next attempt");
  assert (next_with ~lookup:must_not_prepare store "vrf-moved" = Ok 1)

let test_unreadable_before_dispatch_refusal_opens_nothing () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ignore (refused_before_dispatch ~store ~verification_id:"vrf-unread"
    (`Assoc [ "reason", `String "no closed change" ]));
  (match next_with ~lookup:(fun () -> Ok current_lookup) store "vrf-unread" with
   | Error (O.Load (O.Corrupt_original _)) -> ()
   | Ok _ | Error (O.Load (O.Not_found | O.Load_store_unavailable _) | O.Lookup_unavailable _
     | O.Question_changed) ->
     failwith "an unreadable before-dispatch refusal must not open the next attempt");
  match O.load ~store ~verification_id:"vrf-unread" ~attempt:1 with
  | Error O.Not_found -> ()
  | Ok _ | Error _ -> failwith "no next attempt may be retained for an unreadable refusal"

let test_before_dispatch_refusal_from_another_original_opens_nothing () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ignore (refused_before_dispatch ~store ~verification_id:"vrf-foreign"
    (authority_moved ~from:(String.make 64 'e') ()));
  (match next_with ~lookup:(fun () -> Ok current_lookup) store "vrf-foreign" with
   | Error (O.Load (O.Corrupt_original _)) -> ()
   | Ok _ | Error (O.Load (O.Not_found | O.Load_store_unavailable _) | O.Lookup_unavailable _
     | O.Question_changed) ->
     failwith "a refusal that starts at another original must not open the next attempt");
  match O.load ~store ~verification_id:"vrf-foreign" ~attempt:1 with
  | Error O.Not_found -> ()
  | Ok _ | Error _ -> failwith "no next attempt may be retained for another original's refusal"

let test_intended_successor_after_a_before_dispatch_refusal_is_restored () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let parent = refused_before_dispatch ~store ~verification_id:"vrf-cut-moved" (authority_moved ()) in
  (* The process stopped after the refused attempt recorded its successor
     intent and before the child was retained. *)
  let child = match V.successor ~lookup:current_lookup parent with
    | Ok child -> child
    | Error _ -> failwith "successor fixture failed" in
  let request_id = fixture_get (O.attempt_request_id ~verification_id:"vrf-cut-moved" ~attempt:1) in
  let successor = fixture_get
    (Raw_owner.prepare_successor ~store ~scope:O.scope ~request_id ~request:(V.to_json child)) in
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id:"vrf-cut-moved" ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  ignore (loaded_or_fail (O.advance ~store retained (Progress.Successor_intended successor)));
  assert (next_with ~lookup:must_not_prepare store "vrf-cut-moved" = Ok 1);
  let restored = loaded_or_fail (O.load ~store ~verification_id:"vrf-cut-moved" ~attempt:1) in
  assert (Yojson.Safe.equal (V.to_json restored) (V.to_json child))

let test_negative_attempt_is_a_wrong_key_for_every_entry () =
  (* No attempt has a negative number, so the key is what is wrong and asking
     again cannot help. [retain] says so as [Identity_mismatch]; every read
     must land on its own "the input is wrong" side, [Corrupt_original], and
     never on the store failure a caller waits out. *)
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let original = make_original ~verification_id:"vrf-neg" ~attempt:0 in
  (match O.retain ~store ~verification_id:"vrf-neg" ~attempt:(-1) ~installation_id:"i" ~package_id:"p" original with
   | Error (O.Identity_mismatch _) -> ()
   | Ok () -> failwith "a negative attempt key must not retain"
   | Error err -> failwith ("wrong retain rejection: " ^ string_of_retain_error err));
  let wrong_key name = function
    | Error (O.Corrupt_original _) -> ()
    | Ok _ -> failwith (name ^ ": a negative attempt key must not load")
    | Error err -> failwith (name ^ ": wrong rejection: " ^ string_of_load_error err) in
  wrong_key "load" (O.load ~store ~verification_id:"vrf-neg" ~attempt:(-1));
  wrong_key "load_for_destination"
    (O.load_for_destination ~store ~verification_id:"vrf-neg" ~attempt:(-1)
       ~installation_id:"i" ~package_id:"p");
  wrong_key "load_retained"
    (O.load_retained ~store ~verification_id:"vrf-neg" ~attempt:(-1)
       ~installation_id:"i" ~package_id:"p")

let test_a_refused_save_is_not_a_store_that_may_come_back () =
  (* The store refuses the same progress on the same record again, so no caller
     may wait for it. A record that moved on and a store that did not answer
     can read differently the next time. *)
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let original = make_original ~verification_id:"vrf-refused-save" ~attempt:0 in
  (match O.retain ~store ~verification_id:"vrf-refused-save" ~attempt:0 ~installation_id:"i" ~package_id:"p" original with
   | Ok () -> ()
   | Error err -> failwith (string_of_retain_error err));
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id:"vrf-refused-save" ~attempt:0 ~installation_id:"i" ~package_id:"p") in
  let save_refused_with error =
    O.For_testing.advance_events ~publish:(fun ~store:_ ~expected:_ ~events:_ -> Error error)
      ~store retained [Progress.Dispatch_intended] in
  let wrong_original name = function
    | Error (O.Corrupt_original _) -> ()
    | Ok _ -> failwith (name ^ ": a refused save was confirmed")
    | Error err -> failwith (name ^ ": reads as a store to wait for: " ^ string_of_load_error err) in
  let may_come_back name = function
    | Error (O.Load_store_unavailable _) -> ()
    | Ok _ -> failwith (name ^ ": a refused save was confirmed")
    | Error err -> failwith (name ^ ": reads as a wrong original: " ^ string_of_load_error err) in
  wrong_original "transition" (save_refused_with (Raw_owner.Invalid_transition "fixture"));
  wrong_original "input" (save_refused_with (Raw_owner.Ownership_error (Raw_owner.Invalid_request "fixture")));
  may_come_back "record that moved on" (save_refused_with Raw_owner.State_conflict);
  may_come_back "store" (save_refused_with (Raw_owner.Ownership_error (Raw_owner.Store_unavailable "fixture")))

(* What a wake recovers of the verifications it was given. *)
let pending store verification_ids =
  O.pending_commits ~terminal_pending:(fun _ -> Ok false) ~store ~verification_ids
    ~installation_id:"i" ~package_id:"p"

let ids_of retained =
  List.map (fun retained -> V.verification_id (O.original retained)) retained

let retained_first ~store ~verification_id =
  let original = make_original ~verification_id ~attempt:0 in
  (match O.retain ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p" original with
   | Ok () -> ()
   | Error err -> failwith ("retain failed: " ^ string_of_retain_error err));
  original

(* An attempt that stopped right after its judgment was retained. *)
let judged ~store ~verification_id ~attempt original =
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id ~attempt ~installation_id:"i" ~package_id:"p") in
  let result : AR.review_result =
    { AR.verdict = Some (AR.Reject { reason = "the contract is not met"; flaws = None })
    ; evaluator_runtime = "rt-a"
    ; generator_runtime = None
    ; evaluator_execution = None
    ; gate = AR.Structured_tool
    ; fallback_reason = None
    ; retryable_runtimes = []
    ; model_absent_runtimes = []
    } in
  let judgment =
    match O.judgment_to_json ~original ~notes:"notes" result with
    | Ok judgment -> judgment
    | Error detail -> failwith ("judgment fixture failed: " ^ detail) in
  ignore (loaded_or_fail (O.advance_events ~store retained
    [ Progress.Dispatch_intended; Progress.Judgment_retained judgment ]))

let judged_first ~store ~verification_id =
  judged ~store ~verification_id ~attempt:0 (retained_first ~store ~verification_id)

(* [expected] are the verifications whose commits were found, [unreadable]
   those whose record is there and could not be read. *)
let expect_pending store expected unreadable verification_ids =
  let recovery = pending store verification_ids in
  assert (ids_of recovery.pending = expected);
  assert (List.map fst recovery.unreadable = List.map (( ^ ) "verification ") unreadable)

(* What a sweep recovers, and how many records are malformed. Records are
   listed in no order a test may count on. *)
let expect_sweep store expected malformed =
  let recovery, found = loaded_or_fail
    (O.all_pending_commits ~terminal_pending:(fun _ -> Ok false) ~store ~installation_id:"i" ~package_id:"p") in
  assert (ids_of recovery.pending = expected);
  assert (recovery.unreadable = []);
  assert (found = malformed)

let test_pending_commits_answer_for_the_given_verifications () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ignore (judged_first ~store ~verification_id:"vrf-named");
  ignore (judged_first ~store ~verification_id:"vrf-other");
  (* A refused attempt and one that was only captured are not commits to recover. *)
  ignore (refused_first ~store ~verification_id:"vrf-refused");
  ignore (retained_first ~store ~verification_id:"vrf-captured");
  (* Only the given verifications are answered, each once, sorted by id. *)
  expect_pending store ["vrf-named"] [] ["vrf-named"; "vrf-fresh"];
  expect_pending store [] [] ["vrf-refused"; "vrf-captured"];
  expect_pending store ["vrf-named"] [] ["vrf-named"; "vrf-named"];
  expect_pending store ["vrf-named"; "vrf-other"] [] ["vrf-other"; "vrf-named"];
  expect_pending store [] [] [];
  (* A blank id is a wrong key, not a store that may come back. *)
  (match pending store [" "] with
   | {pending=[]; unreadable=[ (_, O.Corrupt_original _) ]} -> ()
   | {pending; unreadable} ->
       failwith ("a blank verification id must be reported as a wrong key: "
         ^ string_of_int (List.length pending) ^ " kept, "
         ^ string_of_int (List.length unreadable) ^ " unreadable"))

let test_pending_commits_read_past_a_refused_attempt () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  (* The first attempt was refused for good and the retry it asked for opened
     attempt 1. The record to recover is the child. *)
  ignore (refused_first ~store ~verification_id:"vrf-retried");
  assert (next_with ~lookup:(fun () -> Ok current_lookup) store "vrf-retried" = Ok 1);
  expect_pending store [] [] ["vrf-retried"];
  let child = loaded_or_fail (O.load ~store ~verification_id:"vrf-retried" ~attempt:1) in
  judged ~store ~verification_id:"vrf-retried" ~attempt:1 child;
  expect_pending store ["vrf-retried"] [] ["vrf-retried"];
  ignore (judged_first ~store ~verification_id:"vrf-first");
  expect_pending store ["vrf-first"; "vrf-retried"] [] ["vrf-retried"; "vrf-first"]

(* The unreadable record is named with why. It is not an empty answer for its
   verification, and it does not hold back the other. *)
let test_an_unreadable_record_is_named_and_the_others_recover () =
  List.iter (fun (what,damage) ->
    with_workspace @@ fun base_path ->
    let store = tmp_store base_path in
    damage store;
    ignore (judged_first ~store ~verification_id:"readable");
    (match pending store ["damaged"] with
     | {pending=[]; unreadable=[ (_, (O.Corrupt_original _ | O.Load_store_unavailable _)) ]} -> ()
     | {pending; unreadable} ->
         failwith (what ^ ": an unreadable record must be named, not read as nothing: "
           ^ string_of_int (List.length pending) ^ " kept, "
           ^ string_of_int (List.length unreadable) ^ " unreadable"));
    expect_pending store ["readable"] ["damaged"] ["damaged"; "readable"]) damaged_records

(* A sweep names no verification. Every record is asked, and one that is not a
   record of a review is counted. *)
let test_a_sweep_recovers_what_any_record_left () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  expect_sweep store [] 0;
  ignore (judged_first ~store ~verification_id:"vrf-judged");
  ignore (refused_first ~store ~verification_id:"vrf-refused");
  ignore (retained_first ~store ~verification_id:"vrf-captured");
  ignore (refused_first ~store ~verification_id:"vrf-retried");
  assert (next_with ~lookup:(fun () -> Ok current_lookup) store "vrf-retried" = Ok 1);
  expect_sweep store ["vrf-judged"] 0;
  let child = loaded_or_fail (O.load ~store ~verification_id:"vrf-retried" ~attempt:1) in
  judged ~store ~verification_id:"vrf-retried" ~attempt:1 child;
  expect_sweep store ["vrf-judged"; "vrf-retried"] 0;
  let captured = fixture_get (O.attempt_request_id ~verification_id:"vrf-captured" ~attempt:0) in
  write (stored_file store "tool-request-owners" (Agent_core_sha256.hex captured)) "{";
  expect_sweep store ["vrf-judged"; "vrf-retried"] 1

(* Only [O.remove_over] removes the record of an attempt, of a review that no
   Task waits for. Were one taken out by hand while the Task waits, the review
   would start again at the missing number, without the
   judgment the later attempt holds. That attempt keeps its record, and a sweep
   still finds it. *)
let test_a_review_starts_again_at_a_missing_record () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let verification_id = "vrf-gapped" in
  ignore (refused_first ~store ~verification_id);
  assert (next_with ~lookup:(fun () -> Ok current_lookup) store verification_id = Ok 1);
  let stayed = loaded_or_fail (O.load ~store ~verification_id ~attempt:1) in
  judged ~store ~verification_id ~attempt:1 stayed;
  expect_pending store [verification_id] [] [verification_id];
  let first = fixture_get (O.attempt_request_id ~verification_id ~attempt:0) in
  Sys.remove (stored_file store "tool-request-owners" (Agent_core_sha256.hex first));
  expect_pending store [] [] [verification_id];
  expect_sweep store [verification_id] 0;
  assert (selected_next store verification_id = Ok 0);
  ignore (refused_first ~store ~verification_id);
  let moved = { current_lookup with V.authority_digest = String.make 64 'd' } in
  next_refused "another original at the next number"
    (next_with ~lookup:(fun () -> Ok moved) store verification_id);
  let still = loaded_or_fail (O.load_retained ~store ~verification_id ~attempt:1
    ~installation_id:"i" ~package_id:"p") in
  assert (Yojson.Safe.equal (V.to_json (O.original still)) (V.to_json stayed));
  match Progress.phase (O.progress still) with
  | Progress.Judged _ -> ()
  | _ -> failwith "the attempt that stayed must keep its judgment"

module Receipt = Masc.Lane_addon_request_receipt
module Startup = Server_runtime_startup_maintenance

type ending =
  | Committed_and_told  (** The Task was seen to hold the verdict, and the registry was told. *)
  | Committed
  | Found_the_task_elsewhere

(* A review as far as [ending]. *)
let ended ending ~store ~verification_id ~attempt original =
  judged ~store ~verification_id ~attempt original;
  let told stage =
    let receipt = fixture_get (Receipt.make ~observed_at:1.0 ~payload:(`Assoc [ "row", `String verification_id ])) in
    [ Progress.Observer (Receipt.Intended (stage, receipt))
    ; Progress.Observer (Receipt.Recorded (stage, receipt.Receipt.digest))
    ]
  in
  let task version = `Assoc [ "version", `Int version ] in
  let commit = Progress.Commit_intended { before = task 1; after = task 2 } in
  let last =
    match ending with
    | Committed_and_told -> Progress.Commit_observed (task 2) :: told Receipt.Completion
    | Committed -> [ Progress.Commit_observed (task 2) ]
    | Found_the_task_elsewhere -> Progress.Commit_conflicted (task 3) :: told Receipt.Completion
  in
  let retained = loaded_or_fail
    (O.load_retained ~store ~verification_id ~attempt ~installation_id:"i" ~package_id:"p") in
  ignore (loaded_or_fail (O.advance_events ~store retained (told Receipt.Registration @ (commit :: last))))

let ended_first ending ~store ~verification_id =
  ended ending ~store ~verification_id ~attempt:0 (retained_first ~store ~verification_id)

(* A refused first attempt and a second one as far as [ending]. *)
let ended_second ending ~store ~verification_id =
  ignore (refused_first ~store ~verification_id);
  assert (next_with ~lookup:(fun () -> Ok current_lookup) store verification_id = Ok 1);
  loaded_or_fail (O.load ~store ~verification_id ~attempt:1)
  |> ended ending ~store ~verification_id ~attempt:1

let record_file store verification_id attempt =
  let request_id = fixture_get (O.attempt_request_id ~verification_id ~attempt) in
  stored_file store "tool-request-owners" (Agent_core_sha256.hex request_id)

let digest_of store verification_id attempt =
  fixture_get (V.digest (loaded_or_fail (O.load ~store ~verification_id ~attempt)))

(* Every time in these tests is told from [now]; the files say when they were
   last written. *)
let now = 1_800_000_000.0
let days count = float_of_int count *. Masc_time_constants.day
let written path ~days_ago =
  let time = now -. days days_ago in
  Unix.utimes path time time

let test_only_a_review_that_is_over_is_removed () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let remove () = loaded_or_fail (O.remove_over ~store ~written_before:(now -. days 14)) in
  assert (remove () = { O.removed_digests = []; left = [] });
  ended_first Committed_and_told ~store ~verification_id:"vrf-over";
  ended_second Committed_and_told ~store ~verification_id:"vrf-asked-twice";
  ended_first Committed_and_told ~store ~verification_id:"vrf-recent";
  let waits =
    [ "vrf-captured", (fun id -> ignore (retained_first ~store ~verification_id:id))
    ; "vrf-refused", (fun id -> ignore (refused_first ~store ~verification_id:id))
    ; "vrf-judged", (fun id -> judged_first ~store ~verification_id:id)
    ; "vrf-untold", (fun id -> ended_first Committed ~store ~verification_id:id)
    ; "vrf-elsewhere", (fun id -> ended_first Found_the_task_elsewhere ~store ~verification_id:id)
    ]
  in
  List.iter (fun (id, make) -> make id) waits;
  let old = [ "vrf-over", 0; "vrf-asked-twice", 0; "vrf-asked-twice", 1 ] in
  let digests = List.map (fun (id, attempt) -> digest_of store id attempt) old in
  List.iter (fun (id, attempt) -> written (record_file store id attempt) ~days_ago:15)
    (old @ List.map (fun (id, _) -> id, 0) waits);
  written (record_file store "vrf-recent" 0) ~days_ago:13;
  let removal = remove () in
  assert (removal.left = []);
  assert (List.sort String.compare removal.removed_digests = List.sort String.compare digests);
  List.iter2 (fun (id, attempt) digest ->
    assert (O.load ~store ~verification_id:id ~attempt = Error O.Not_found);
    assert (not (Sys.file_exists (stored_file store "tool-request-bodies" digest)))) old digests;
  List.iter (fun id -> ignore (loaded_or_fail (O.load ~store ~verification_id:id ~attempt:0)))
    ("vrf-recent" :: List.map fst waits);
  assert (remove () = { O.removed_digests = []; left = [] })

(* A stop in the middle leaves the attempts from some number on. *)
let test_what_a_stop_left_of_a_review_goes_next_time () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ended_second Committed_and_told ~store ~verification_id:"vrf-cut";
  let digest = digest_of store "vrf-cut" 1 in
  written (record_file store "vrf-cut" 1) ~days_ago:15;
  Sys.remove (record_file store "vrf-cut" 0);
  let removal = loaded_or_fail (O.remove_over ~store ~written_before:(now -. days 14)) in
  assert (removal = { O.removed_digests = [ digest ]; left = [] })

(* One attempt written since holds back the whole review. Without it the ones
   left would be a chain that does not start or does not end. *)
let test_a_review_with_a_recent_attempt_stays_whole () =
  List.iter (fun recent ->
    with_workspace @@ fun base_path ->
    let store = tmp_store base_path in
    ended_second Committed_and_told ~store ~verification_id:"vrf-split";
    List.iter (fun attempt ->
      written (record_file store "vrf-split" attempt) ~days_ago:(if attempt = recent then 13 else 15)) [ 0; 1 ];
    let removal = loaded_or_fail (O.remove_over ~store ~written_before:(now -. days 14)) in
    assert (removal = { O.removed_digests = []; left = [] });
    List.iter (fun attempt ->
      ignore (loaded_or_fail (O.load ~store ~verification_id:"vrf-split" ~attempt))) [ 0; 1 ]) [ 0; 1 ]

(* The record is gone and its original is not: what a stop between the two
   leaves. No record leads to that original any more. *)
let test_an_original_left_without_its_record_goes_next_time () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let remove () = loaded_or_fail (O.remove_over ~store ~written_before:(now -. days 14)) in
  ended_first Committed_and_told ~store ~verification_id:"vrf-over";
  let digest = digest_of store "vrf-over" 0 in
  written (record_file store "vrf-over" 0) ~days_ago:15;
  let body = stored_file store "tool-request-bodies" digest in
  let aside = Filename.concat base_path "aside" in
  Unix.rename body aside;
  Unix.mkdir body 0o700;
  let stopped = remove () in
  assert (stopped.removed_digests = []);
  assert (List.length stopped.left = 1);
  assert (not (Sys.file_exists (record_file store "vrf-over" 0)));
  Unix.rmdir body;
  Unix.rename aside body;
  assert (remove () = { O.removed_digests = [ digest ]; left = [] });
  assert (not (Sys.file_exists body));
  assert (remove () = { O.removed_digests = []; left = [] })

(* A record that cannot be removed keeps the later ones of its group, and no
   other group. *)
let test_a_group_stops_at_the_record_it_cannot_remove () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let digest name = Agent_core_sha256.hex name in
  let record name = stored_file store "tool-request-owners" (digest name) in
  let body name = stored_file store "tool-request-bodies" (digest name) in
  List.iter (fun path -> Fs_compat.mkdir_p (Filename.dirname path)) [ record "a"; body "a" ];
  List.iter (fun name -> write (record name) "{}"; write (body name) "{}") [ "a"; "c"; "d" ];
  Unix.mkdir (record "b") 0o700;
  write (body "b") "{}";
  let group = List.map (fun name -> name, digest name) in
  let removal =
    fixture_get (Store.remove_tool_requests store ~scope:fixture_scope [ group [ "a"; "b"; "c" ]; group [ "d" ] ]) in
  assert (removal.removed_digests = List.sort String.compare [ digest "a"; digest "d" ]);
  assert (List.length removal.not_removed = 1);
  List.iter (fun name ->
    assert (not (Sys.file_exists (record name)));
    assert (not (Sys.file_exists (body name)))) [ "a"; "d" ];
  List.iter (fun name ->
    assert (Sys.file_exists (record name));
    assert (Sys.file_exists (body name))) [ "b"; "c" ]

(* An old record that cannot be read is named and holds back no other. A recent
   one is not opened. *)
let test_an_unreadable_old_record_stays_and_the_others_go () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  ended_first Committed_and_told ~store ~verification_id:"vrf-over";
  let digest = digest_of store "vrf-over" 0 in
  written (record_file store "vrf-over" 0) ~days_ago:15;
  let mislabelled, _ =
    routing_fixture ~supported:true store ~key_id:"mislabelled" ~summary_id:"other" ~body_id:"mislabelled" () in
  let mislabelled = stored_file store "tool-request-owners" (Agent_core_sha256.hex mislabelled) in
  written mislabelled ~days_ago:15;
  let damaged id ~days_ago =
    ignore (retained_first ~store ~verification_id:id);
    write (record_file store id 0) "{";
    written (record_file store id 0) ~days_ago
  in
  damaged "vrf-damaged" ~days_ago:15;
  damaged "vrf-damaged-lately" ~days_ago:13;
  let removal = loaded_or_fail (O.remove_over ~store ~written_before:(now -. days 14)) in
  assert (removal.removed_digests = [ digest ]);
  assert (List.length removal.left = 2);
  List.iter (fun path -> assert (Sys.file_exists path))
    [ mislabelled; record_file store "vrf-damaged" 0; record_file store "vrf-damaged-lately" 0 ]

(* The start of the server removes the folder of each review it removes, and
   says which one it could not. *)
let test_the_folder_of_a_removed_review_goes_with_it () =
  with_workspace @@ fun base_path ->
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  Fs_compat.mkdir_p masc_root;
  let store = Store.create ~root:(Store.directory ~masc_dir:masc_root) in
  let folder id =
    let path =
      Filename.concat (Filename.concat masc_root Masc.Verifier_review_execution.dirname) (digest_of store id 0) in
    Fs_compat.mkdir_p path;
    write (Filename.concat path "session.json") "{}";
    path
  in
  let reviewed id ~days_ago =
    ended_first Committed_and_told ~store ~verification_id:id;
    let path = folder id in
    written (record_file store id 0) ~days_ago;
    path
  in
  let over = reviewed "vrf-over" ~days_ago:15 in
  let recent = reviewed "vrf-recent" ~days_ago:13 in
  let stuck = reviewed "vrf-stuck" ~days_ago:15 in
  Unix.mkfifo (Filename.concat stuck "pipe") 0o600;
  match Startup.prune_finished_verifier_reviews ~now ~base_path ~days:14 () with
  | Error detail -> failwith detail
  | Ok { removed_reviews; left } ->
    assert (removed_reviews = 2);
    assert (List.length left = 1);
    assert (not (Sys.file_exists over));
    assert (Sys.file_exists recent);
    assert (Sys.file_exists stuck)

(* The jobs whose name ends in [name] that pool workers have run. *)
let jobs_on_the_pool name =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:name (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

(* An original is written out and hashed when it is prepared, when it is
   retained and when it is read back. A worker does each, and it names the
   original as a caller in place does. *)
let test_an_original_is_hashed_on_the_pool () =
  with_workspace @@ fun base_path ->
  let store = tmp_store base_path in
  let verification_id = "vrf-pool" in
  let prepare () = make_original ~verification_id ~attempt:0 in
  let in_place = prepare () in
  let digest original = fixture_get (V.digest original) in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let seals () = jobs_on_the_pool "Verifier_review_original.seal" in
  let written () = jobs_on_the_pool "named_body", jobs_on_the_pool "save_tool_request_body" in
  let before = seals () in
  let original = prepare () in
  assert (seals () = before + 1);
  assert (String.equal (digest original) (digest in_place));
  let named, saved = written () in
  (match O.retain ~store ~verification_id ~attempt:0 ~installation_id:"i" ~package_id:"p" original with
   | Ok () -> ()
   | Error err -> failwith ("retain failed: " ^ string_of_retain_error err));
  assert (written () = (named + 1, saved + 1));
  let before = seals () in
  let loaded = loaded_or_fail (O.load ~store ~verification_id ~attempt:0) in
  assert (seals () = before + 1);
  assert (Yojson.Safe.equal (V.to_json loaded) (V.to_json in_place));
  (* Bytes under another original's name are refused from the pool too. *)
  assert (Result.is_error
    (Store.save_tool_request_body store ~scope:O.scope ~request_digest:(digest in_place) "{}"))

let () =
  test_an_original_is_hashed_on_the_pool ();
  test_before_dispatch_refusal_opens_the_next_attempt_with_current_lookup ();
  test_unreadable_before_dispatch_refusal_opens_nothing ();
  test_before_dispatch_refusal_from_another_original_opens_nothing ();
  test_intended_successor_after_a_before_dispatch_refusal_is_restored ();
  test_retry_successor_asks_with_current_lookup ();
  test_retry_with_a_changed_question_opens_nothing ();
  test_retry_without_lookup_authority_opens_nothing ();
  test_intended_successor_is_restored_without_preparing_authority ();
  test_round_trip ();
  test_retain_is_idempotent ();
  test_different_original_at_same_key_rejected ();
  test_different_destination_rejected ();
  test_retry_is_new_attempt ();
  test_load_not_found ();
  test_negative_attempt_is_a_wrong_key_for_every_entry ();
  test_a_refused_save_is_not_a_store_that_may_come_back ();
  test_a_damaged_record_stops_its_own_review_only ();
  test_pending_commits_answer_for_the_given_verifications ();
  test_pending_commits_read_past_a_refused_attempt ();
  test_an_unreadable_record_is_named_and_the_others_recover ();
  test_a_sweep_recovers_what_any_record_left ();
  test_a_review_starts_again_at_a_missing_record ();
  test_retained_commits_check_each_record_they_read ();
  test_only_a_review_that_is_over_is_removed ();
  test_what_a_stop_left_of_a_review_goes_next_time ();
  test_a_review_with_a_recent_attempt_stays_whole ();
  test_an_original_left_without_its_record_goes_next_time ();
  test_a_group_stops_at_the_record_it_cannot_remove ();
  test_an_unreadable_old_record_stays_and_the_others_go ();
  test_the_folder_of_a_removed_review_goes_with_it ();
  print_endline "test_verifier_review_owner: all tests passed"
