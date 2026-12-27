open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store

let digest_of_digit digit =
  Result.get_ok (Agent_core_sha256.of_hex (String.make 64 digit))

let test_approval_lifecycle_rows_are_typed_idempotent_system_receipts () =
  let base_dir = temp_base_path "keeper-chat-approval-lifecycle" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-lifecycle" in
      let approval_id = "appr_01test" in
      let resolved : K.approval_lifecycle =
        { approval_id
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_resolved_approved
        ; artifact_ref = None
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:resolved with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ -> Alcotest.fail "first resolution was not appended");
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:resolved with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ -> Alcotest.fail "resolution retry was not idempotent");
      let resolved_without_optional_tool = { resolved with tool_name = None } in
      (match
         K.append_approval_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:resolved_without_optional_tool
       with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ ->
         Alcotest.fail "resolution retry without display metadata conflicted");
      let conflicting = { resolved with phase = Keeper_approval_lifecycle.Approval_resolved_rejected } in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:conflicting with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "conflicting resolution reused the lifecycle slot");
      let artifact_ref =
        Tool_output.make_artifact_ref
          ~sha256:(digest_of_digit 'a')
          ~bytes:7
          ~preview:"applied"
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let replay : K.approval_lifecycle =
        { approval_id
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_replay_applied
        ; artifact_ref = Some artifact_ref
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:replay with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ -> Alcotest.fail "replay receipt was not appended");
      let continuation : K.approval_lifecycle =
        { approval_id
        ; tool_name = Some "Execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_continuation_recorded
        ; artifact_ref = None
        ; call_summary = None
        ; decided_by = None
        }
      in
      (match
         K.append_approval_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:continuation
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "continuation receipt was not appended");
      let messages = K.load_all ~base_dir ~keeper_name in
      Alcotest.(check (list string)) "system rows are durable and ordered"
        [ "system"; "system"; "system" ] (roles messages);
      let phases =
        List.filter_map
          (fun (message : K.chat_message) ->
            Option.map (fun lifecycle -> lifecycle.K.phase) message.approval_lifecycle)
          messages
      in
      Alcotest.(check int) "three typed phases" 3 (List.length phases);
      let json = K.to_json_array messages |> Yojson.Safe.to_string in
      Alcotest.(check bool) "history exposes lifecycle metadata" true
        (String_util.contains_substring json "\"approval_lifecycle\"");
      Alcotest.(check bool) "history exposes replay artifact identity" true
        (String_util.contains_substring json (String.make 64 'a'));
      let turn_ref = Ids.Turn_ref.make ~trace_id:"approval-system" ~absolute_turn:1 in
      let transcript = K.transcript_of_messages messages ~turn_ref in
      Alcotest.(check int) "system receipt is not keeper transcript" 0
        (List.length transcript.assistant))
;;

let test_approval_lifecycle_redacts_and_compares_artifact_preview () =
  let base_dir = temp_base_path "keeper-chat-approval-lifecycle-redact" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-lifecycle-redact" in
      let secret = "approval.preview.secret!" in
      let root = secret_root_default ~base_dir ~keeper_name in
      write_file (Filename.concat (Filename.concat root "env") "APPROVAL_SECRET") secret;
      let artifact_ref =
        Tool_output.make_artifact_ref
          ~sha256:(digest_of_digit 'c')
          ~bytes:23
          ~preview:("result " ^ secret)
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let lifecycle : K.approval_lifecycle =
        { approval_id = "appr_preview_redaction"
        ; tool_name = Some ("Execute " ^ secret)
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_replay_applied
        ; artifact_ref = Some artifact_ref
        ; call_summary = Some ("git log -- " ^ secret)
        ; decided_by = None
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "redacted lifecycle was not appended");
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ ->
         Alcotest.fail "redacted lifecycle retry was not idempotent");
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "lifecycle secret is not persisted" false
        (String_util.contains_substring raw secret);
      Alcotest.(check bool) "lifecycle redaction marker is persisted" true
        (String_util.contains_substring raw "[REDACTED]");
      let conflicting_ref = Tool_output.with_preview artifact_ref "different preview" in
      let conflicting = { lifecycle with artifact_ref = Some conflicting_ref } in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:conflicting with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "conflicting artifact preview reused the replay slot"))
;;

(* The line of an Execute approval is the command. The values are fake: only their
   place in it says that they are secrets. The known one goes whole, though a [;]
   ends the word it starts. *)
let test_the_approval_row_masks_the_secrets_of_its_command () =
  let base_dir = temp_base_path "keeper-chat-approval-command-secret" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-command-secret" in
      let value = "not-a-real-value" in
      let known = "known;fake.value" in
      let root = secret_root_default ~base_dir ~keeper_name in
      write_file (Filename.concat (Filename.concat root "env") "APPROVAL_SECRET") known;
      let command shown_value shown_known =
        Printf.sprintf
          "DB_PASSWORD=%s tool --password %s --token %s -d '{\"password\":\"%s\"}' && echo after"
          shown_value shown_value shown_known shown_value
      in
      let approval_id = "appr_command_secret" in
      let row phase call_summary : K.approval_lifecycle =
        { approval_id; tool_name = Some "Execute"; held_tool = None; phase
        ; artifact_ref = None; call_summary; decided_by = None }
      in
      let append lifecycle =
        match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
        | Ok (K.Appended _) -> ()
        | Ok (K.Already_present _) | Error _ -> Alcotest.fail "the row was not appended"
      in
      append
        (row Keeper_approval_lifecycle.Approval_requested (Some (command value known)));
      let shown = Some (command "[REDACTED]" "[REDACTED]") in
      let copied =
        Option.bind (K.approval_request_lifecycle ~base_dir ~keeper_name ~approval_id)
          (fun request -> request.K.call_summary)
      in
      Alcotest.(check (option string)) "the line a later row copies" shown copied;
      append (row Keeper_approval_lifecycle.Approval_resolved_approved copied);
      let raw = read_file (chat_path ~base_dir ~keeper_name) in
      Alcotest.(check bool) "the value is not in the file" false
        (String_util.contains_substring raw value);
      Alcotest.(check bool) "nor is a part of the known one" false
        (String_util.contains_substring raw "fake.value");
      Alcotest.(check (list (option string))) "each row shows the rest of the command"
        [ shown; shown ]
        (List.filter_map
           (fun (m : K.chat_message) ->
              Option.map (fun lifecycle -> lifecycle.K.call_summary) m.approval_lifecycle)
           (K.load_all ~base_dir ~keeper_name)))
;;

let test_approval_replay_reconciliation_appends_one_typed_correction () =
  let base_dir = temp_base_path "keeper-chat-approval-replay-correction" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-replay-correction" in
      let artifact_ref character bytes =
        Tool_output.make_artifact_ref
          ~sha256:(digest_of_digit character)
          ~bytes
          ~preview:""
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let stale : K.approval_lifecycle =
        { approval_id = "appr_replay_correction"
        ; tool_name = Some "tool_execute"
        ; held_tool = None
        ; phase = Keeper_approval_lifecycle.Approval_replay_failed
        ; artifact_ref = Some (artifact_ref 'd' 955)
        ; call_summary = None
        ; decided_by = None
        }
      in
      let canonical : K.approval_lifecycle =
        { stale with
          phase = Keeper_approval_lifecycle.Approval_replay_applied
        ; artifact_ref = Some (artifact_ref 'a' 497)
        }
      in
      (match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle:stale with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "stale replay fixture was not appended");
      (match
         K.append_approval_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:canonical
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "strict append hid a conflicting replay receipt");
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:canonical
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ ->
         Alcotest.fail "canonical replay correction was not appended");
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:canonical
       with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) | Error _ ->
         Alcotest.fail "canonical replay correction was not idempotent");
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:stale
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "stale replay overrode the correction authority");
      let resolution =
        { canonical with
          phase = Keeper_approval_lifecycle.Approval_resolved_approved
        ; artifact_ref = None
        }
      in
      (match
         K.reconcile_approval_replay_lifecycle_once
           ~base_dir
           ~keeper_name
           ~lifecycle:resolution
       with
       | Error _ -> ()
       | Ok _ -> Alcotest.fail "replay reconciliation accepted a resolution phase");
      let messages = K.load_all ~base_dir ~keeper_name in
      Alcotest.(check int) "original plus correction" 2 (List.length messages);
      let phases =
        List.filter_map
          (fun (message : K.chat_message) ->
             Option.map
               (fun lifecycle -> lifecycle.K.phase)
               message.approval_lifecycle)
          messages
      in
      Alcotest.(check int) "both replay phases remain visible" 2 (List.length phases);
      (match phases with
       | [ Keeper_approval_lifecycle.Approval_replay_failed; Keeper_approval_lifecycle.Approval_replay_applied ] -> ()
       | _ -> Alcotest.fail "correction did not preserve ordered replay history");
      let slots =
        List.filter_map
          (fun (message : K.chat_message) ->
             Option.map
               (fun provenance -> provenance.Keeper_chat_delivery_identity.transcript_slot)
               message.delivery_provenance)
          messages
      in
      (match slots with
       | [ Keeper_chat_delivery_identity.Approval_replay
         ; Keeper_chat_delivery_identity.Approval_replay_correction
         ] -> ()
       | _ -> Alcotest.fail "correction did not use its typed provenance slot");
      let correction = List.nth messages 1 in
      (* What makes this row a correction is its slot and its phase, both
         checked above. The store used to also compose a Korean sentence
         saying so; a row that carries no prose is what keeps a reader from
         depending on that wording again. *)
      Alcotest.(check string) "the correction row composes no prose" ""
        correction.content;
      match correction.approval_lifecycle with
      | Some { phase = Keeper_approval_lifecycle.Approval_replay_applied; _ } -> ()
      | Some _ | None ->
        Alcotest.fail "correction row does not carry the canonical phase")
;;

let test_all_replay_terminal_phases_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-approval-terminal-phases" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-approval-terminal-phases" in
      let artifact_ref =
        Tool_output.make_artifact_ref
          ~sha256:(digest_of_digit 'b')
          ~bytes:9
          ~preview:"terminal"
          ~mime:"text/plain"
        |> Result.get_ok
      in
      let phases =
        [ Keeper_approval_lifecycle.Approval_replay_applied
        ; Keeper_approval_lifecycle.Approval_replay_applied_with_warning
        ; Keeper_approval_lifecycle.Approval_replay_failed
        ; Keeper_approval_lifecycle.Approval_replay_indeterminate
        ]
      in
      List.iteri
        (fun index phase ->
          let lifecycle : K.approval_lifecycle =
            { approval_id = Printf.sprintf "appr_phase_%d" index
            ; tool_name = Some "Execute"
            ; held_tool = None
            ; phase
            ; artifact_ref = Some artifact_ref
            ; call_summary = None
            ; decided_by = None
            }
          in
          match K.append_approval_lifecycle_once ~base_dir ~keeper_name ~lifecycle with
          | Ok (K.Appended _) -> ()
          | Ok (K.Already_present _) | Error _ ->
            Alcotest.failf "terminal phase %d was not appended" index)
        phases;
      let actual =
        K.load_all ~base_dir ~keeper_name
        |> List.filter_map (fun (message : K.chat_message) ->
          Option.map (fun lifecycle -> lifecycle.K.phase) message.approval_lifecycle)
      in
      Alcotest.(check int) "all terminal phases survived" 4 (List.length actual);
      Alcotest.(check bool) "terminal phase order preserved" true (actual = phases))
;;

let suites =
  [ ( "approval_lifecycle"
    , [ Alcotest.test_case
            "typed system receipts are idempotent and transcript-neutral"
            `Quick
            test_approval_lifecycle_rows_are_typed_idempotent_system_receipts
      ; Alcotest.test_case
            "artifact previews are redacted and compared"
            `Quick
            test_approval_lifecycle_redacts_and_compares_artifact_preview
      ; Alcotest.test_case
            "an approval row masks the secrets of its command"
            `Quick
            test_the_approval_row_masks_the_secrets_of_its_command
      ; Alcotest.test_case
            "stale replay receipt gets one typed correction"
            `Quick
            test_approval_replay_reconciliation_appends_one_typed_correction
      ; Alcotest.test_case
            "all replay terminal phases roundtrip"
            `Quick
            test_all_replay_terminal_phases_roundtrip
      ] )
  ]
