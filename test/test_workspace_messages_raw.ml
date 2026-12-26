module Types = Masc_domain

open Masc

let with_test_env ?(agent_name = Some "claude") f =
  Eio_main.run @@ fun env ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Workspace.with_scratch_config ~fs @@ fun config ->
  ignore (Workspace.init config ~agent_name);
  f config

let test_get_messages_raw_limit_and_order () =
  with_test_env (fun config ->
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 1" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 2" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 3" in
    let msgs = Workspace.get_messages_raw config ~since_seq:0 ~limit:2 in
    let contents = List.map (fun (msg : Masc_domain.message) -> msg.content) msgs in
    Alcotest.(check int) "limit respected" 2 (List.length msgs);
    Alcotest.(check (list string)) "newest messages first"
      ["Message 3"; "Message 2"] contents
  )

let test_get_messages_raw_since_seq_stops_early () =
  with_test_env (fun config ->
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 1" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 2" in
    let _ = Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content:"Message 3" in
    let baseline = Workspace.get_messages_raw config ~since_seq:0 ~limit:10 in
    let cutoff_seq =
      match baseline with
      | _latest :: second :: _ -> second.seq
      | _ -> Alcotest.fail "expected at least two messages in baseline"
    in
    let msgs = Workspace.get_messages_raw config ~since_seq:cutoff_seq ~limit:10 in
    let contents = List.map (fun (msg : Masc_domain.message) -> msg.content) msgs in
    Alcotest.(check (list string)) "only newer than since_seq"
      ["Message 3"] contents
  )

let test_get_messages_raw_large_history_keeps_newest_window () =
  with_test_env (fun config ->
    for i = 1 to 20 do
      let _ =
        Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude"
          ~content:(Printf.sprintf "Message %d" i)
      in
      ()
    done;
    let msgs = Workspace.get_messages_raw config ~since_seq:5 ~limit:3 in
    let contents = List.map (fun (msg : Masc_domain.message) -> msg.content) msgs in
    Alcotest.(check (list string)) "large history keeps newest 3"
      [ "Message 20"; "Message 19"; "Message 18" ] contents
  )

let test_formatted_messages_cursor_pages () =
  with_test_env ~agent_name:None (fun config ->
    let rows since_seq =
      Workspace.get_messages config ~since_seq ~limit:2
      |> String.split_on_char '\n'
      |> List.drop 2
      |> List.filter (fun line -> line <> "")
    in
    let check_empty label since_seq =
      Alcotest.(check (list string)) label ["(no new messages)"] (rows since_seq)
    in
    check_empty "empty workspace" None;
    let send content =
      Workspace.broadcast ~audience:Workspace_broadcast.System_record config
        ~from_agent:"claude" ~content
      |> Result.get_ok
    in
    let first = send "first" in
    let second = send "second" in
    let third = send "third" in
    let fourth = send "fourth" in
    let check_page label since_seq expected =
      let lines = rows since_seq in
      Alcotest.(check int) label (List.length expected) (List.length lines);
      List.iter2
        (fun (seq, content) line ->
          Alcotest.(check bool) ("rendered sequence and content: " ^ content) true
            (String.starts_with ~prefix:(Printf.sprintf "[seq=%d] " seq) line
             && String.ends_with ~suffix:("claude: " ^ content) line))
        expected lines
    in
    check_page "without cursor, newest messages first" None
      [fourth.seq, "fourth"; third.seq, "third"];
    check_page "explicit zero starts with the first unseen sequence" (Some 0)
      [first.seq, "first"; second.seq, "second"];
    check_page "second page picks up after the prior final sequence" (Some second.seq)
      [third.seq, "third"; fourth.seq, "fourth"];
    check_empty "caught up to latest sequence" (Some fourth.seq))

let test_posted_messages_count_only_posts_on_each_page () =
  with_test_env ~agent_name:None (fun config ->
    let send ?msg_type ?sender_origin audience content =
      match Workspace.broadcast ?msg_type ?sender_origin ~audience config ~from_agent:"alpha" ~content with
      | Ok receipt -> receipt.seq
      | Error error -> Alcotest.fail (Workspace.broadcast_error_to_string error)
    in
    let post sender_origin =
      send ~sender_origin Workspace_broadcast.Fleet_conversation
    in
    let activity () = send Workspace_broadcast.System_record "Claimed task-1" in
    let page ?posted_only since_seq =
      Workspace.get_messages ?posted_only config ~since_seq ~limit:2
      |> String.split_on_char '\n'
      |> List.filter_map (fun line ->
        if String.starts_with ~prefix:"[seq=" line
        then Some (Scanf.sscanf line "[seq=%d]" Fun.id)
        else None)
    in
    ignore (activity ());
    (* Same actor and body as a system record, but posted through MCP. *)
    let first = post Masc_domain.External_request "Claimed task-1" in
    ignore (activity ());
    let second = post Masc_domain.Keeper_runtime "@@all shared maintenance" in
    let third = post Masc_domain.Authenticated_operator "ready" in
    let fourth = activity () in
    (* A cache correction retains the original Keeper's origin. The same
       text as a regular post must still count on the first page. *)
    let fifth =
      send ~msg_type:Masc_domain.Msg_cache_invalidated ~sender_origin:Masc_domain.Keeper_runtime
        Workspace_broadcast.Fleet_conversation "Claimed task-1"
    in
    let check = Alcotest.(check (list int)) in
    check "default log includes activity" [ fifth; fourth ] (page None);
    check "explicit full log" [ fifth; fourth ] (page ~posted_only:false None);
    check "latest posts before a burst" [ third; second ] (page ~posted_only:true None);
    check "first page skips activity" [ first; second ] (page ~posted_only:true (Some 0));
    check "next page uses the last returned sequence" [ third ]
      (page ~posted_only:true (Some second));
    check "no new posts" [] (page ~posted_only:true (Some third)))

let test_repeated_mention_delivers_each_canonical_event () =
  with_test_env (fun config ->
    let previous_activity = Atomic.get Workspace_hooks.activity_emit_fn in
    let previous_wake =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun _mention -> Workspace_broadcast.Passive)
    in
    Eio.Switch.run @@ fun sw ->
    Eio.Switch.on_release sw (fun () ->
      Atomic.set Workspace_hooks.activity_emit_fn previous_activity;
      Workspace_broadcast.set_on_broadcast_mention previous_wake);
    let publications = ref [] in
    let activities = ref [] in
    let wakes = ref [] in
    let channel = Workspace.broadcast_channel config in
    (match
       Workspace.backend_subscribe config ~channel
         ~callback:(fun message -> publications := message :: !publications)
     with
     | Ok () -> ()
     | Error error ->
         Alcotest.failf "subscribe failed: %s" (Backend_types.show_error error));
    Atomic.set Workspace_hooks.activity_emit_fn
      (fun _config ~actor:_ ?subject ~kind ~payload:_ ~tags:_ () ->
        let subject =
          Option.map
            (fun (entity : Workspace_hooks.activity_entity) -> entity.id)
            subject
        in
        activities := (kind, subject) :: !activities);
    Workspace_broadcast.set_on_broadcast_mention
      (fun delivery ->
        wakes := delivery.mention :: !wakes;
        Workspace_broadcast.Accepted);
    let content = "@gemini review the canonical event" in
    ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content);
    ignore (Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content);
    let persisted =
      Workspace.get_all_messages_raw config ~since_seq:0
      |> List.filter (fun (message : Masc_domain.message) ->
        String.equal message.msg_type "broadcast"
        && String.equal message.content content)
    in
    Alcotest.(check int) "durable messages" 2 (List.length persisted);
    (match persisted with
     | first :: second :: _ ->
         Alcotest.(check bool) "distinct durable sequence" true
           (first.seq <> second.seq)
     | _ -> Alcotest.fail "expected two durable messages");
    let durable_sequences =
      persisted
      |> List.map (fun (message : Masc_domain.message) -> message.seq)
      |> List.sort Int.compare
    in
    let published_sequences =
      !publications
      |> List.map (fun envelope ->
        match
          Yojson.Safe.from_string envelope
          |> Masc_domain.message_of_yojson
        with
        | Ok (message : Masc_domain.message) -> message.seq
        | Error error ->
          Alcotest.failf "published message failed typed decode: %s" error)
      |> List.sort Int.compare
    in
    Alcotest.(check (list int))
      "each publication carries its durable sequence"
      durable_sequences
      published_sequences;
    Alcotest.(check (list (pair string (option string))))
      "each broadcast emits exact activity kinds and mention subject"
      [ ( Event_kind.Message.to_string Event_kind.Message.Broadcast
        , None )
      ; ( Event_kind.Message.to_string Event_kind.Message.Mentioned
        , Some "gemini" )
      ; ( Event_kind.Message.to_string Event_kind.Message.Broadcast
        , None )
      ; ( Event_kind.Message.to_string Event_kind.Message.Mentioned
        , Some "gemini" )
      ]
      (List.rev !activities);
    Alcotest.(check (list (option string))) "mention wake hooks"
      [ Some "gemini"; Some "gemini" ] (List.rev !wakes))

let test_failed_authoritative_write_suppresses_fanout () =
  with_test_env (fun config ->
    let previous_activity = Atomic.get Workspace_hooks.activity_emit_fn in
    let previous_observer =
      Atomic.get Workspace_hooks.workspace_broadcast_observed_fn
    in
    let previous_mention =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention (fun _ ->
        Workspace_broadcast.Passive)
    in
    let previous_write =
      Workspace_broadcast.For_testing.replace_write_json_commit
        (fun _config _path _json -> Error "injected authoritative failure")
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set Workspace_hooks.activity_emit_fn previous_activity;
        Atomic.set
          Workspace_hooks.workspace_broadcast_observed_fn
          previous_observer;
        Workspace_broadcast.set_on_broadcast_mention previous_mention;
        let (_ :
          Workspace_utils_backend_setup.config ->
          string ->
          Yojson.Safe.t ->
          (Workspace_utils.write_json_commit, string) result) =
          Workspace_broadcast.For_testing.replace_write_json_commit
            previous_write
        in
        ())
      (fun () ->
        let publications = ref 0 in
        let activities = ref 0 in
        let mentions = ref 0 in
        let observations = ref 0 in
        (match
           Workspace.backend_subscribe
             config
             ~channel:(Workspace.broadcast_channel config)
             ~callback:(fun _ -> incr publications)
         with
         | Ok () -> ()
         | Error error ->
           Alcotest.failf "subscribe failed: %s" (Backend_types.show_error error));
        Atomic.set Workspace_hooks.activity_emit_fn
          (fun _config ~actor:_ ?subject:_ ~kind:_ ~payload:_ ~tags:_ () ->
            incr activities);
        Atomic.set Workspace_hooks.workspace_broadcast_observed_fn
          (fun ~msg_type:_ ~elapsed_s:_ -> incr observations);
        Workspace_broadcast.set_on_broadcast_mention (fun _ ->
          incr mentions;
          Workspace_broadcast.Accepted);
        (match
           Workspace.broadcast ~audience:Workspace_broadcast.System_record
             config
             ~from_agent:"claude"
             ~content:"passive message must not fan out"
         with
         | Error (Workspace_broadcast.Broadcast_not_persisted detail) ->
           Alcotest.(check string)
             "typed write failure"
             "injected authoritative failure"
             detail
         | Error error ->
           Alcotest.failf
             "write failure used the wrong error variant: %s"
             (Workspace.broadcast_error_to_string error)
         | Ok _ -> Alcotest.fail "failed write reported a committed broadcast");
        Alcotest.(check int) "backend publication suppressed" 0 !publications;
        Alcotest.(check int) "activity suppressed" 0 !activities;
        Alcotest.(check int) "mention callback suppressed" 0 !mentions;
        Alcotest.(check int) "success latency observation suppressed" 0 !observations))
;;

let with_failed_message_commit f =
  let previous_write =
    Workspace_broadcast.For_testing.replace_write_json_commit
      (fun _config _path _json -> Error "injected canonical message failure")
  in
  Fun.protect
    ~finally:(fun () ->
      let (_ :
        Workspace_utils_backend_setup.config ->
        string ->
        Yojson.Safe.t ->
        (Workspace_utils.write_json_commit, string) result) =
        Workspace_broadcast.For_testing.replace_write_json_commit previous_write
      in
      ())
    f

let pending_mention config =
  let content = "@gemini pending at restart" in
  let pending = with_failed_message_commit (fun () ->
    Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude" ~content
    |> Result.get_ok) in
  let dir = Filename.concat (Workspace_utils.masc_dir config)
      Workspace_broadcast.mention_outbox_dirname in
  let path = Filename.concat dir (pending.request_id ^ ".json") in
  content, pending, path

let test_disk_marker_is_only_a_floor_for_memory () =
  with_test_env (fun config ->
    let _, pending, path = pending_mention config in
    let memory = {config with Workspace_utils.backend = Memory (Backend.Memory.create ())} in
    let replay = Workspace_broadcast.reconcile_pending_mentions memory |> Result.get_ok in
    Alcotest.(check int) "memory does not adopt a disk marker" 0 replay.outbox_rows;
    let state = Workspace_bootstrap.default_workspace_state memory in
    Alcotest.(check int) "still reserves the disk number" pending.seq state.message_seq;
    Alcotest.(check bool) "no effect on the disk marker" true (Sys.file_exists path))

let test_rejected_retry_agrees_with_outbox_recovery () =
  with_test_env (fun config ->
    let content, pending, path = pending_mention config in
    let original = Workspace_utils.read_json config path in
    let fields = match original with `Assoc fields -> fields | _ -> Alcotest.fail "marker" in
    let invalid = `Assoc (("seq", `Int 0) :: List.remove_assoc "seq" fields) in
    Workspace_utils.write_json config path invalid;
    let reply = Workspace_broadcast.broadcast_once ~request_id:pending.request_id config
        ~from_agent:"claude" ~content in
    let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
    Alcotest.(check int) "recovery rejects the invalid sequence" 1 report.corrupt_rows;
    match reply with
    | Error (Workspace_broadcast.Broadcast_dependency_unavailable _) -> ()
    | Error error -> Alcotest.fail (Workspace_broadcast.broadcast_error_to_string error)
    | Ok delivery -> Alcotest.failf "retry returned %d" delivery.seq)

let test_accepted_outbox_reserves_its_sequence () =
  with_test_env (fun config ->
    let open Alcotest in
    let pending = with_failed_message_commit (fun () ->
      Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude"
        ~content:"@gemini reserved before the message copy"
      |> Result.get_ok) in
    check string "outbox accepted" "deferred"
      (Workspace_broadcast.mention_delivery_kind pending.mention_delivery);
    let state = Workspace_state.read_state config in
    let reset () = Workspace_state.write_state config {state with message_seq = 0} in
    reset ();
    Workspace_bootstrap.reconcile_message_seq config (Workspace_utils.state_path config);
    let reconciled = (Workspace_state.read_state config).message_seq in
    Workspace_utils.write_json config (Workspace_utils.state_path config) (`Assoc []);
    let issued = Workspace_state.next_seq config in
    check (pair int int) "boot and damaged-state recovery both reserve the outbox"
      (pending.seq, pending.seq + 1) (reconciled, issued))

let test_durable_outbox_defers_failed_message_commit () =
  with_test_env (fun config ->
    let previous_wake =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun _delivery -> Workspace_broadcast.Accepted)
    in
    Fun.protect
      ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention previous_wake)
      (fun () ->
         let delivery =
           with_failed_message_commit (fun () ->
             Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude"
               ~content:"@gemini recover me"
             |> Result.get_ok)
         in
         Alcotest.(check string)
           "durably queued mention is explicitly deferred"
           "deferred"
           (Workspace_broadcast.mention_delivery_kind delivery.mention_delivery);
         let report =
           Workspace_broadcast.reconcile_pending_mentions config
           |> Result.get_ok
         in
         Alcotest.(check int) "recovery accepts retained outbox" 1 report.accepted;
         let recovered =
           Workspace.get_all_messages_raw config ~since_seq:0
           |> List.filter (fun (message : Masc_domain.message) ->
             String.equal message.request_id delivery.request_id)
         in
         Alcotest.(check int) "one canonical message is recovered" 1
           (List.length recovered)))

let test_quarantine_removes_the_literal_leaf () =
  with_test_env (fun config ->
    let dir = Filename.concat (Workspace_utils.masc_dir config)
      Workspace_broadcast.mention_outbox_dirname in
    let nested = Filename.concat dir "a" in
    Workspace_utils.mkdir_p nested;
    let path = Filename.concat dir "a:b.json" and unrelated = Filename.concat nested "b.json" in
    Out_channel.with_open_bin path (fun oc -> output_string oc "quarantine this");
    Out_channel.with_open_bin unrelated (fun oc -> output_string oc "retain this");
    let report = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
    Alcotest.(check int) "one quarantine" 1 (List.length report.quarantine_receipts);
    Alcotest.(check (pair bool bool)) "literal removed, nested preserved"
      (false, true) (Sys.file_exists path, Sys.file_exists unrelated);
    Alcotest.(check string) "unchanged sibling" "retain this"
      (In_channel.with_open_bin unrelated In_channel.input_all);
    let again = Workspace_broadcast.reconcile_pending_mentions config |> Result.get_ok in
    Alcotest.(check int) "no second quarantine" 0 again.corrupt_rows)

let test_retry_reconciles_existing_intake_only () =
  with_test_env (fun config ->
    let module B = Workspace_broadcast in
    let request_id = Workspace_request_id.(create () |> to_string) in
    let attempts = ref 0 and repairs = ref 0 in
    let prior = B.For_testing.replace_on_broadcast_mention (fun delivery ->
      match delivery.mention_delivery with
      | Pending -> incr attempts; B.Accepted
      | Already_accepted -> incr repairs; B.Deferred Target_state_unavailable
      | Rejected _ | Deferred _ | Passive | Accepted -> B.Deferred Handler_unavailable) in
    Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention prior) (fun () ->
      let send () = B.broadcast_once ~request_id config ~from_agent:"sender"
          ~content:"@review evaluate" |> Result.get_ok in
      let first = send () in
      let retry = send () in
      Alcotest.(check int) "a single new intake" 1 !attempts;
      Alcotest.(check int) "one attempt to restore an existing intake" 1 !repairs;
      Alcotest.(check int) "same number" first.seq retry.seq;
      Alcotest.(check bool) "a failed wake cannot reverse an acceptance" true
        (retry.mention_delivery = B.Already_accepted)))

let test_delivery_requires_a_workspace_writer () =
  with_test_env (fun config ->
    let module B = Workspace_broadcast in
    let dir = Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname in
    let sidecar = File_lock_eio.lock_file_path dir in
    let before = (Workspace_state.read_state config).message_seq in
    Unix.mkfifo sidecar 0o600;
    Fun.protect ~finally:(fun () -> Unix.unlink sidecar) (fun () ->
      let result = B.broadcast ~audience:B.System_record config ~from_agent:"claude"
          ~content:"@gemini cannot enter delivery" in
      (match result with
       | Error (B.Broadcast_dependency_unavailable _) -> ()
       | Ok _ | Error _ -> Alcotest.fail "an unavailable writer must not publish");
      let request_id = Workspace_request_id.(create () |> to_string) in
      let passive = B.broadcast_once ~request_id config ~from_agent:"claude"
          ~content:"a producer owns this request" in
      Alcotest.(check bool) "passive producer cannot publish without ownership" true
        (Result.is_error passive);
      Alcotest.(check bool) "recovery refused" true
        (Result.is_error (B.reconcile_pending_mentions config));
      Alcotest.(check int) "no sequence consumed" before (Workspace_state.read_state config).message_seq);
    Alcotest.(check int) "no phantom obligation" 0
      (B.reconcile_pending_mentions config |> Result.get_ok).outbox_rows)

let test_terminal_delivery_cannot_remove_a_replacement () =
  with_test_env (fun config ->
    let module B = Workspace_broadcast in
    let dir = Filename.concat (Workspace_utils.masc_dir config) B.mention_outbox_dirname in
    let file id = Filename.concat dir (id ^ ".json") in
    let replaced = "a different obligation" in
    let prior = B.For_testing.replace_on_broadcast_mention (fun receipt ->
      Out_channel.with_open_bin (file receipt.request_id) (fun oc -> output_string oc replaced);
      B.Accepted) in
    let receipt = Fun.protect ~finally:(fun () -> B.set_on_broadcast_mention prior) (fun () ->
      B.broadcast ~audience:B.System_record config ~from_agent:"claude"
        ~content:"@gemini replacement during acceptance"
      |> Result.get_ok) in
    let path = file receipt.request_id in
    Alcotest.(check bool) "terminal cleanup leaves a replacement" true (Sys.file_exists path);
    Alcotest.(check string) "the new bytes survive" replaced
      (In_channel.with_open_bin path In_channel.input_all))

let test_malformed_outbox_is_quarantined_before_successor_delivery () =
  with_test_env (fun config ->
    let previous_wake =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun _delivery -> Workspace_broadcast.Accepted)
    in
    Fun.protect
      ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention previous_wake)
      (fun () ->
    let outbox_dir =
      Filename.concat (Workspace_utils.masc_dir config) "message-mention-outbox"
    in
    let malformed_path = Filename.concat outbox_dir "malformed.json" in
    let successor =
      with_failed_message_commit (fun () ->
        Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude"
          ~content:"@gemini follows quarantined row"
        |> Result.get_ok)
    in
    Workspace_utils.write_json config
      malformed_path
      (`Assoc [ "unexpected", `Bool true ]);
    Alcotest.(check string)
      "successor waits in the durable outbox"
      "deferred"
      (Workspace_broadcast.mention_delivery_kind successor.mention_delivery);
    let report =
      Workspace_broadcast.reconcile_pending_mentions config
      |> Result.get_ok
    in
    Alcotest.(check bool) "quarantine releases the global barrier" false
      report.global_barrier;
    Alcotest.(check int) "malformed outbox remains observable" 1 report.corrupt_rows;
    Alcotest.(check int) "successor is delivered after quarantine" 1 report.accepted;
    let receipt =
      match report.quarantine_receipts with
      | [ receipt ] -> receipt
      | receipts ->
        Alcotest.failf "expected one quarantine receipt, got %d" (List.length receipts)
    in
    (match receipt.reason with
     | Workspace_broadcast.Malformed_filename -> ()
     | _ -> Alcotest.fail "wrong typed quarantine reason");
    Alcotest.(check bool) "corrupt source removed" false (Sys.file_exists malformed_path);
    let quarantine_path =
      Filename.concat
        (Filename.concat
           (Workspace_utils.masc_dir config)
           "message-mention-outbox-quarantine")
        receipt.quarantine_name
    in
    Alcotest.(check bool) "quarantine evidence committed" true
      (Sys.file_exists quarantine_path);
    let evidence = Workspace_utils.read_json config quarantine_path in
    let open Yojson.Safe.Util in
    Alcotest.(check string) "quarantine evidence schema"
      "masc.workspace_mention_outbox_quarantine.v1"
      (evidence |> member "schema" |> to_string);
    Alcotest.(check string) "quarantine evidence source"
      "malformed.json"
      (evidence |> member "source_name" |> to_string);
    Alcotest.(check string) "quarantine evidence reason"
      "malformed_filename"
      (evidence |> member "reason" |> to_string);
    Alcotest.(check string) "quarantine evidence raw digest"
      receipt.raw_sha256
      (evidence |> member "raw_sha256" |> to_string);
    let encoded_raw = evidence |> member "raw_base64" |> to_string in
    Alcotest.(check string) "quarantine evidence preserves raw row"
      (Yojson.Safe.to_string (`Assoc [ "unexpected", `Bool true ]))
      (encoded_raw |> Base64.decode_exn |> Yojson.Safe.from_string
       |> Yojson.Safe.to_string)))

let test_startup_schema_preflight_rejects_unpurged_message () =
  with_test_env (fun config ->
    let old_row =
      `Assoc
        [ "seq", `Int 1
        ; "from_agent", `String "claude"
        ; "content", `String "pre-current-schema"
        ; "timestamp", `Float 1.0
        ; "mention", `Null
        ; "msg_type", `String "broadcast"
        ]
    in
    Workspace_utils.write_json
      config
      (Filename.concat
         (Workspace_utils.messages_dir config)
         "000000001_claude_old_broadcast.json")
      old_row;
    match Workspace_broadcast.validate_current_message_schema config with
    | Ok () -> Alcotest.fail "unpurged old message schema passed startup preflight"
    | Error [ rejection ] ->
      (match rejection.kind with
       | Workspace_broadcast.Message_row_incompatible -> ()
       | _ -> Alcotest.fail "old message row had the wrong rejection kind")
    | Error rejections ->
      Alcotest.failf "expected one schema rejection, got %d" (List.length rejections))

(* The delivery handler is the only place that sees a committed message. The
   dispatcher used to answer [Passive] for an unmentioned broadcast without
   calling the handler at all, so anything the handler does for the fleet —
   projecting the message into every Keeper's window — was wired to a call
   that never happened. *)
let test_unmentioned_broadcast_reaches_the_delivery_handler () =
  with_test_env (fun config ->
    let seen = ref [] in
    let previous =
      Workspace_broadcast.For_testing.replace_on_broadcast_mention
        (fun (delivery : Workspace_broadcast.broadcast_delivery) ->
           seen := delivery.content :: !seen;
           Workspace_broadcast.Passive)
    in
    Fun.protect
      ~finally:(fun () -> Workspace_broadcast.set_on_broadcast_mention previous)
      (fun () ->
        match
          Workspace.broadcast ~audience:Workspace_broadcast.System_record config ~from_agent:"claude"
            ~content:"fleet announcement with no mention"
        with
        | Error _ -> Alcotest.fail "broadcast was not persisted"
        | Ok delivery ->
          Alcotest.(check bool)
            "an unmentioned broadcast stays a passive mention delivery" true
            (delivery.mention_delivery = Workspace_broadcast.Passive);
          Alcotest.(check (list string))
            "the handler saw the committed message"
            [ "fleet announcement with no mention" ]
            !seen))

(* [limit] must count the messages a caller asked FOR, not the messages the
   store happened to read. When one agent's traffic fills the window, a caller
   that filters afterwards gets nothing back however large a window it asks
   for — every call site that filtered this way had grown its own multiplier
   (200, 2000, limit*5, limit*10 capped at 1000) and each one fails at some
   fleet size. The first assertion pins the behaviour that forced those
   multipliers; the rest pin the filtered read that removes the need for them. *)
let test_get_messages_matching_counts_matches_not_reads () =
  with_test_env (fun config ->
    let mine (m : Masc_domain.message) = String.equal m.from_agent "claude" in
    let say from_agent content =
      ignore
        (Workspace.broadcast
           ~audience:Workspace_broadcast.System_record
           config
           ~from_agent
           ~content)
    in
    say "claude" "mine 1";
    say "claude" "mine 2";
    for i = 1 to 20 do
      say "other" (Printf.sprintf "other %d" i)
    done;
    let unfiltered = Workspace.get_messages_raw config ~since_seq:0 ~limit:5 in
    Alcotest.(check int)
      "an unfiltered window of 5 holds none of this agent's messages"
      0
      (List.length (List.filter mine unfiltered));
    let matched =
      Workspace.get_messages_matching config ~since_seq:0 ~limit:5 ~keep:mine
    in
    Alcotest.(check int)
      "the filtered read returns every match under the limit"
      2
      (List.length matched);
    Alcotest.(check (list string))
      "matches come back newest first"
      [ "mine 2"; "mine 1" ]
      (List.map (fun (m : Masc_domain.message) -> m.content) matched))

let test_get_messages_matching_limit_bounds_matches () =
  with_test_env (fun config ->
    let mine (m : Masc_domain.message) = String.equal m.from_agent "claude" in
    let say from_agent content =
      ignore
        (Workspace.broadcast
           ~audience:Workspace_broadcast.System_record
           config
           ~from_agent
           ~content)
    in
    for i = 1 to 8 do
      say "claude" (Printf.sprintf "mine %d" i);
      say "other" (Printf.sprintf "other %d" i)
    done;
    let matched =
      Workspace.get_messages_matching config ~since_seq:0 ~limit:3 ~keep:mine
    in
    Alcotest.(check int) "limit bounds the matches" 3 (List.length matched);
    Alcotest.(check (list string))
      "and keeps the newest of them"
      [ "mine 8"; "mine 7"; "mine 6" ]
      (List.map (fun (m : Masc_domain.message) -> m.content) matched))

let test_get_messages_raw_large_directory_metered_yields_and_order () =
  with_test_env (fun config ->
    let template =
      match
        Workspace.broadcast
          ~audience:Workspace_broadcast.System_record
          config
          ~from_agent:"claude"
          ~content:"seed"
      with
      | Error error ->
        Alcotest.failf
          "seed broadcast failed: %s"
          (Workspace_broadcast.broadcast_error_to_string error)
      | Ok _ ->
        (match Workspace.get_messages_raw config ~since_seq:0 ~limit:1 with
         | [ msg ] -> msg
         | rows -> Alcotest.failf "expected 1 seed message, got %d" (List.length rows))
    in
    let msgs_dir = Workspace_utils.messages_dir config in
    let write_stub seq =
      let path =
        Filename.concat msgs_dir (Printf.sprintf "%09d_claude_stub.json" seq)
      in
      Out_channel.with_open_bin path (fun ch -> output_string ch "{}")
    in
    let write_msg seq content =
      let path =
        Filename.concat msgs_dir (Printf.sprintf "%09d_claude_broadcast.json" seq)
      in
      let msg =
        { template with
          seq
        ; content
        ; request_id = Printf.sprintf "req-%09d" seq
        }
      in
      Workspace_utils.write_json config path (Masc_domain.message_to_yojson msg)
    in
    for seq = 2 to 2480 do
      write_stub seq
    done;
    Out_channel.with_open_bin
      (Filename.concat msgs_dir "ignored_non_numeric.json")
      (fun ch -> output_string ch "{}");
    for seq = 2481 to 2500 do
      write_msg seq (Printf.sprintf "msg-%d" seq)
    done;
    Alcotest.(check int)
      "limit=0 returns empty immediately"
      0
      (List.length (Workspace.get_messages_raw config ~since_seq:0 ~limit:0));
    let top20 = Workspace.get_messages_raw config ~since_seq:0 ~limit:20 in
    Alcotest.(check (list int))
      "newest 20 messages selected in descending seq order"
      (List.init 20 (fun idx -> 2500 - idx))
      (List.map (fun (m : Masc_domain.message) -> m.seq) top20);
    let since2495 = Workspace.get_messages_raw config ~since_seq:2495 ~limit:20 in
    Alcotest.(check (list int))
      "since_seq filters older messages"
      [ 2500; 2499; 2498; 2497; 2496 ]
      (List.map (fun (m : Masc_domain.message) -> m.seq) since2495);
    Alcotest.(check (list int))
      "limit=1 returns the single newest message"
      [ 2500 ]
      (List.map
         (fun (m : Masc_domain.message) -> m.seq)
         (Workspace.get_messages_raw config ~since_seq:0 ~limit:1));
    (* A new file makes the next read list the directory again. [since_seq] at
       the newest message keeps that read from opening any message file. *)
    write_stub 1;
    let empty_ref = ref [] in
    (* Count the yields the scan itself performs, via the testing-only
       cumulative counter over full message-directory scans. This depends
       only on how many steps the scan takes, not on elapsed time, file
       waits, or a rival fiber's turns under load. *)
    let yields_before = Workspace.message_scan_yield_count_for_testing () in
    empty_ref := Workspace.get_messages_raw config ~since_seq:2500 ~limit:1;
    let scan_yields =
      Workspace.message_scan_yield_count_for_testing () - yields_before
    in
    Alcotest.(check int)
      "since_seq at head returns empty without reading files"
      0
      (List.length !empty_ref);
    Alcotest.(check bool)
      "metered yield still cooperates on 2500-file scan"
      true
      (scan_yields >= 1);
    Alcotest.(check bool)
      "metered yield avoids per-file yield storm"
      true
      (scan_yields <= 20))

let write_fixture_message ~template ~msgs_dir ~filename ~seq ~from_agent ~content =
  let msg =
    { template with
      Masc_domain.seq
    ; from_agent
    ; content
    ; request_id = Printf.sprintf "req-%s" filename
    }
  in
  let path = Filename.concat msgs_dir filename in
  let json_str = Yojson.Safe.to_string (Masc_domain.message_to_yojson msg) in
  Out_channel.with_open_bin path (fun ch -> output_string ch json_str);
  path

let seed_template config =
  match
    Workspace.broadcast
      ~audience:Workspace_broadcast.System_record
      config
      ~from_agent:"claude"
      ~content:"seed"
  with
  | Error error ->
    Alcotest.failf
      "seed broadcast failed: %s"
      (Workspace_broadcast.broadcast_error_to_string error)
  | Ok _ ->
    (match Workspace.get_messages_raw config ~since_seq:0 ~limit:1 with
     | [ msg ] -> msg
     | rows -> Alcotest.failf "expected 1 seed message, got %d" (List.length rows))

let contents = List.map (fun (m : Masc_domain.message) -> m.content)
let seqs = List.map (fun (m : Masc_domain.message) -> m.seq)

(* Long enough for the listing of a directory to be kept. *)
let let_directory_settle () = Unix.sleepf 0.08

let empty_directory directory =
  Array.iter (fun name -> Unix.unlink (Filename.concat directory name)) (Sys.readdir directory)
;;

let test_messages_come_in_sequence_then_name_order () =
  with_test_env (fun config ->
    let template = seed_template config in
    let msgs_dir = Workspace_utils.messages_dir config in
    empty_directory msgs_dir;
    List.iter
      (fun (filename, seq, from_agent, content) ->
         ignore (write_fixture_message ~template ~msgs_dir ~filename ~seq ~from_agent ~content))
      [ "000000005_alpha_broadcast.json", 5, "alpha", "m5-a"
      ; "000000010_alpha_broadcast.json", 10, "alpha", "m10-a"
      ; "000000010_zeta_broadcast.json", 10, "zeta", "m10-z"
      ; "000000010_mid_broadcast.json", 10, "mid", "m10-m"
      ; "000000012_beta_broadcast.json", 12, "beta", "m12-b"
      ; "000000015_alpha_broadcast.json", 15, "alpha", "m15-a"
      ];
    (* Names that are no message's are passed over. *)
    List.iter
      (fun name ->
         Out_channel.with_open_bin (Filename.concat msgs_dir name) (fun ch ->
           output_string ch "{}"))
      [ "000000099_alpha_broadcast.json.tmp-atomic"
      ; "invalid name with spaces_broadcast.json"
      ; "not_a_message.json"
      ];
    let_directory_settle ();
    List.iter
      (fun (since_seq, limit, expected) ->
         Alcotest.(check (list string))
           (Printf.sprintf "newest %d after %d" limit since_seq)
           expected
           (contents (Workspace.get_messages_raw config ~since_seq ~limit)))
      [ 0, 0, []
      ; 0, 1, [ "m15-a" ]
      ; 0, 4, [ "m15-a"; "m12-b"; "m10-z"; "m10-m" ]
      ; 0, 10, [ "m15-a"; "m12-b"; "m10-z"; "m10-m"; "m10-a"; "m5-a" ]
      ; 5, 10, [ "m15-a"; "m12-b"; "m10-z"; "m10-m"; "m10-a" ]
      ; 12, 5, [ "m15-a" ]
      ; 15, 5, []
      ];
    Alcotest.(check (list string))
      "everything after 5, oldest first"
      [ "m10-a"; "m10-m"; "m10-z"; "m12-b"; "m15-a" ]
      (contents (Workspace.get_all_messages_raw config ~since_seq:5));
    Alcotest.(check (list string))
      "one agent's, newest first"
      [ "m15-a"; "m10-a"; "m5-a" ]
      (contents
         (Workspace.get_messages_matching config ~since_seq:0 ~limit:3
            ~keep:(fun m -> String.equal m.from_agent "alpha"))))

let test_a_listing_read_before_follows_a_change () =
  with_test_env (fun config ->
    let template = seed_template config in
    let msgs_dir = Workspace_utils.messages_dir config in
    empty_directory msgs_dir;
    let write seq =
      write_fixture_message ~template ~msgs_dir
        ~filename:(Printf.sprintf "%09d_claude_broadcast.json" seq)
        ~seq ~from_agent:"claude" ~content:(Printf.sprintf "msg-%d" seq)
    in
    let second = List.nth (List.map write [ 1; 2; 3 ]) 1 in
    let newest limit = seqs (Workspace.get_messages_raw config ~since_seq:0 ~limit) in
    let_directory_settle ();
    for _ = 1 to 2 do
      Alcotest.(check (list int)) "the messages there" [ 3; 2; 1 ] (newest 3)
    done;
    ignore (write 4);
    Alcotest.(check (list int)) "a new message is in the next answer" [ 4; 3 ] (newest 2);
    let_directory_settle ();
    ignore (newest 4);
    Unix.unlink second;
    Alcotest.(check (list int)) "a removed one is not" [ 4; 3; 1 ] (newest 4))

let test_what_stands_in_place_of_the_directory () =
  with_test_env (fun config ->
    let template = seed_template config in
    let msgs_dir = Workspace_utils.messages_dir config in
    let beside name = Filename.concat (Filename.dirname msgs_dir) name in
    let newest () = Workspace.get_messages_raw config ~since_seq:0 ~limit:5 in
    let_directory_settle ();
    ignore (newest ());
    empty_directory msgs_dir;
    Unix.rmdir msgs_dir;
    Alcotest.(check (list int)) "no directory holds no messages" [] (seqs (newest ()));
    Alcotest.(check (list int)) "nor any after a sequence" []
      (seqs (Workspace.get_all_messages_raw config ~since_seq:0));
    Out_channel.with_open_bin msgs_dir (fun ch -> output_string ch "not a directory");
    (match newest () with
     | exception Sys_error _ -> ()
     | (_ : Masc_domain.message list) -> Alcotest.fail "a file was read as the message directory");
    Unix.unlink msgs_dir;
    let target_dir = beside "messages-symlink-target" in
    Unix.mkdir target_dir 0o755;
    Fun.protect
      ~finally:(fun () ->
        (try Unix.unlink msgs_dir with Unix.Unix_error _ -> ());
        empty_directory target_dir;
        Unix.rmdir target_dir;
        (* with_test_env removes the directory it made. *)
        Unix.mkdir msgs_dir 0o755)
      (fun () ->
        ignore
          (write_fixture_message ~template ~msgs_dir:target_dir
             ~filename:"000000007_claude_broadcast.json" ~seq:7 ~from_agent:"claude"
             ~content:"via-symlink");
        Unix.symlink target_dir msgs_dir;
        Alcotest.(check (list int)) "a link is followed" [ 7 ] (seqs (newest ()));
        Unix.unlink msgs_dir;
        Unix.symlink (beside "does-not-exist") msgs_dir;
        Alcotest.(check (list int)) "a link to nothing holds no messages" [] (seqs (newest ()))))

let () =
  Alcotest.run "Workspace raw message regression" [
    ("messages_raw", [
      Alcotest.test_case "limit and newest-first ordering" `Quick
        test_get_messages_raw_limit_and_order;
      Alcotest.test_case "since_seq filters older history" `Quick
        test_get_messages_raw_since_seq_stops_early;
      Alcotest.test_case "large history keeps newest window" `Quick
        test_get_messages_raw_large_history_keeps_newest_window;
      Alcotest.test_case "formatted output carries a resumable sequence" `Quick
        test_formatted_messages_cursor_pages;
      Alcotest.test_case "posted messages filter before the limit in both directions" `Quick
        test_posted_messages_count_only_posts_on_each_page;
      Alcotest.test_case "identical mentions each deliver" `Quick
        test_repeated_mention_delivers_each_canonical_event;
      Alcotest.test_case "failed write suppresses fanout" `Quick
        test_failed_authoritative_write_suppresses_fanout;
      Alcotest.test_case "disk-only outbox remains a floor" `Quick test_disk_marker_is_only_a_floor_for_memory;
      Alcotest.test_case "retry agrees with outbox quarantine" `Quick test_rejected_retry_agrees_with_outbox_recovery;
      Alcotest.test_case "accepted outbox reserves its sequence" `Quick
        test_accepted_outbox_reserves_its_sequence;
      Alcotest.test_case "durable outbox defers failed message commit" `Quick
        test_durable_outbox_defers_failed_message_commit;
      Alcotest.test_case "accepted replay is repair only" `Quick test_retry_reconciles_existing_intake_only;
      Alcotest.test_case "unavailable delivery writer" `Quick test_delivery_requires_a_workspace_writer;
      Alcotest.test_case "literal outbox leaves" `Quick test_quarantine_removes_the_literal_leaf;
      Alcotest.test_case "replacement during acceptance" `Quick test_terminal_delivery_cannot_remove_a_replacement;
      Alcotest.test_case "malformed outbox quarantines before successor" `Quick
        test_malformed_outbox_is_quarantined_before_successor_delivery;
      Alcotest.test_case "startup rejects unpurged message schema" `Quick
        test_startup_schema_preflight_rejects_unpurged_message;
      Alcotest.test_case "unmentioned broadcast reaches the delivery handler" `Quick
        test_unmentioned_broadcast_reaches_the_delivery_handler;
      Alcotest.test_case "filtered read counts matches not reads" `Quick
        test_get_messages_matching_counts_matches_not_reads;
      Alcotest.test_case "filtered read bounds matches by limit" `Quick
        test_get_messages_matching_limit_bounds_matches;
      Alcotest.test_case "large directory metered yields and order" `Quick
        test_get_messages_raw_large_directory_metered_yields_and_order;
      Alcotest.test_case "sequence order, then name order" `Quick
        test_messages_come_in_sequence_then_name_order;
      Alcotest.test_case "a listing read before follows a change" `Quick
        test_a_listing_read_before_follows_a_change;
      Alcotest.test_case "a missing directory, a file and a link" `Quick
        test_what_stands_in_place_of_the_directory;
    ]);
  ]
