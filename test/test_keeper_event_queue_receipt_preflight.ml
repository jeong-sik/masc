open Alcotest

module D = Masc.Keeper_durable_store
module R = Masc.Keeper_paused_work_disposition_receipt
module L = Masc.Keeper_reaction_ledger
module Q = Keeper_event_queue
module S = Keeper_event_queue_state

let ok = function Ok x -> x | Error msg -> fail msg
let keeper_name = "audit"
let occurrence_id = "wakeup"
let write path bytes =
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun out -> output_string out bytes)

let workspace f () =
  let base_path = Filename.temp_dir "receipt-audit-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> f base_path)

let audit base_path id =
  match D.preflight_scan id with
  | Some scan -> D.run scan ~base_path
  | None -> fail "missing deployment audit"

let counted base_path id rows refused =
  let report = ok (audit base_path id) in
  check (pair int int) "rows examined and refused" (rows, refused)
    (report.rows, report.refused);
  check bool "first error present only on refusal" (refused > 0)
    (Option.is_some report.first_refusal)

let schedule_path base_path occurrence_id =
  L.For_testing.schedule_occurrence_receipt_path ~base_path ~keeper_name ~occurrence_id

let schedule_bytes () =
  let wake : Q.stimulus =
    {post_id=occurrence_id; arrived_at=1.; urgency=Normal
    ; payload=Schedule_due
        {occurrence_id; schedule_instance_id="instance"; schedule_id="schedule"
        ; due_at=1.; title=None; message="due"; payload_digest="digest"; result_delivery=None}} in
  let state = S.with_pending (Q.enqueue Q.empty wake) S.empty in
  let selection = List.hd (S.pending_selections state) in
  let staged, _ = ok (S.terminalize_pending_turn_completed ~applied_at:2. ~selection state) in
  let entry = List.hd (S.transition_outbox staged) in
  S.durable_of_projected_receipt entry.receipt
  |> S.durable_disposition_to_yojson |> Yojson.Safe.to_string

let register base_path =
  let root = Common.keepers_runtime_dir_of_base ~base_path in
  let meta = ok (Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String keeper_name; "trace_id", `String "audit-trace"])) in
  write (Filename.concat root (keeper_name ^ ".json"))
    (Masc.Keeper_meta_json.meta_to_json meta |> Yojson.Safe.to_string)

let schedule base_path =
  let store = D.Id.Keeper_reaction_ledger in
  let path = schedule_path base_path occurrence_id in
  counted base_path store 0 0;
  check bool "audit did not create the receipt directory" false
    (Sys.file_exists (Filename.dirname path));
  let bytes = schedule_bytes () in
  write path bytes;
  check bool "point lookup succeeds" true
    (Option.is_some (ok (L.schedule_occurrence_receipt_result ~base_path ~keeper_name ~occurrence_id)));
  counted base_path store 1 0;
  register base_path;
  counted base_path store 1 0;
  let other = schedule_path base_path "another" in
  write other bytes;
  check bool "the other occurrence refuses the same bytes" true
    (Result.is_error (L.schedule_occurrence_receipt_result
       ~base_path ~keeper_name ~occurrence_id:"another"));
  counted base_path store 2 1;
  write path "{";
  counted base_path store 2 2;
  check string "audit preserves refused data" bytes
    (In_channel.with_open_bin other In_channel.input_all)

let schedule_aliases base_path =
  let store = D.Id.Keeper_reaction_ledger in
  let canonical = schedule_path base_path occurrence_id in
  let runtime = Common.masc_dir_from_base_path ~base_path in
  let nested = Common.masc_dir_from_base_path ~base_path:runtime in
  let bases = [base_path; runtime; nested] in
  let bytes = schedule_bytes () in
  let read base_path = L.schedule_occurrence_receipt_result
      ~base_path ~keeper_name ~occurrence_id in
  List.iter (fun root ->
    counted root store 0 0;
    check bool "no copies" true (read root = Ok None)) bases;
  let ambiguous = Common.masc_dir_from_base_path ~base_path:nested in
  let module P = Keeper_event_queue_persistence in
  let owner root = P.resolve_owner_identity ~base_path:root ~keeper_name in
  let expected = owner base_path |> Result.map_error P.owner_identity_error_to_string |> ok in
  List.iter (fun root ->
    match owner root with
    | Error e -> fail (P.owner_identity_error_to_string e)
    | Ok actual -> check bool "one queue owner" true (P.owner_identity_equal expected actual))
    bases;
  check bool "re-resolving cannot change the queue owner" true (Result.is_error (owner ambiguous));
  check bool "ambiguous root has no receipt authority" true (Result.is_error (read ambiguous));
  check bool "no preflight on a different owner" true (Result.is_error (audit ambiguous store));
  check bool "the writer cannot create an unprojectable entry" true
    (Result.is_error (P.enqueue_stimulus_if_absent_result
       ~base_path:ambiguous ~keeper_name
       { Q.post_id = "cannot-project"; urgency = Normal; arrived_at = 1.; payload = Bootstrap }));
  check bool "no store created by a lookup or refused insert" false (Sys.file_exists runtime);
  let observe_conflict rows =
    List.iter (fun root ->
      counted root store rows 1;
      check bool "misplaced evidence prevents reuse" true (Result.is_error (read root)))
      bases
  in
  List.iter (fun root ->
    let misplaced = schedule_path root occurrence_id in
    write misplaced bytes;
    observe_conflict 1;
    write canonical bytes;
    observe_conflict 2;
    check string "preflight preserves misplaced evidence" bytes
      (In_channel.with_open_bin misplaced In_channel.input_all);
    Sys.remove misplaced;
    List.iter (fun alias ->
      counted alias store 1 0;
      check bool "alias sees the canonical receipt" true (Option.is_some (ok (read alias))))
      bases;
    Sys.remove canonical)
    [runtime; nested]

let hash s = Agent_core_sha256.(digest_string s |> to_hex)

let paused_path base_path name id =
  let root = Common.masc_dir_from_base_path ~base_path in
  Filename.concat
    (Filename.concat
       (Filename.concat root ("paused-work-dispositions-" ^ R.store_version))
       ("keeper-" ^ hash name))
    ("operation-" ^ hash id ^ ".json")

let resume () =
  let receipt : R.t =
    {keeper_name; operator_operation_id="resume"; operation=Resume_owner
    ; requested_at=1.; expected_trace_id=ok (Keeper_id.Trace_id.of_string "current")} in
  R.to_yojson receipt |> Yojson.Safe.to_string

let paused base_path =
  let store = D.Id.Disposition_receipts in
  counted base_path store 0 0;
  let path = paused_path base_path keeper_name "resume" in
  let bytes = resume () in
  write path bytes;
  counted base_path store 1 0;
  let misplaced = paused_path base_path keeper_name "transfer" in
  write misplaced bytes;
  let config = Masc.Workspace.default_config base_path in
  check bool "runtime rejects the wrong operation" true
    (Result.is_error (R.load config ~keeper_name ~operator_operation_id:"transfer"));
  counted base_path store 2 1;
  write (paused_path base_path "other" "resume") bytes;
  counted base_path store 3 2;
  check string "preflight leaves the original" bytes
    (In_channel.with_open_bin path In_channel.input_all)

let paused_source_clocks base_path =
  let trace = ok (Keeper_id.Trace_id.of_string "current") in
  let receipt operation : R.t =
    {keeper_name; operator_operation_id="operation"; operation
    ; requested_at=1.; expected_trace_id=trace} in
  let transfer due_at =
    let source : Q.stimulus =
      {post_id=occurrence_id; arrived_at=1.; urgency=Normal
      ; payload=Schedule_due
          {occurrence_id; schedule_instance_id="instance"; schedule_id="schedule"
          ; due_at; title=None; message="due"; payload_digest="digest"; result_delivery=None}}
    in
    receipt (Transfer_owner
      {from_keeper=keeper_name; to_keeper="other"; target_trace_id=trace
      ; source; source_incarnation=1L; continuation_binding=No_channel})
  in
  let ack arrived_at =
    let result : Q.hitl_resolution =
      {approval_id="one"; decision=Hitl_approved
      ; channel=Keeper_continuation_channel.unrouted "audit"} in
    let source : Q.stimulus =
      {post_id="hitl-approval:one"; arrived_at; urgency=Normal; payload=Hitl_resolved result}
    in
    receipt (Ack_source_terminal
      {source; source_incarnation=1L; source_receipt=Hitl_terminal result})
  in
  let path = paused_path base_path keeper_name "operation" in
  let write_receipt row =
    write path (R.to_yojson row |> Yojson.Safe.pretty_to_string)
  in
  List.iter (fun make ->
    let valid = make (-0.) in
    check bool "finite source round trips" true
      (R.equal valid (ok (R.of_yojson (R.to_yojson valid))));
    write_receipt valid;
    counted base_path D.Id.Disposition_receipts 1 0;
    let damaged = make infinity in
    write_receipt damaged;
    counted base_path D.Id.Disposition_receipts 1 1;
    check bool "nonfinite source refused" true
      (Result.is_error (R.of_yojson (R.to_yojson damaged))))
    [transfer; ack]

let unsafe_directory target store base_path =
  let path = target base_path in
  write (Filename.dirname path) "not a directory";
  check bool "failed discovery cannot certify an empty store" true
    (Result.is_error (audit base_path store))

let linked_file path bytes store base_path =
  let link = path base_path in
  let file = Filename.concat base_path "other-file" in
  write file (bytes ());
  Fs_compat.mkdir_p (Filename.dirname link);
  Unix.symlink file link;
  counted base_path store 1 1;
  check string "link left in place" file (Unix.readlink link)

let misplaced_ledger base_path =
  let runtime = Common.masc_dir_from_base_path ~base_path in
  let generation = Filename.basename (L.store_dir ~base_path ~keeper_name) in
  let path = Dated_jsonl.Store.reaction_ledger
      (Dated_jsonl.Store.root_of_base_path ~base_path:runtime) ~keeper:keeper_name ~generation
      |> Dated_jsonl.Store.dir in
  Fs_compat.mkdir_p path;
  List.iter (fun alias ->
    check bool "an unregistered misplaced ledger is visible to preflight" true
      (Result.is_error (audit alias D.Id.Keeper_reaction_ledger)))
    [base_path; runtime]

let alias_blocker base_path =
  let runtime = Common.masc_dir_from_base_path ~base_path in
  let nested = Common.masc_dir_from_base_path ~base_path:runtime in
  let roots = [base_path; runtime; nested] in
  let store = D.Id.Keeper_reaction_ledger in
  List.iter (fun registered ->
    register registered;
    List.iter (fun blocked ->
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:blocked) keeper_name in
      write dir "blocked";
      check bool "receipt cannot be read" true
        (Result.is_error (L.schedule_occurrence_receipt_result ~base_path ~keeper_name ~occurrence_id));
      check bool "preflight cannot pass a blocked owner" true
        (Result.is_error (audit base_path store));
      Sys.remove dir) roots;
    Sys.remove (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:registered)
                  (keeper_name ^ ".json"))) roots

let registered_keeper base_path =
  let store = D.Id.Keeper_reaction_ledger in
  let root = Common.keepers_runtime_dir_of_base ~base_path in
  register base_path;
  List.iter (fun dir -> Fs_compat.mkdir_p (Filename.concat root dir))
    Common.keepers_root_store_dirnames;
  let siblings = ["audit.decisions.jsonl"; "audit.decisions.jsonl.1"; "notes"; "audit.lock"] in
  List.iter (fun name -> write (Filename.concat root name) "sibling") siblings;
  let dir = Filename.concat root keeper_name in
  counted base_path store 0 0;
  check bool "no directory created" false (Sys.file_exists dir);
  write dir "not a directory";
  check bool "runtime cannot read this Keeper" true
    (Result.is_error (L.schedule_occurrence_receipt_result ~base_path ~keeper_name ~occurrence_id));
  check bool "audit cannot pass a registered Keeper blocked by a file" true
    (Result.is_error (audit base_path store));
  List.iter (fun name ->
    check string "unrelated file preserved" "sibling"
      (In_channel.with_open_bin (Filename.concat root name) In_channel.input_all)) siblings

let metadata_directory base_path =
  let root = Common.keepers_runtime_dir_of_base ~base_path in
  Fs_compat.mkdir_p (Filename.concat root "audit.json");
  write (Filename.concat root "audit") "unrelated";
  counted base_path D.Id.Keeper_reaction_ledger 0 0

let () =
  run "Queue receipt preflight"
    [ "readers",
      [ test_case "retired schedule receipts" `Quick (workspace schedule)
      ; test_case "canonical and misplaced schedule receipts" `Quick (workspace schedule_aliases)
      ; test_case "paused operation and Keeper identity" `Quick (workspace paused)
      ; test_case "paused source clocks" `Quick (workspace paused_source_clocks) ]
    ; "discovery",
      [ test_case "known owner beside ordinary files" `Quick (workspace registered_keeper)
      ; test_case "misplaced reaction ledger" `Quick (workspace misplaced_ledger)
      ; test_case "registered owner blocked through an alias" `Quick (workspace alias_blocker)
      ; test_case "a directory is not a metadata file" `Quick (workspace metadata_directory)
      ; test_case "scheduled occurrence directory" `Quick
          (workspace (unsafe_directory (fun base -> schedule_path base occurrence_id)
                        D.Id.Keeper_reaction_ledger))
      ; test_case "paused Keeper directory" `Quick
          (workspace (unsafe_directory (fun base -> paused_path base keeper_name "resume")
                        D.Id.Disposition_receipts))
      ; test_case "schedule file link" `Quick
          (workspace (linked_file (fun base -> schedule_path base occurrence_id)
                        schedule_bytes D.Id.Keeper_reaction_ledger))
      ; test_case "paused receipt link" `Quick
          (workspace (linked_file (fun base -> paused_path base keeper_name "resume")
                        resume D.Id.Disposition_receipts)) ] ]
