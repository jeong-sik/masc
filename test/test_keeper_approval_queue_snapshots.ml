open Test_keeper_approval_queue_fixture

module AQ = Masc.Keeper_approval_queue

module Rule_types = Keeper_approval_queue_rules_types

(* The snapshot file itself, for the cases about a file the store must not
   touch. *)
let read_pending_snapshot_file ~base_path =
  Yojson.Safe.from_file (AQ.For_testing.pending_store_path ~base_path)
;;

(* The Gate projection is cached under a key built from
   [store_revision_for_workspace], so any write that changes what the queue
   publishes has to move that number. It did not: only the availability
   transitions moved it, and the dashboard kept serving a resolved approval as
   still pending for the cache's whole life. Operators answered the same row
   again on the next poll -- one live approval carries three [resolved] audit
   rows from a single actor. Both halves are asserted, because an enqueue that
   never reaches a reader and a resolution that never leaves one are the same
   defect from opposite ends. *)
let test_queue_writes_advance_the_projection_revision () =
  let base_path = temp_dir () in
  let keeper_name = "queue-revision-cache" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let installed = AQ.store_revision_for_workspace ~base_path in
       let approval_id =
         submit_with_context
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "revision" ])
           ()
       in
       let after_enqueue = AQ.store_revision_for_workspace ~base_path in
       Alcotest.(check bool)
         "an enqueued ask advances the projection revision"
         true
         (after_enqueue > installed);
       (match aq_resolve ~base_path ~id:approval_id
                ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       Alcotest.(check bool)
         "a resolved ask advances the projection revision"
         true
         (AQ.store_revision_for_workspace ~base_path > after_enqueue))
;;

(* What the box refused is written on the row and read back
   after a restart, so the judge that runs later sees what the gate saw. *)
let test_an_observation_survives_the_row_round_trip () =
  let base_path = temp_dir () in
  let keeper_name = "queue-observation" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ensure_keeper_exists ~base_path ~keeper_name;
       let refusal : Rule_types.observed_refusal =
         { observed_refusal_kind = Rule_types.Setup_failed
         ; observed_status = Rule_types.Observed_exit 127
         ; observed_stderr = "masc-exec-shim: Unix.Unix_error(Unix.ENOENT, \"chdir\", \"/w\")"
         ; observed_stderr_omitted_bytes = 0
         }
       in
       let id =
         match
           AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
             ~keeper_name
             ~tool_name:"external-effect"
             ~call_summary:None
             ~input:(`Assoc [ "argv", `List [ `String "touch"; `String "w" ] ])
             ~base_path
             ~observation:refusal
             ()
         with
         | Ok { approval_id; _ } -> approval_id
         | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
       in
       Alcotest.(check bool)
         "the row carries the refusal"
         true
         ((pending_entry_exn id).observation = Some refusal);
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       Alcotest.(check bool)
         "and still does after a restart reads it back"
         true
         ((pending_entry_exn id).observation = Some refusal);
       let bare =
         match submit ~base_path ~keeper_name ~input:(`Assoc [ "argv", `List [ `String "ls" ] ]) with
         | id -> id
       in
       Alcotest.(check bool)
         "a row with no box run carries none"
         true
         (Option.is_none (pending_entry_exn bare).observation))
;;

let test_delivery_wire_shape_drops_request_context () =
  let base_path = temp_dir () in
  let keeper_name = "queue-delivery-context" in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       (* Stands in for the production capture, which is the whole outer turn
          (history_messages + system prompts). Padded so a regression that
          re-inlines it into the delivery shows up in the byte assertion below,
          not only in the shape assertions. *)
       let bulky_history =
         List.init 64 (fun i ->
           `String (Printf.sprintf "outer turn message %d %s" i (String.make 256 'x')))
       in
       let request_context =
         `Assoc
           [ ( "initial"
             , `Assoc
                 [ "history_messages", `List bulky_history
                 ; "base_system_prompt", `String (String.make 512 'b')
                 ] )
           ; "completed_tool_calls", `List []
           ]
       in
       let context_bytes = String.length (Yojson.Safe.to_string request_context) in
       let id =
         submit_with_context
           ~turn_id:7
           ~request_context
           ~base_path
           ~keeper_name
           ~input:(`Assoc [ "target", `String "document" ])
           ()
       in
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       let open Yojson.Safe.Util in
       let delivery_entry =
         read_pending_snapshot ~base_path
         |> member "deliveries"
         |> to_list
         |> List.map (fun delivery -> delivery |> member "entry")
         |> List.find_opt (fun entry ->
           String.equal (entry |> member "id" |> to_string) id)
       in
       (match delivery_entry with
        | None -> Alcotest.fail "approved request did not persist a delivery"
        | Some delivery_entry ->
          Alcotest.check yojson
            "delivery drops the summary-only request context"
            `Null
            (delivery_entry |> member "request_context");
          Alcotest.check yojson
            "delivery drops the context version marker"
            `Null
            (delivery_entry |> member "request_context_version"));
       let snapshot_bytes =
         String.length (Yojson.Safe.to_string (read_pending_snapshot ~base_path))
       in
       Alcotest.(check bool)
         (Printf.sprintf
            "resolved snapshot (%d bytes) stays under the dropped context (%d bytes)"
            snapshot_bytes
            context_bytes)
         true
         (snapshot_bytes < context_bytes);
       (* The trimmed delivery shape must still load: the reader keys the
          version field off request_context presence, so absent is legal. *)
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path))
;;

let test_malformed_snapshot_fails_install_and_is_observed () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       write_pending_snapshot
         ~base_path
         (`Assoc
            [ "version", `Int 14
            ; "generation", `Int 1
            ; "next_sequence", `Int 1
            ; "pending", `String "malformed-pending-array"
            ; "deliveries", `List []
            ]);
       let before =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       (match AQ.install_persistence ~base_path with
        | Ok _ -> Alcotest.fail "malformed snapshot must not install"
       | Error (Masc.Keeper_approval_queue_result.Install_storage_failed _) -> ()
        );
       Alcotest.(check bool)
         "failed install leaves workspace unavailable"
         true
         (Result.is_error
            (AQ.list_pending_entries_for_workspace ~base_path));
       (match
          AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
            ~keeper_name:"queue-invalid-store"
            ~tool_name:"external-effect"
            ~call_summary:None
            ~input:(`Assoc [ "target", `String "must-not-overwrite" ])
            ~base_path
            ()
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "an invalid installed store must remain unavailable");
       let persisted = read_pending_snapshot_file ~base_path in
       Alcotest.(check bool) "invalid store is not overwritten" true
         (Yojson.Safe.equal
            persisted
            (`Assoc
               [ "version", `Int 14
               ; "generation", `Int 1
               ; "next_sequence", `Int 1
               ; "pending", `String "malformed-pending-array"
               ; "deliveries", `List []
               ]));
       let after =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       Alcotest.(check bool) "malformed snapshot observed" true (after -. before >= 1.0))
;;

let test_partial_pending_snapshot_preserves_readable_entries () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let approval_id =
         submit
           ~base_path
           ~keeper_name:"queue-partial-read"
           ~input:(`Assoc [ "request", `String "readable" ])
       in
       check_update
         "mark readable entry pending"
         true
         (AQ.mark_summary_pending ~id:approval_id);
       check_exact_update
         "bind readable entry before restart"
         true
         (run_exact_transition AQ.bind_summary_exact_attempt (exact_identity approval_id));
       let snapshot =
         match read_pending_snapshot ~base_path with
         | `Assoc fields ->
           (match List.assoc_opt "pending" fields with
            | Some (`List entries) ->
              `Assoc
                ( ("pending", `List (entries @ [ `String "malformed-entry" ]))
                  :: List.remove_assoc "pending" fields )
            | _ -> Alcotest.fail "pending snapshot array expected")
         | _ -> Alcotest.fail "pending snapshot object expected"
       in
       write_pending_snapshot ~base_path snapshot;
       let original = read_pending_snapshot_bytes ~base_path in
       AQ.For_testing.reset_runtime_state ();
       let before =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       let report = install_exn ~base_path in
       Alcotest.(check int) "one valid pending entry installed" 1 report.loaded_pending;
       let entries, read_errors =
         require_ok
           "partial pending list"
           (AQ.list_pending_entries_with_read_errors_for_workspace ~base_path)
       in
       (match entries with
        | [ entry ] ->
          Alcotest.(check string) "valid entry remains visible" approval_id entry.id;
          (match entry.exact_attempt with
           | Rule_types.Exact_bound
               { status = Rule_types.Exact_restart_quarantined; _ } -> ()
           | Rule_types.Exact_unbound
           | Rule_types.Exact_bound
               { status =
                   (Rule_types.Exact_dispatch_uncertain
                   | Rule_types.Exact_released_before_dispatch
                   | Rule_types.Exact_released_recovery_required
                   | Rule_types.Exact_quarantined _
                   | Rule_types.Exact_completed)
               ; _
               } ->
             Alcotest.fail "readable entry was not classified on restart")
        | _ -> Alcotest.fail "expected exactly one readable pending entry");
       Alcotest.(check int)
         "one pending entry read error is exposed"
         1
         (List.length read_errors);
       (match
          AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
            ~keeper_name:"queue-partial-read"
            ~tool_name:"external-effect"
            ~call_summary:None
            ~input:(`Assoc [ "target", `String "must-not-overwrite" ])
            ~base_path
            ()
        with
        | Error _ -> ()
        | Ok _ -> Alcotest.fail "partially readable store must remain unavailable");
       Alcotest.(check string)
         "read errors veto rewriting even when restart classification changed"
         original
         (read_pending_snapshot_bytes ~base_path);
       let after =
         Masc.Otel_metric_store.metric_value_or_zero
           Masc.Otel_metric_store.metric_persistence_read_drops
           ~labels:[ "surface", "keeper_gate_pending"; "reason", "invalid_payload" ]
           ()
       in
       Alcotest.(check bool) "partial entry error observed" true (after -. before >= 1.0))
;;

(* A pending snapshot written under any other [version] is refused with the
   operator reset message, which names the stored version and the current one
   ([Keeper_approval_queue_codec.pending_store_version], 14). The file is left
   byte-for-byte for the operator. *)
let check_pending_version_refused ~version =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       write_pending_snapshot
         ~base_path
         (`Assoc
            [ "version", `Int version
            ; "pending", `List []
            ; "deliveries", `List []
            ]);
       let original = read_pending_snapshot_bytes ~base_path in
       (match AQ.install_persistence ~base_path with
        | Ok _ -> Alcotest.fail "unsupported version must fail install"
        | Error
            (Masc.Keeper_approval_queue_result.Install_storage_failed { reason; _ }) ->
          Alcotest.(check string)
            "the refusal names the stored version and the current one"
            (Printf.sprintf
               "gate_pending.version %d is unsupported (current 14); reset \
                runtime state before restarting MASC"
               version)
            reason);
       let store_path = AQ.For_testing.pending_store_path ~base_path in
       Alcotest.(check bool) "original remains for operator reset" true
         (Sys.file_exists store_path);
       let preserved = read_pending_snapshot_bytes ~base_path in
       Alcotest.(check string) "content preserved byte-for-byte" original preserved)
;;

let test_unsupported_version_snapshot_requires_runtime_reset () =
  check_pending_version_refused ~version:8
;;

(* The previous format, 13, is refused the same way. *)
let test_previous_version_snapshot_requires_runtime_reset () =
  check_pending_version_refused ~version:13
;;

(* The durable snapshot of a store holding one pending entry with an
   observation, as the current code writes it, and that entry's JSON. A v10
   store is this shape with [version] 10 and no [refusal_kind]. *)
let snapshot_with_one_observed_entry ~base_path =
  ignore (install_exn ~base_path);
  ensure_keeper_exists ~base_path ~keeper_name:"queue-v10";
  let refusal : Rule_types.observed_refusal =
    { observed_refusal_kind = Rule_types.Setup_failed
    ; observed_status = Rule_types.Observed_exit 127
    ; observed_stderr = ""
    ; observed_stderr_omitted_bytes = 0
    }
  in
  (match
     AQ.submit_pending ~origin:Keeper_approval_origin.unavailable
       ~keeper_name:"queue-v10"
       ~tool_name:"external-effect"
       ~call_summary:None
       ~input:(`Assoc [ "argv", `List [ `String "touch"; `String "w" ] ])
       ~base_path
       ~observation:refusal
       ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error));
  let snapshot = read_pending_snapshot ~base_path in
  let entry =
    match Yojson.Safe.Util.member "pending" snapshot with
    | `List [ entry ] -> entry
    | _ -> Alcotest.fail "expected exactly one pending entry"
  in
  AQ.For_testing.reset_runtime_state ();
  snapshot, entry
;;

let map_fields f = function
  | `Assoc fields -> `Assoc (f fields)
  | json -> Alcotest.failf "expected an object, got %s" (Yojson.Safe.to_string json)
;;

(* The entry as a store written before [refusal_kind] existed holds it. *)
let without_refusal_kind entry =
  map_fields
    (List.map (fun (key, value) ->
       if String.equal key "observation"
       then key, map_fields (List.remove_assoc "refusal_kind") value
       else key, value))
    entry
;;

let write_log_row ~base_path row =
  Out_channel.with_open_text (AQ.For_testing.pending_log_path ~base_path) (fun channel ->
    output_string channel (Yojson.Safe.to_string row ^ "\n"))
;;

(* A v10 store is refused by its version before any row is decoded. Its
   observations carry no refusal_kind, and its log rows would otherwise be
   decoded one by one and fail the whole load on the first such row; the
   version check names the reset instead. *)
let test_v10_store_requires_runtime_reset_before_rows_are_read () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       let snapshot, entry = snapshot_with_one_observed_entry ~base_path in
       let v10_entry = without_refusal_kind entry in
       let generation = Yojson.Safe.Util.(member "generation" snapshot |> to_int) in
       let next_sequence = Yojson.Safe.Util.(member "next_sequence" snapshot |> to_int) in
       write_pending_snapshot
         ~base_path
         (map_fields
            (List.map (fun (key, value) ->
               match key with
               | "version" -> key, `Int 10
               | "pending" -> key, `List [ v10_entry ]
               | _ -> key, value))
            snapshot);
       write_log_row
         ~base_path
         (`Assoc
            [ "kind", `String "pending_upsert"
            ; "generation", `Int generation
            ; "next_sequence", `Int next_sequence
            ; "entry", v10_entry
            ]);
       match AQ.install_persistence ~base_path with
       | Ok _ -> Alcotest.fail "a v10 store must fail install"
       | Error
           (Masc.Keeper_approval_queue_result.Install_storage_failed
             { reason =
                 "gate_pending.version 10 is unsupported (current 14); reset \
                  runtime state before restarting MASC"
             ; _
             }) ->
         Alcotest.(check bool) "the log is left for the operator reset" true
           (Sys.file_exists (AQ.For_testing.pending_log_path ~base_path))
       | Error error ->
         Alcotest.failf
           "a v10 store returned the wrong error: %s"
           (Masc.Keeper_approval_queue_result.install_error_to_string error))
;;

(* At the current version, an observation without refusal_kind is refused
   rather than read with a guessed kind: the snapshot validation names the
   field, and a log row carrying it fails the load. *)
let test_a_current_row_without_refusal_kind_is_refused () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       let snapshot, entry = snapshot_with_one_observed_entry ~base_path in
       let stripped = without_refusal_kind entry in
       let with_stripped_entry =
         map_fields
           (List.map (fun (key, value) ->
              match key with
              | "pending" -> key, `List [ stripped ]
              | _ -> key, value))
           snapshot
       in
       let load json =
         Masc.Keeper_approval_queue_codec.snapshot_of_text ~base_path
           (Yojson.Safe.to_string json)
       in
       (match load with_stripped_entry with
        | Ok (_, _, _, _, []) -> Alcotest.fail "a current entry without refusal_kind was accepted"
        | Ok (_, _, _, _, reason :: _) | Error reason ->
          Alcotest.(check bool) "the refusal names the field" true
            (String_util.contains_substring reason "refusal_kind"));
       (match load snapshot with
        | Ok (_, _, _, _, []) -> ()
        | Ok (_, _, _, _, reason :: _) | Error reason ->
          Alcotest.failf "the untouched snapshot was refused: %s" reason);
       let generation = Yojson.Safe.Util.(member "generation" snapshot |> to_int) in
       let next_sequence = Yojson.Safe.Util.(member "next_sequence" snapshot |> to_int) in
       write_pending_snapshot
         ~base_path
         (map_fields
            (List.map (fun (key, value) ->
               match key with
               | "pending" -> key, `List []
               | _ -> key, value))
            snapshot);
       write_log_row
         ~base_path
         (`Assoc
            [ "kind", `String "pending_upsert"
            ; "generation", `Int generation
            ; "next_sequence", `Int next_sequence
            ; "entry", stripped
            ]);
       match AQ.install_persistence ~base_path with
       | Ok _ -> Alcotest.fail "a log row without refusal_kind was installed"
       | Error _ -> ())
;;

let test_unreadable_snapshot_fails_closed_and_is_preserved () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       let store_path = AQ.For_testing.pending_store_path ~base_path in
       ensure_dir (Filename.dirname store_path);
       Out_channel.with_open_text store_path (fun channel ->
         output_string channel "{not-json");
       (match AQ.install_persistence ~base_path with
        | Ok _ -> Alcotest.fail "unreadable snapshot must not install"
        | Error _ -> ());
       Alcotest.(check bool) "file left in place" true
         (Sys.file_exists store_path))
;;

(* A patch of a file that is not UTF-8 puts that file's bytes into the request.
   The request's hash was taken over them, so a restart has to read the same
   bytes back. *)
let test_a_request_with_bytes_that_are_not_utf8_survives_a_restart () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let input = `Assoc [ "content", `String "caf\xE9\nport = 8080\n" ] in
       let id = submit ~base_path ~keeper_name:"queue-raw-bytes" ~input in
       Alcotest.(check bool) "the request is in the snapshot" true
         (Sys.file_exists (AQ.For_testing.pending_store_path ~base_path));
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "the request is loaded" 1 report.loaded_pending;
       (match AQ.For_testing.get_pending_entry_unchecked ~id with
        | None -> Alcotest.fail "the waiting request was lost by the restart"
        | Some entry ->
          Alcotest.(check bool) "its input has the same bytes" true
            (Yojson.Safe.equal input entry.input));
       let later =
         submit ~base_path ~keeper_name:"queue-raw-bytes"
           ~input:(`Assoc [ "content", `String "plain" ])
       in
       Alcotest.(check bool) "the store still takes requests" true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:later)))
;;

let test_malformed_replay_sidecar_is_scoped_and_preserved () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       ignore
         (submit
            ~base_path
            ~keeper_name:"queue-malformed-replay-sidecar"
            ~input:(`Assoc [ "target", `String "pending" ]));
       let sidecar_path =
         AQ.For_testing.replay_results_store_path ~base_path
       in
       Out_channel.with_open_text sidecar_path (fun channel ->
         output_string channel "{not-json");
       AQ.For_testing.reset_runtime_state ();
       (match AQ.install_persistence ~base_path with
        | Ok
            { loaded_pending = 1
            ; replay_projection_error = Some { path; _ }
            ; _
            } ->
          Alcotest.(check string)
            "malformed sidecar owns only the projection error path"
            sidecar_path
            path
        | Ok _ ->
          Alcotest.fail "malformed replay sidecar was not reported"
        | Error error ->
          Alcotest.fail
            ("malformed replay sidecar blocked the authorization store: "
             ^ Masc.Keeper_approval_queue_result.install_error_to_string error));
       Alcotest.(check bool)
         "malformed sidecar remains for operator repair"
         true
         (Sys.file_exists sidecar_path);
       Alcotest.(check string)
         "malformed sidecar is preserved byte-for-byte"
         "{not-json"
         (In_channel.with_open_bin sidecar_path In_channel.input_all))
;;

let test_replay_sidecar_private_roots_codec () =
  let module Codec = Masc.Keeper_approval_queue_codec in
  let module Result = Masc.Keeper_approval_queue_result in
  let reference digest preview =
    match Tool_output.make_artifact_ref
        ~sha256:(Stdlib.Result.get_ok (Agent_core_sha256.of_hex (String.make 64 digest)))
        ~bytes:3 ~preview ~mime:"application/json" with
    | Ok reference -> reference
    | Error _ -> Alcotest.fail "invalid test artifact reference"
  in
  let output_ref = reference 'a' "" in
  let private_ref = reference 'b' "private preview" in
  let sidecar outcome = `Assoc
      [ "version", `Int 1
      ; "outcomes", `List [ `Assoc
          [ "approval_id", `String "private-roots"; "outcome", outcome ] ] ] in
  let decode outcome = Codec.replay_results_of_yojson (sidecar outcome) in
  let check_evidence expected outcome =
    match decode outcome with
    | Error detail -> Alcotest.fail detail
    | Ok outcomes ->
      let evidence = match Set_util.StringMap.find "private-roots" outcomes with
        | Result.Replay_applied evidence
        | Result.Replay_applied_with_warning evidence
        | Result.Replay_failed evidence
        | Result.Replay_indeterminate evidence -> evidence in
      Alcotest.(check (list string)) "decoded private root identities" expected
        (List.map (fun (reference : Tool_output.artifact_ref) ->
           Agent_core_sha256.to_hex reference.sha256)
           evidence.retained_artifacts);
      List.iter (fun (reference : Tool_output.artifact_ref) ->
        Alcotest.(check string) "private root has no preview" "" reference.preview)
        evidence.retained_artifacts
  in
  let evidence = replay_evidence ~retained_artifacts:[ private_ref ] output_ref in
  List.iter (fun outcome ->
    let wire = Codec.resolution_replay_outcome_to_yojson outcome in
    check_evidence [ Agent_core_sha256.to_hex private_ref.sha256 ] wire;
    Alcotest.(check bool) "private preview is not persisted" false
      (String_util.contains_substring (Yojson.Safe.to_string wire) "private preview"))
    [ Result.Replay_applied evidence; Result.Replay_applied_with_warning evidence
    ; Result.Replay_failed evidence; Result.Replay_indeterminate evidence ];
  let old_fields =
    [ "kind", `String "applied"
    ; "output_ref", Tool_output.normalized_artifact_ref_to_json output_ref ] in
  check_evidence [] (`Assoc old_fields);
  check_evidence [] (`Assoc (old_fields @ [ "retained_artifacts", `List [] ]));
  let malformed =
    [ `Null; `String "not a reference list"; `List [ `Null ]
    ; `List [ `Assoc [ "_blob", `Assoc
          [ "sha256", `String "invalid"; "bytes", `Int 3
          ; "mime", `String "application/json"; "preview", `String "" ] ] ] ] in
  List.iter (fun retained ->
    match decode (`Assoc (old_fields @ [ "retained_artifacts", retained ])) with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail "malformed private root was silently accepted") malformed;
  match decode (`Assoc (old_fields @
      [ "retained_artifacts", `List []; "retained_artifacts", `List [] ])) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "duplicate private roots field was accepted"
;;

let test_replay_sidecar_rejects_raw_output_wire () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       ignore (install_exn ~base_path);
       let sidecar_path =
         AQ.For_testing.replay_results_store_path ~base_path
       in
       ensure_dir (Filename.dirname sidecar_path);
       Yojson.Safe.to_file
         sidecar_path
         (`Assoc
            [ "version", `Int 1
            ; ( "outcomes"
              , `List
                  [ `Assoc
                      [ "approval_id", `String "approval-raw-output"
                      ; ( "outcome"
                        , `Assoc
                            [ "kind", `String "applied"
                            ; "output", `String "legacy raw output"
                            ] )
                      ]
                  ] )
            ]);
       AQ.For_testing.reset_runtime_state ();
       (match AQ.install_persistence ~base_path with
        | Ok
            { replay_projection_error = Some { path; _ }; _ } ->
          Alcotest.(check string)
            "raw output wire owns only the projection error"
            sidecar_path
            path
        | Ok _ ->
          Alcotest.fail "raw replay output wire was not rejected"
        | Error error ->
          Alcotest.fail
            ("raw replay output wire blocked the authorization store: "
             ^ Masc.Keeper_approval_queue_result.install_error_to_string error));
       let keeper_name = "queue-ready-despite-raw-replay-wire" in
       let input = `Assoc [ "target", `String "current" ] in
       let approval_id = submit ~base_path ~keeper_name ~input in
       (match
          aq_resolve
            ~base_path
            ~id:approval_id
            ~decision:Rule_types.Decision.Approve
        with
        | Ok () -> ()
        | Error error ->
          Alcotest.fail
            ("projection error blocked Gate resolution: "
             ^ AQ.resolve_error_to_string error));
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id:approval_id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok _ ->
          Alcotest.fail "projection error blocked exact grant consumption"
        | Error error ->
          Alcotest.fail
            ("projection error blocked the authorization store: "
             ^ Masc.Keeper_approval_queue_result.grant_error_to_string error));
       let output_ref =
         store_replay_artifact ~base_path "current replay result"
       in
       (match
          AQ.record_consumed_resolution_replay
            ~base_path
            ~id:approval_id
            ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref))
        with
        | Error (Masc.Keeper_approval_queue_result.Grant_replay_projection_unavailable { path; _ }) ->
          Alcotest.(check string)
            "only replay-result publication remains unavailable"
            sidecar_path
            path
        | Error error ->
          Alcotest.fail
            ("wrong scoped replay projection error: "
             ^ Masc.Keeper_approval_queue_result.grant_error_to_string error)
        | Ok _ ->
          Alcotest.fail "invalid projection was overwritten automatically");
       let persisted = Yojson.Safe.from_file sidecar_path in
       Alcotest.(check string)
         "rejected raw output remains untouched"
         "legacy raw output"
         Yojson.Safe.Util.(
           persisted
           |> member "outcomes"
           |> index 0
           |> member "outcome"
           |> member "output"
           |> to_string))
;;

(* RFC main-domain-scheduler-latency §8.5 P4e: a mutation appends the rows
   it changed instead of rewriting the snapshot. The snapshot file lags, the
   log carries the difference, and a restart loads both. *)
let log_row_count ~base_path =
  let path = AQ.For_testing.pending_log_path ~base_path in
  if not (Sys.file_exists path)
  then 0
  else
    In_channel.with_open_bin path In_channel.input_all
    |> String.split_on_char '\n'
    |> List.filter (fun line -> not (String.equal (String.trim line) ""))
    |> List.length
;;

let snapshot_file_ids ~base_path member_name =
  let open Yojson.Safe.Util in
  read_pending_snapshot_file ~base_path
  |> member member_name
  |> to_list
  |> List.map (fun json ->
    let entry = if String.equal member_name "deliveries" then json |> member "entry" else json in
    entry |> member "id" |> to_string)
;;

let test_mutations_append_rows_and_a_restart_replays_them () =
  let base_path = temp_dir () in
  let keeper_name = "queue-append-log" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let first = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 1 ]) in
       (* The first write of a fresh store rewrites the snapshot; the log is empty. *)
       Alcotest.(check int) "fresh store: no rows" 0 (log_row_count ~base_path);
       let second = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 2 ]) in
       Alcotest.(check int) "second submit appended one row" 1 (log_row_count ~base_path);
       Alcotest.(check (list string))
         "snapshot file still holds only the first entry"
         [ first ]
         (snapshot_file_ids ~base_path "pending");
       let open Yojson.Safe.Util in
       let durable_ids =
         read_pending_snapshot ~base_path
         |> member "pending"
         |> to_list
         |> List.map (fun entry -> entry |> member "id" |> to_string)
         |> List.sort String.compare
       in
       Alcotest.(check (list string))
         "durable view holds both"
         (List.sort String.compare [ first; second ])
         durable_ids;
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "restart replays the appended entry" 2 report.loaded_pending;
       Alcotest.(check bool)
         "both entries are pending after the restart"
         true
         (Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:first)
          && Option.is_some (AQ.For_testing.get_pending_entry_unchecked ~id:second)))
;;

(* Rows are bounded by the entries they describe: once they outnumber twice
   the entries, the write rewrites the snapshot and empties the log. A
   resolution is three rows for its one entry: the pending entry removed, the
   delivery journaled before the ledger append, and the same delivery once the
   ledger holds its Resolved row (#52946). *)
let test_rows_past_the_ratio_rewrite_the_snapshot () =
  let base_path = temp_dir () in
  let keeper_name = "queue-append-compaction" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let input = `Assoc [ "target", `String "compaction" ] in
       let id = submit ~base_path ~keeper_name ~input in
       Alcotest.(check int) "fresh store: no rows" 0 (log_row_count ~base_path);
       (match aq_resolve ~base_path ~id ~decision:Rule_types.Decision.Approve with
        | Ok () -> ()
        | Error error -> Alcotest.fail (AQ.resolve_error_to_string error));
       (* Three rows for one entry cross the ratio: the resolution rewrote the
          snapshot with the delivery and emptied the log. *)
       Alcotest.(check int) "resolution crossed the ratio and emptied the log" 0
         (log_row_count ~base_path);
       Alcotest.(check (list string))
         "rewritten snapshot lists no pending entry"
         []
         (snapshot_file_ids ~base_path "pending");
       Alcotest.(check (list string))
         "rewritten snapshot carries the delivery"
         [ id ]
         (snapshot_file_ids ~base_path "deliveries");
       let open Yojson.Safe.Util in
       Alcotest.(check int)
         "the resolution's rewrite is generation 2"
         2
         (read_pending_snapshot_file ~base_path |> member "generation" |> to_int);
       (match
          AQ.consume_approved_resolution
            ~base_path
            ~id
            ~keeper_name
            ~tool_name:"external-effect"
            ~input
        with
        | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
        | Ok (Masc.Keeper_approval_queue_result.Consumption_already_committed | Masc.Keeper_approval_queue_result.Consumption_not_matching) ->
          Alcotest.fail "grant consumption did not commit"
        | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
       (* The consumption is one row for one entry, under the ratio: it is
          appended, the snapshot file keeps the unconsumed delivery, and the
          durable view applies the row. *)
       Alcotest.(check int) "consumption appended one row" 1 (log_row_count ~base_path);
       let consumed json =
         json |> member "deliveries" |> to_list |> List.hd |> member "grant_consumed" |> to_bool
       in
       Alcotest.(check bool) "the snapshot file's delivery is not consumed yet" false
         (consumed (read_pending_snapshot_file ~base_path));
       Alcotest.(check bool) "the durable view shows the consumption" true
         (consumed (read_pending_snapshot ~base_path)))
;;

(* A row whose durable append did not finish leaves a final line without its
   newline. The install drops that line, rewrites the snapshot, and empties
   the log; the entries before it survive. *)
let test_partial_log_tail_is_dropped_and_the_snapshot_rewritten () =
  let base_path = temp_dir () in
  let keeper_name = "queue-append-partial" in
  Fun.protect
    ~finally:(fun () ->
      AQ.For_testing.reset_runtime_state ();
      cleanup_dir base_path)
    (fun () ->
       AQ.For_testing.reset_runtime_state ();
       ignore (install_exn ~base_path);
       let first = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 1 ]) in
       let second = submit ~base_path ~keeper_name ~input:(`Assoc [ "n", `Int 2 ]) in
       let log_path = AQ.For_testing.pending_log_path ~base_path in
       Out_channel.with_open_gen [ Open_append; Open_binary ] 0o600 log_path (fun channel ->
         output_string channel "{\"kind\":\"pending_upsert\",\"generation\":1");
       let open Yojson.Safe.Util in
       let generation_before =
         read_pending_snapshot_file ~base_path |> member "generation" |> to_int
       in
       AQ.For_testing.reset_runtime_state ();
       let report = install_exn ~base_path in
       Alcotest.(check int) "both complete rows survive" 2 report.loaded_pending;
       Alcotest.(check int) "install emptied the log" 0 (log_row_count ~base_path);
       Alcotest.(check int)
         "install rewrote the snapshot at the next generation"
         (generation_before + 1)
         (read_pending_snapshot_file ~base_path |> member "generation" |> to_int);
       Alcotest.(check (list string))
         "rewritten snapshot holds both entries"
         (List.sort String.compare [ first; second ])
         (List.sort String.compare (snapshot_file_ids ~base_path "pending")))
;;

let test_replay_outcome_preserves_durable_delivery_identity_for_log_deltas () =
  with_spent_fixture "queue-replay-durable-identity" (fun ~base_path ~keeper_name ->
    let input = `Assoc [ "target", `String "replay-identity" ] in
    let approval_id, _ = approve_with_wake ~base_path ~keeper_name ~input in
    consume_grant_exn ~base_path ~keeper_name ~input approval_id;
    (* The rows the lifecycle left so far; the checks below count what each
       later write adds. *)
    let rows_before = log_row_count ~base_path in
    let output_ref = store_replay_artifact ~base_path "replay identity result" in
    (match
       AQ.record_consumed_resolution_replay
         ~base_path
         ~id:approval_id
         ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied (replay_evidence output_ref))
     with
     | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
     | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
       Alcotest.fail "outcome was already recorded"
     | Error error ->
       Alcotest.fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
    (* Submit an unrelated pending entry: only 1 pending_upsert row should be
       appended, not a redundant delivery_upsert for the replay-outcome record. *)
    let second_id = submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "second" ]) in
    Alcotest.(check int)
      "post-replay submit appends only the new pending entry row"
      (rows_before + 1)
      (log_row_count ~base_path);
    (* Restart with the queued wake still unacknowledged so the consumed
       delivery with its replay outcome is loaded and retained via
       attach_replay_results. *)
    let report = reinstall_exn ~base_path in
    Alcotest.(check int) "retained delivery is not retired while wake is queued" 0 report.retired_deliveries;
    let rows_before_third = log_row_count ~base_path in
    let third_id = submit ~base_path ~keeper_name ~input:(`Assoc [ "target", `String "third" ]) in
    ignore (second_id, third_id);
    Alcotest.(check int)
      "post-restart submit after attach_replay_results appends only one row"
      (rows_before_third + 1)
      (log_row_count ~base_path))
;;

(* The queue reads recover a torn log tail for exactly the errors this
   predicate accepts. [expected] has no wildcard, so a new transaction error
   constructor fails to compile here until its recovery status is decided. *)
let test_incomplete_tail_predicate_matches_the_recovered_errors () =
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
       let path = Filename.concat base_path "cursor-source.jsonl" in
       Out_channel.with_open_bin path (fun channel -> output_string channel "{\"row\":1}\n");
       let cursor =
         match Fs_compat.read_private_jsonl_durable_locked_result path ~after:None with
         | Ok snapshot -> snapshot.Fs_compat.cursor
         | Error error ->
           Alcotest.fail (Fs_compat.private_jsonl_transaction_error_to_string error)
       in
       let failure =
         { Fs_compat.operation = Fs_compat.Close_stable_lock
         ; exception_ = Failure "close"
         ; backtrace = Printexc.get_callstack 0
         }
       in
       let bare : (string * Fs_compat.private_jsonl_transaction_error) list =
         [ "Stable_lock_contended", Fs_compat.Stable_lock_contended { lock_path = "lock" }
         ; ( "Unexpected_stable_lock_permissions"
           , Fs_compat.Unexpected_stable_lock_permissions { path = "lock"; actual = 0o644 } )
         ; ( "Invalid_stable_lock_state"
           , Fs_compat.Invalid_stable_lock_state { path = "lock"; observed_length = 3 } )
         ; ( "Cursor_mismatch"
           , Fs_compat.Cursor_mismatch { expected = cursor; actual = cursor } )
         ; ( "Unexpected_transaction_file_kind"
           , Fs_compat.Unexpected_transaction_file_kind Unix.S_DIR )
         ; ( "Ambiguous_transaction_file_identity"
           , Fs_compat.Ambiguous_transaction_file_identity { path = "p"; link_count = 2 } )
         ; ( "Transaction_path_binding_changed"
           , Fs_compat.Transaction_path_binding_changed { path = "p" } )
         ; ( "Transaction_content_changed"
           , Fs_compat.Transaction_content_changed { path = "p" } )
         ; "Incomplete_transaction_tail", Fs_compat.Incomplete_transaction_tail { end_offset = 7 }
         ; "Invalid_transaction_suffix", Fs_compat.Invalid_transaction_suffix
         ; ( "Private_jsonl_operation_failed"
           , Fs_compat.Private_jsonl_operation_failed failure )
         ; ( "Rewrite_stage_failed"
           , Fs_compat.Rewrite_stage_failed { failure; cleanup_failures = [ failure ] } )
         ; ( "Rewrite_published_durability_unknown"
           , Fs_compat.Rewrite_published_durability_unknown
               { cursor = Some cursor; failure } )
         ; ( "Transaction_settlement_failed (succeeded)"
           , Fs_compat.Transaction_settlement_failed
               { primary =
                   Fs_compat.Transaction_succeeded (Fs_compat.Cursor_succeeded cursor)
               ; cleanup_failures = [ failure ]
               } )
         ; ( "Transaction_append_failed"
           , Fs_compat.Transaction_append_failed
               { append_failure = Fs_compat.No_write_progress; rollback_failures = [] } )
         ]
       in
       Alcotest.(check int) "every bare constructor is listed" 15 (List.length bare);
       let expected : Fs_compat.private_jsonl_transaction_error -> bool = function
         | Fs_compat.Incomplete_transaction_tail _ -> true
         | Fs_compat.Stable_lock_contended _
         | Fs_compat.Unexpected_stable_lock_permissions _
         | Fs_compat.Invalid_stable_lock_state _
         | Fs_compat.Cursor_mismatch _
         | Fs_compat.Unexpected_transaction_file_kind _
         | Fs_compat.Ambiguous_transaction_file_identity _
         | Fs_compat.Transaction_path_binding_changed _
         | Fs_compat.Transaction_content_changed _
         | Fs_compat.Invalid_transaction_suffix
         | Fs_compat.Private_jsonl_operation_failed _
         | Fs_compat.Rewrite_stage_failed _
         | Fs_compat.Rewrite_published_durability_unknown _
         | Fs_compat.Transaction_settlement_failed _
         | Fs_compat.Transaction_append_failed _ -> false
       in
       let settle error =
         Fs_compat.Transaction_settlement_failed
           { primary = Fs_compat.Transaction_failed error
           ; cleanup_failures = [ failure ]
           }
       in
       List.iter
         (fun (name, error) ->
            let check label error expected_value =
              Alcotest.(check bool)
                (name ^ " " ^ label)
                expected_value
                (Fs_compat.private_jsonl_transaction_error_is_incomplete_tail error)
            in
            check "bare" error (expected error);
            (* A tail error with one failed descriptor settlement is still a
               tail error; every other error stays what it was. *)
            check "settled once" (settle error) (expected error);
            (* Two settlement layers are not followed. *)
            check "settled twice" (settle (settle error)) false)
         bare;
       Alcotest.(check int)
         "exactly one bare constructor is recovered"
         1
         (List.length (List.filter (fun (_, error) -> expected error) bare)))
;;

let suites =
  [ ( "snapshots and rows"
    , [ Alcotest.test_case
            "malformed snapshot is explicit"
            `Quick
            test_malformed_snapshot_fails_install_and_is_observed
      ; Alcotest.test_case
            "partial pending snapshot preserves readable entries"
            `Quick
            test_partial_pending_snapshot_preserves_readable_entries
      ; Alcotest.test_case
            "unsupported version requires runtime reset"
            `Quick
            test_unsupported_version_snapshot_requires_runtime_reset
      ; Alcotest.test_case
            "previous version requires runtime reset"
            `Quick
            test_previous_version_snapshot_requires_runtime_reset
      ; Alcotest.test_case
            "v10 store requires runtime reset before rows are read"
            `Quick
            test_v10_store_requires_runtime_reset_before_rows_are_read
      ; Alcotest.test_case
            "a current row without refusal_kind is refused"
            `Quick
            test_a_current_row_without_refusal_kind_is_refused
      ; Alcotest.test_case
            "unreadable current snapshot is preserved"
            `Quick
            test_unreadable_snapshot_fails_closed_and_is_preserved
      ; Alcotest.test_case
            "a request with bytes that are not UTF-8 survives a restart"
            `Quick
            test_a_request_with_bytes_that_are_not_utf8_survives_a_restart
      ; Alcotest.test_case
            "malformed replay sidecar is preserved"
            `Quick
            test_malformed_replay_sidecar_is_scoped_and_preserved
      ; Alcotest.test_case
            "private replay roots are strict and separate from model evidence"
            `Quick
            test_replay_sidecar_private_roots_codec
      ; Alcotest.test_case
            "raw replay output wire is rejected"
            `Quick
            test_replay_sidecar_rejects_raw_output_wire
      ; Alcotest.test_case
            "delivery wire shape drops the request context"
            `Quick
            test_delivery_wire_shape_drops_request_context
      ; Alcotest.test_case
            "queue writes advance the projection revision"
            `Quick
            test_queue_writes_advance_the_projection_revision
      ; Alcotest.test_case
            "mutations append rows and a restart replays them"
            `Quick
            test_mutations_append_rows_and_a_restart_replays_them
      ; Alcotest.test_case
            "rows past the ratio rewrite the snapshot"
            `Quick
            test_rows_past_the_ratio_rewrite_the_snapshot
      ; Alcotest.test_case
            "partial log tail is dropped and the snapshot rewritten"
            `Quick
            test_partial_log_tail_is_dropped_and_the_snapshot_rewritten
      ; Alcotest.test_case
            "replay outcome preserves durable delivery identity for log deltas"
            `Quick
            test_replay_outcome_preserves_durable_delivery_identity_for_log_deltas
      ; Alcotest.test_case
            "an observation survives the row round trip"
            `Quick
            test_an_observation_survives_the_row_round_trip
      ; Alcotest.test_case
            "incomplete tail predicate matches the recovered errors"
            `Quick
            test_incomplete_tail_predicate_matches_the_recovered_errors
      ] )
  ]
