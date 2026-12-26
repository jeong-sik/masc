open Test_keeper_chat_store_fixture

module K = Masc.Keeper_chat_store
module B = Masc.Keeper_chat_blocks
module MS = Masc.Keeper_world_observation_message_scope

(* Closed server failure records and terminal result authority. *)

let test_request_failure_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-kind" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-kind" in
      append_failed_request ~base_dir ~keeper_name
        ~user_content:"ping"
        ~user_attachments:[]
        ~surface:(Masc.Surface_ref.Dashboard { session_id = None })
        ~diagnostic:"Keeper request failed: boom"
        ();
      match K.load ~base_dir ~keeper_name with
      | [ user; asst ] ->
          Alcotest.(check bool) "accepted input is a user row" true
            (K.Role.equal user.role K.Role.User);
          Alcotest.(check bool) "failed request is a server row" true
            (K.Role.equal asst.role K.Role.Request_failure);
          Alcotest.(check bool) "server diagnostic has no generated speech blocks" true
            (asst.blocks = None);
          let raw = read_file (chat_path ~base_dir ~keeper_name) in
          Alcotest.(check bool) "failure row persists its single classifier" true
            (String_util.contains_substring raw {|"role":"request_failure"|})
      | messages ->
          Alcotest.failf "expected 2 rows, got %d" (List.length messages))

let test_failure_completed_output_roundtrip () =
  let base_dir = temp_base_path "keeper-chat-store-failure-output" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-failure-output" in
      let operation_id = match Keeper_chat_delivery_identity.Request_id.of_string
          "failure-output-operation" with
        | Ok value -> value
        | Error error -> Alcotest.fail error in
      let delivery_key = Keeper_chat_delivery_identity.Operation operation_id in
      let blocks =
        [ Masc.Keeper_chat_blocks.Image { src = "/api/v1/media/completed"; cap = Some "completed"; mime_type = None }
        ; Masc.Keeper_chat_blocks.Voice
            { secs = Some 1.; wave = None; via = None; size = None
            ; transcript = Some "completed audio"; src = Some "/api/v1/voice/audio/completed" }
        ] in
      (match K.append_user_message_once ~base_dir ~keeper_name ~delivery_key
          ~content:"make media"
          ~speaker:{ K.speaker_id = None; speaker_name = None; speaker_authority = K.Owner } () with
       | Ok _ -> () | Error error -> Alcotest.fail error);
      let append_failure () = K.append_request_failure_once ~base_dir ~keeper_name
          ~delivery_key ~content:"provider disconnected after media"
          ~turn_ref:(Ids.Turn_ref.make ~trace_id:"failure-output" ~absolute_turn:1)
          ~blocks () in
      (match append_failure () with Ok _ -> () | Error error -> Alcotest.fail error);
      let before = read_file (chat_path ~base_dir ~keeper_name) in
      (match append_failure () with Ok _ -> () | Error error -> Alcotest.fail error);
      Alcotest.(check string) "re-entry preserves one failure terminal" before
        (read_file (chat_path ~base_dir ~keeper_name));
      (match K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
          ~content:"must not create a contradictory terminal" () with
       | Ok (K.Already_present _) -> ()
       | Ok (K.Appended _) -> Alcotest.fail "failure and reply used different terminal authority"
       | Error error -> Alcotest.fail error);
      Alcotest.(check string) "success cannot append after the same failed terminal" before
        (read_file (chat_path ~base_dir ~keeper_name));
      let messages = K.load ~base_dir ~keeper_name in
      (match messages with
       | [_user; failure] ->
         Alcotest.(check bool) "completed media survives failure reload" true
           (failure.blocks = Some blocks)
       | _ -> Alcotest.fail "expected accepted input and one failure terminal");
      let trace = B.Trace { trace =
          [B.Trace_reason { text = "completed reasoning"; detail = None; ts = None }]
          ; omitted = 0 } in
      let projected = K.to_json_array
          ~trace_block_by_turn_ref:(fun _ -> Some trace) messages in
      (match projected with
       | `List [_user; `Assoc fields] ->
         Alcotest.(check bool) "failure history preserves completed media and trace" true
           (List.assoc_opt "blocks" fields = Some (B.blocks_to_yojson (blocks @ [trace])));
         Alcotest.(check bool) "failure history has one row classifier" false
           (List.mem_assoc "kind" fields)
       | _ -> Alcotest.fail "failure history projection lost its terminal row");
      let pending = MS.pending_messages_of_messages ~targets:[keeper_name] messages in
      Alcotest.(check int) "completed output does not acknowledge failed input" 1
        (List.length pending))

let test_failure_after_reply_preserves_terminal_authority () =
  let base_dir = temp_base_path "keeper-chat-terminal-authority" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-terminal-authority" in
    let delivery_key = failure_key "terminal-authority-operation" in
    let append = K.append_assistant_message_once ~base_dir ~keeper_name ~delivery_key
        ~content:"completed reply" () in
    (match append with Ok _ -> () | Error error -> Alcotest.fail error);
    let before = read_file (chat_path ~base_dir ~keeper_name) in
    (match K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
        ~content:"later delivery failed" () with
     | Ok (K.Already_present _) -> ()
     | Ok (K.Appended _) -> Alcotest.fail "a later failure replaced or duplicated speech"
     | Error error -> Alcotest.fail error);
    Alcotest.(check string) "later delivery failure cannot erase persisted speech" before
      (read_file (chat_path ~base_dir ~keeper_name)))

(* The route a caller derives from a stored record is read only by the call
   that writes the row; a call that finds the row present leaves it unread. *)
let test_failure_route_is_read_only_when_the_row_is_written () =
  let base_dir = temp_base_path "keeper-chat-failure-route" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-failure-route" in
    let delivery_key = failure_key "failure-route-operation" in
    let route conversation_id =
      lazy { K.Row_route.surface = None; conversation_id = Some conversation_id }
    in
    let append route =
      K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key
        ~content:"the server restarted" ~route ()
    in
    let first = route "written-route" in
    (match append first with
     | Ok (K.Appended _) -> ()
     | Ok (K.Already_present _) -> Alcotest.fail "the first failure row was already present"
     | Error error -> Alcotest.fail error);
    Alcotest.(check bool) "the call that writes the row reads its route" true
      (Lazy.is_val first);
    let second = route "unread-route" in
    (match append second with
     | Ok (K.Already_present _) -> ()
     | Ok (K.Appended _) -> Alcotest.fail "a present failure row was written again"
     | Error error -> Alcotest.fail error);
    Alcotest.(check bool) "a call that finds the row present leaves its route unread"
      false (Lazy.is_val second);
    match K.load ~base_dir ~keeper_name with
    | [ row ] ->
      Alcotest.(check (option string)) "the row carries the written route"
        (Some "written-route") row.K.conversation_id
    | rows -> Alcotest.failf "expected one failure row, got %d" (List.length rows))

let test_unknown_row_contract_cannot_acknowledge_input () =
  List.iter
    (fun unknown ->
       let base_dir = temp_base_path "keeper-chat-store-kind-invalid" in
       Fun.protect
         ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
         (fun () ->
            let keeper_name = "keeper-chat-kind-invalid" in
            let path = chat_path ~base_dir ~keeper_name in
            let turn_ref = Ids.Turn_ref.make ~trace_id:"kind-authority" ~absolute_turn:1 in
            let user =
              `Assoc
                [ "id", `String "pending-user"; "role", `String "user"
                ; "content", `String "please check"; "ts", `Float 1.0
                ; "speaker_authority", `String "owner"
                ; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
                ]
            in
            let assistant =
              `Assoc
                [ "id", `String "invalid-kind"; "role", `String "assistant"
                ; "content", `String "done"; "ts", `Float 2.0
                ; "turn_ref", `String (Ids.Turn_ref.to_string turn_ref)
                ; "unexpected_metadata", unknown
                ]
            in
            let invalid_payload = Read_drop_reason.to_wire Read_drop_reason.Invalid_payload in
            let before = drop_value invalid_payload in
            write_file path
              (Yojson.Safe.to_string user ^ "\n"
               ^ Yojson.Safe.to_string assistant ^ "\n");
            let messages = K.load ~base_dir ~keeper_name in
            Alcotest.(check (list string)) "invalid assistant is excluded"
              [ "pending-user" ] (List.map (fun (m : K.chat_message) -> m.id) messages);
            Alcotest.(check (float 0.001)) "invalid kind is reported" 1.0
              (drop_value invalid_payload -. before);
            let pending = MS.pending_messages_of_messages ~targets:[ keeper_name ] messages in
            Alcotest.(check int) "input remains pending" 1 (List.length pending);
            match K.load_all_result ~base_dir ~keeper_name with
            | Error _ -> ()
            | Ok _ -> Alcotest.fail "strict reader accepted an invalid kind"))
    [ `String "weird"; `String ""; `String " "; `Int 1; `Null; `Bool false ]

let settled_failure key content =
  { K.Settled_failure.delivery_key = operation_delivery_key key
  ; content
  ; failure_kind = None
  ; turn_ref = None
  ; route = lazy K.Row_route.none
  ; tool_calls = lazy []
  }
;;

let settled_failure_rows path =
  read_file path |> String.split_on_char '\n'
  |> List.filter (fun line -> String.trim line <> "")
  |> List.length
;;

let test_settlement_reuses_an_existing_terminal_failure () =
  let base_dir = temp_base_path "keeper-chat-store-terminal-failure" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_dir)
    (fun () ->
      let keeper_name = "keeper-chat-terminal-failure" in
      let path = chat_path ~base_dir ~keeper_name in
      let delivery_key = operation_delivery_key "kmsg-detailed-failure" in
      let content = "The model provider refused the request" in
      let row_id =
        match K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key ~content () with
        | Ok (K.Appended { row_id }) -> row_id
        | Ok (K.Already_present _) -> Alcotest.fail "the terminal row already existed"
        | Error detail -> Alcotest.fail detail
      in
      let before = read_file path in
      let route = lazy (Alcotest.fail "a reused row must not force the settlement route") in
      let tool_calls = lazy (Alcotest.fail "a reused row must not read the tool calls") in
      let generic = "The operation could not complete" in
      (match K.append_settled_failure_once ~base_dir ~keeper_name
          ~delivery_key ~content:generic ~route ~tool_calls () with
       | Ok (K.Already_present { row_id = existing }) ->
         Alcotest.(check string) "single settlement returns the terminal row" row_id existing
       | Ok (K.Appended _) -> Alcotest.fail "the single settlement added a second failure"
       | Error detail -> Alcotest.fail detail);
      let candidate =
        { (settled_failure "kmsg-detailed-failure" generic) with route; tool_calls }
      in
      (match K.append_settled_failures_once ~base_dir ~keeper_name [ (), candidate ] with
       | Ok [ (), Ok (K.Already_present { row_id = existing }) ] ->
         Alcotest.(check string) "batch settlement returns the terminal row" row_id existing
       | Ok [ (), Ok (K.Appended _) ] -> Alcotest.fail "batch settlement added a second failure"
       | Ok [ (), Error detail ] -> Alcotest.fail detail
       | Ok ([] | _ :: _ :: _) -> Alcotest.fail "batch settlement returned the wrong number of receipts"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check string) "both settlement paths preserve the detailed row bytes" before
        (read_file path);
      let assistant_key = operation_delivery_key "kmsg-assistant-then-settlement" in
      (match K.append_assistant_message_once ~base_dir ~keeper_name
          ~delivery_key:assistant_key ~content:"Assistant output" () with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "the assistant row already existed"
       | Error detail -> Alcotest.fail detail);
      (match K.append_settled_failure_once ~base_dir ~keeper_name
          ~delivery_key:assistant_key ~content:generic ~route:(lazy K.Row_route.none)
          ~tool_calls:(lazy []) () with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) -> Alcotest.fail "assistant output absorbed the settlement failure"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check int) "assistant output and its settlement both remain" 3
        (settled_failure_rows path))
;;

(* One read answers every failure as the single append would: an earlier row
   is found, a missing one is appended once, and a key repeated in the batch
   reuses the row the batch added. A second batch changes nothing. *)
let test_settled_failure_batch_answers_each_failure_once () =
  let base_dir = temp_base_path "keeper-chat-store-settled-failure-batch" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-settled-failure-batch" in
      let path = chat_path ~base_dir ~keeper_name in
      let earlier =
        match
          K.append_settled_failure_once ~base_dir ~keeper_name
            ~delivery_key:(operation_delivery_key "kmsg-batch-earlier")
            ~content:"earlier failure" ~route:(lazy K.Row_route.none) ~tool_calls:(lazy []) ()
        with
        | Ok (K.Appended { row_id }) -> row_id
        | Ok (K.Already_present _) -> Alcotest.fail "the earlier failure already existed"
        | Error detail -> Alcotest.fail detail
      in
      let batch =
        [ "earlier", settled_failure "kmsg-batch-earlier" "earlier failure"
        ; "first", settled_failure "kmsg-batch-new" "new failure"
        ; "repeat", settled_failure "kmsg-batch-new" "new failure"
        ; "second", settled_failure "kmsg-batch-other" "other failure"
        ]
      in
      let answers =
        match K.append_settled_failures_once ~base_dir ~keeper_name batch with
        | Ok answers -> answers
        | Error detail -> Alcotest.fail detail
      in
      let answer tag =
        match List.assoc_opt tag answers with
        | Some (Ok answer) -> answer
        | Some (Error detail) -> Alcotest.failf "%s was refused: %s" tag detail
        | None -> Alcotest.failf "%s has no answer" tag
      in
      Alcotest.(check (list string)) "every failure is answered beside its tag"
        [ "earlier"; "first"; "repeat"; "second" ] (List.map fst answers);
      (match answer "earlier" with
       | K.Already_present { row_id } ->
         Alcotest.(check string) "the earlier row answers" earlier row_id
       | K.Appended _ -> Alcotest.fail "the earlier failure was appended again");
      let first =
        match answer "first" with
        | K.Appended { row_id } -> row_id
        | K.Already_present _ -> Alcotest.fail "the new failure already existed"
      in
      (match answer "repeat" with
       | K.Already_present { row_id } ->
         Alcotest.(check string) "a repeated key reuses the batch's row" first row_id
       | K.Appended _ -> Alcotest.fail "a repeated key was appended twice");
      (match answer "second" with
       | K.Appended _ -> ()
       | K.Already_present _ -> Alcotest.fail "the other failure already existed");
      Alcotest.(check int) "one row per failure" 3 (settled_failure_rows path);
      let before = read_file path in
      (match K.append_settled_failures_once ~base_dir ~keeper_name batch with
       | Ok answers ->
         List.iter (fun (tag, answer) -> match answer with
           | Ok (K.Already_present _) -> ()
           | Ok (K.Appended _) -> Alcotest.failf "%s was appended again" tag
           | Error detail -> Alcotest.failf "%s was refused: %s" tag detail) answers
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check string) "a second batch leaves the transcript unchanged" before
        (read_file path))
;;

(* The batch writes the row the single append writes: same role, redacted
   content, route and provenance; only the id and time are minted per row. *)
let test_settled_failure_batch_writes_the_single_append_row () =
  let base_dir = temp_base_path "keeper-chat-store-settled-failure-parity" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let route =
        { K.Row_route.surface = Some (Masc.Surface_ref.Dashboard { session_id = Some "session" })
        ; conversation_id = Some "conversation"
        }
      in
      let delivery_key = operation_delivery_key "kmsg-batch-parity" in
      let content = "Keeper request failed: parity" in
      (match
         K.append_settled_failure_once ~base_dir ~keeper_name:"single-keeper" ~delivery_key
           ~content ~route:(lazy route) ~tool_calls:(lazy []) ()
       with
       | Ok (K.Appended _) -> ()
       | Ok (K.Already_present _) | Error _ -> Alcotest.fail "the single append wrote nothing");
      (match
         K.append_settled_failures_once ~base_dir ~keeper_name:"batch-keeper"
           [ ( ()
             , { K.Settled_failure.delivery_key
               ; content
               ; failure_kind = None
               ; turn_ref = None
               ; route = lazy route
               ; tool_calls = lazy []
               } )
           ]
       with
       | Ok [ (), Ok (K.Appended _) ] -> ()
       | Ok _ | Error _ -> Alcotest.fail "the batch wrote nothing");
      let row keeper_name =
        match K.load ~base_dir ~keeper_name with
        | [ (row : K.chat_message) ] ->
          ( row.role, row.content
          , Option.map Masc.Surface_ref.to_json row.surface, row.conversation_id
          , Option.map
              (fun (provenance : Keeper_chat_delivery_identity.delivery_provenance) ->
                 Keeper_chat_delivery_identity.delivery_provenance_fields provenance)
              row.delivery_provenance )
        | rows -> Alcotest.failf "%s holds %d rows" keeper_name (List.length rows)
      in
      Alcotest.(check bool) "the batch row equals the single row apart from id and time" true
        (row "single-keeper" = row "batch-keeper"))
;;

(* A quarantined key refuses only its own failure; the rest of the batch is
   appended and the quarantined rows stay as they were. *)
let test_settled_failure_batch_refuses_only_a_quarantined_key () =
  let base_dir = temp_base_path "keeper-chat-store-settled-failure-quarantine" in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_dir with _ -> ())
    (fun () ->
      let keeper_name = "keeper-chat-settled-failure-quarantine" in
      let path = chat_path ~base_dir ~keeper_name in
      let row id =
        persisted_provenance_row ~id ~role:"user" ~content:"hello"
          ~delivery_key:(operation_delivery_key "kmsg-batch-quarantined")
          ~transcript_slot:Keeper_chat_delivery_identity.Accepted_user ()
      in
      let quarantined =
        String.concat "\n"
          [ Yojson.Safe.to_string (row "duplicate-a")
          ; Yojson.Safe.to_string (row "duplicate-b")
          ]
        ^ "\n"
      in
      write_file path quarantined;
      match
        K.append_settled_failures_once ~base_dir ~keeper_name
          [ "quarantined", settled_failure "kmsg-batch-quarantined" "must not append"
          ; "fresh", settled_failure "kmsg-batch-fresh" "fresh failure"
          ]
      with
      | Error detail -> Alcotest.failf "one quarantined key refused the batch: %s" detail
      | Ok answers ->
        (match List.assoc_opt "quarantined" answers with
         | Some (Error _) -> ()
         | Some (Ok _) | None -> Alcotest.fail "a quarantined key accepted a failure");
        (match List.assoc_opt "fresh" answers with
         | Some (Ok (K.Appended _)) -> ()
         | Some (Ok (K.Already_present _)) | Some (Error _) | None ->
           Alcotest.fail "the fresh failure was not appended");
        Alcotest.(check bool) "the quarantined rows stay as they were" true
          (String.starts_with ~prefix:quarantined (read_file path));
        Alcotest.(check int) "only the fresh failure was added" 3 (settled_failure_rows path))
;;

let test_request_failure_kind_turn_ref_and_redaction () =
  with_eio_fs @@ fun () ->
  let base_dir = temp_base_path "keeper-chat-failure-kind" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-failure-kind" in
    let key1 = failure_key "kmsg-failure-kind-1" in
    let key2 = failure_key "kmsg-failure-kind-2" in
    let tref1 = Ids.Turn_ref.make ~trace_id:"trace-fail" ~absolute_turn:1 in
    let tref2 = Ids.Turn_ref.make ~trace_id:"trace-fail" ~absolute_turn:2 in
    let dirty_diag =
      "HTTP 401 reading /Users/alice/.masc/accounts/p1/key and /tmp/run.log token sk-ant-api03-verysecretvalue12345"
    in
    (match K.append_user_message_once ~base_dir ~keeper_name ~delivery_key:key1
        ~content:"please check" () with
     | Ok _ -> () | Error err -> Alcotest.fail err);
    (match K.append_request_failure_once ~base_dir ~keeper_name ~delivery_key:key1
        ~failure_kind:Keeper_request_failure.Failure_kind.Key_refused
        ~turn_ref:tref1 ~content:dirty_diag () with
     | Ok (K.Appended _) -> ()
     | Ok (K.Already_present _) -> Alcotest.fail "unexpected duplicate"
     | Error err -> Alcotest.fail err);
    (match K.append_settled_failure_once ~base_dir ~keeper_name ~delivery_key:key2
        ~failure_kind:Keeper_request_failure.Failure_kind.Not_started
        ~turn_ref:tref2 ~route:(lazy K.Row_route.none) ~tool_calls:(lazy [])
        ~content:"spawn refused at /private/var/tmp/cli.sock" () with
     | Ok (K.Appended _) -> ()
     | Ok (K.Already_present _) -> Alcotest.fail "unexpected duplicate settled"
     | Error err -> Alcotest.fail err);
    let rows =
      match K.load_all_result ~base_dir ~keeper_name with
      | Ok rows -> rows
      | Error err -> Alcotest.fail (K.strict_decode_error_to_string err)
    in
    (match rows with
     | [ user; req_fail; settled_fail ] ->
       Alcotest.(check bool) "user has no failure_kind" true (user.failure_kind = None);
       Alcotest.(check bool) "request_failure keeps Key_refused" true
         (req_fail.failure_kind = Some Keeper_request_failure.Failure_kind.Key_refused);
       Alcotest.(check bool) "request_failure keeps turn_ref" true
         (Option.equal Ids.Turn_ref.equal req_fail.turn_ref (Some tref1));
       List.iter (fun forbidden ->
         if String_util.contains_substring req_fail.content forbidden then
           Alcotest.failf "request_failure leaked %S in %S" forbidden req_fail.content)
         [ "/Users/"; "/tmp/"; ".masc/"; "sk-ant-" ];
       Alcotest.(check bool) "settled_failure keeps Not_started" true
         (settled_fail.failure_kind = Some Keeper_request_failure.Failure_kind.Not_started);
       Alcotest.(check bool) "settled_failure keeps turn_ref" true
         (Option.equal Ids.Turn_ref.equal settled_fail.turn_ref (Some tref2));
       if String_util.contains_substring settled_fail.content "/private/" then
         Alcotest.failf "settled_failure leaked path in %S" settled_fail.content
     | _ -> Alcotest.failf "expected 3 rows, got %d" (List.length rows));
    let transcript = K.transcript_of_messages ~turn_ref:tref1 rows in
    Alcotest.(check int) "tref1 matches 1 failure row" 1 (List.length transcript.assistant);
    Alcotest.(check int) "tref1 joins its accepted user" 1 (List.length transcript.user);
    let projected = K.to_json_array ~trace_block_by_turn_ref:(fun _ -> None) rows in
    (match projected with
     | `List [ _; `Assoc fields1; `Assoc fields2 ] ->
       Alcotest.(check bool) "projected request_failure carries failure_kind" true
         (List.assoc_opt "failure_kind" fields1 = Some (`String "key_refused"));
       Alcotest.(check bool) "projected settled_failure carries failure_kind" true
         (List.assoc_opt "failure_kind" fields2 = Some (`String "not_started"))
     | _ -> Alcotest.fail "unexpected to_json_array shape");
    let blocking_file = Filename.concat base_dir "not-a-dir" in
    Out_channel.with_open_bin blocking_file (fun oc -> Out_channel.output_string oc "x");
    let blocked_base = Filename.concat blocking_file "Users/alice/.masc/sub" in
    (match K.append_request_failure_once ~base_dir:blocked_base ~keeper_name
        ~delivery_key:key1 ~failure_kind:Keeper_request_failure.Failure_kind.Not_started
        ~content:"ignored" () with
     | Ok _ -> Alcotest.fail "blocked base_dir must fail append"
     | Error persist_err ->
       (* #54306: the diagnostic that stays inside the workspace keeps the
          store path that failed, so an operator can find the file. The
          redaction guards the same text where it leaves the workspace, so
          its assertions move to the outbound projection below. *)
       Alcotest.(check bool) "report_store_failure keeps the failed store path" true
         (String_util.contains_substring persist_err "not-a-dir");
       Alcotest.(check bool) "report_store_failure keeps the .masc segment" true
         (String_util.contains_substring persist_err ".masc/");
       let projected_err = Keeper_request_failure.sanitize_person_text persist_err in
       List.iter (fun forbidden ->
         if String_util.contains_substring projected_err forbidden then
           Alcotest.failf "projected report_store_failure leaked %S in %S" forbidden
             projected_err)
         [ "/Users/"; "/tmp/"; "/var/"; ".masc/"; "not-a-dir" ];
       Alcotest.(check bool) "projected report_store_failure redacts server paths" true
         (String_util.contains_substring projected_err "[REDACTED_PATH]"));
    let direct_store_err =
      Masc.Keeper_chat_store_paths.report_store_failure
        ~operation:Keeper_chat_store_operation.Append
        ~keeper_name
        ~what:"append"
        (Sys_error "/Users/alice/repo/.masc/keeper_chat/k.jsonl: Permission denied (sk-ant-api03-secret123456)")
    in
    (* Same contract on the direct diagnostic: the raw detail keeps the exact
       store path for the operator, and the workspace-boundary projection
       replaces the path token and any secret the exception carried. *)
    Alcotest.(check bool) "direct report_store_failure keeps the store path" true
      (String_util.contains_substring direct_store_err
         "/Users/alice/repo/.masc/keeper_chat/k.jsonl");
    let projected_direct = Keeper_request_failure.sanitize_person_text direct_store_err in
    List.iter (fun forbidden ->
      if String_util.contains_substring projected_direct forbidden then
        Alcotest.failf "projected direct report_store_failure leaked %S in %S" forbidden
          projected_direct)
      [ "/Users/"; ".masc/"; "sk-ant-" ];
    Alcotest.(check bool) "projected direct report_store_failure emits [REDACTED_PATH]" true
      (String_util.contains_substring projected_direct "[REDACTED_PATH]"))
;;

let test_failure_kind_tolerant_decode_and_read_drops () =
  let base_dir = temp_base_path "keeper-chat-failure-kind-drops" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_dir) (fun () ->
    let keeper_name = "keeper-failure-kind-drops" in
    let path = chat_path ~base_dir ~keeper_name in
    let drops_before = drop_value "invalid_payload" in
    write_file path
      (String.concat "\n"
         [ {|{"id":"legacy-fail","role":"request_failure","content":"legacy failure","ts":1.0}|}
         ; {|{"id":"bad-kind","role":"request_failure","content":"bad kind","failure_kind":"invented","ts":2.0}|}
         ; {|{"id":"wrong-role","role":"assistant","content":"hi","failure_kind":"not_started","ts":3.0}|}
         ]
       ^ "\n");
    let rows = K.load ~base_dir ~keeper_name in
    let drops_after = drop_value "invalid_payload" in
    Alcotest.(check int) "legacy and malformed rows stay readable" 3 (List.length rows);
    Alcotest.(check bool) "read drops recorded for bad/misplaced failure_kind" true
      (drops_after -. drops_before >= 2.0);
    List.iter (fun (row : K.chat_message) ->
      Alcotest.(check bool) ("row failure_kind decoded as None: " ^ row.id) true
        (row.failure_kind = None)) rows)
;;

let suites =
  [ ( "failure records"
    , [ Alcotest.test_case "server failure roundtrip" `Quick
            test_request_failure_roundtrip
      ; Alcotest.test_case "completed output survives failure reload" `Quick
            test_failure_completed_output_roundtrip
      ; Alcotest.test_case "failure after reply preserves terminal authority" `Quick
            test_failure_after_reply_preserves_terminal_authority
      ; Alcotest.test_case "failure route is read only when the row is written" `Quick
            test_failure_route_is_read_only_when_the_row_is_written
      ; Alcotest.test_case "unknown row contract cannot acknowledge input" `Quick
            test_unknown_row_contract_cannot_acknowledge_input
      ; Alcotest.test_case "request_failure persists typed failure_kind, turn_ref, and path redaction"
            `Quick test_request_failure_kind_turn_ref_and_redaction
      ; Alcotest.test_case "legacy and invalid failure_kind values decode tolerantly" `Quick
            test_failure_kind_tolerant_decode_and_read_drops
      ] )
  ; ( "settled failures"
    , [ Alcotest.test_case "settlement reuses an existing terminal failure"
            `Quick test_settlement_reuses_an_existing_terminal_failure
      ; Alcotest.test_case "settled failure batch answers each failure once"
            `Quick test_settled_failure_batch_answers_each_failure_once
      ; Alcotest.test_case "settled failure batch refuses only a quarantined key"
            `Quick test_settled_failure_batch_refuses_only_a_quarantined_key
      ; Alcotest.test_case "settled failure batch writes the single append row"
            `Quick test_settled_failure_batch_writes_the_single_append_row
      ] )
  ]
