open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_term

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L
let t2 = Clock.Mono.of_ns 3_000_000_000L

let key ?(ctrl = false) ?(alt = false) ?(shift = false) k :
    Keymap.Input.key_event =
  { key = k; mods = { ctrl; alt; shift } }

let char_key ?ctrl ?alt ?shift s = key ?ctrl ?alt ?shift (Keymap.Input.Char s)

let sample_keeper name : Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some "core";
    company = "core";
    health = Wire_keepers_roster.Keeper_healthy;
    paused = false;
    keepalive_running = true;
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "rt-1";
    model_id = Some "claude-opus";
    current_task_id = None;
    context = Observed.unreported;
    total_turns = Observed.known ~observed_at:t0 1;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let sample_trace keeper : Wire_infra.runtime_trace_snapshot =
  {
    keeper;
    trace_id = "tr-" ^ keeper;
    turn_id = Some 1;
    health = "healthy";
    stale_reason = None;
    manifest_returned_rows = 1;
    receipt_returned_rows = 1;
    raw = `Assoc [ ("keeper", `String keeper) ];
  }

let sample_verif request_id task_id : Wire_verification.verification_request =
  {
    request_id;
    task_id;
    task_title = "Task " ^ task_id;
    submitted_by = "alpha";
    created_at_unix = Some 1_700_000_000.0;
    completion_contract = [];
    required_artifacts = Ok [];
    submitted_evidence = Wire_verification.Submitted [];
    evidence_projection_error = None;
    review_observation = None;
  }

let sample_bundle task_id verification_id :
    Wire_verification.verification_evidence_bundle =
  {
    task_id;
    verification_id;
    producer = Some "alpha";
    authority_kind = "reviewer";
    authority_actor = "verifier";
    available = true;
    unavailable_reason = None;
    items = [ Wire_verification.Verif_ev_note "ok" ];
  }

let sample_personal_keeper keeper_id : Wire_personal_keepers.personal_keeper =
  { keeper_id; engine_name = "pk-" ^ keeper_id; runtime_id = Some "rt-1" }

let sample_conv_snap ~keeper_id ~conv_id ~turns :
    Wire_personal_keepers.conversation_snapshot =
  {
    keeper_id;
    current_conversation_id = Some "conv-1";
    conversations =
      [
        {
          conversation_id = "conv-1";
          provider_account_id = "pa-1";
          started_at_ms = 1000;
          deletion = Wire_personal_keepers.Deletion_kept;
        };
        {
          conversation_id = "conv-2";
          provider_account_id = "pa-1";
          started_at_ms = 2000;
          deletion = Wire_personal_keepers.Deletion_kept;
        };
      ];
    conversation_id = Some conv_id;
    turns;
  }

let sample_attachment id : Wire_attachment.t =
  {
    id;
    attachment_id = id;
    sha256 = Some "deadbeef";
    url = "/api/v1/attachments/" ^ id;
    mime_type = "image/png";
    kind = Wire_attachment.Kind_image;
    bytes = 128;
    width = Some 16;
    height = Some 16;
    filename = Some (id ^ ".png");
    origin = Some "clipboard";
    retention = None;
  }

let is_failed = function
  | Observed.Failed _ -> true
  | Observed.Loading _ | Observed.Value _ | Observed.Absent
  | Observed.Unreported ->
      false

let is_loading = function
  | Observed.Loading _ -> true
  | Observed.Value _ | Observed.Absent | Observed.Unreported
  | Observed.Failed _ ->
      false

let strip_prefix ~prefix s =
  let plen = String.length prefix in
  Alcotest.(check bool)
    ("line starts with prefix " ^ prefix)
    true
    (String.length s >= plen && String.equal (String.sub s 0 plen) prefix);
  String.sub s plen (String.length s - plen)

(* 1. UTF-8 safety: wrap_transcript_text never slices mid-rune, duplicates
   Hangul syllables, or leaks ANSI/OSC control bytes on continuation rows. *)
let test_wrap_transcript_text_utf8_controls () =
  let inputs =
    [
      ("ANSI SGR + Hangul", "\x1b[38;5;196m가나다라마바사");
      ("ANSI OSC 8 hyperlink + Hangul", "\x1b]8;;https://example.com/path\x1b\\가나다라마바사");
      ("U+00AD soft hyphen + Hangul", "\xc2\xad가나다라마바사");
      ("U+200B ZWSP + Hangul", "\xe2\x80\x8b가나다라마바사");
      ("U+FEFF BOM + Hangul", "\xef\xbb\xbf가나다라마바사");
      ("C0 BEL + Hangul", "\x07가나다라마바사");
      ("Mixed ANSI + CJK + Hangul", "한글\x1b[31m漢字\x1b[0m가나다라마바사");
    ]
  in
  let check_case ~width ~prefix ~cont_prefix (label, raw) =
    let lines =
      Personal_keepers_store.wrap_transcript_text ~width ~prefix ~cont_prefix raw
    in
    Alcotest.(check bool) (label ^ ": non-empty") true (lines <> []);
    List.iter
      (fun line ->
        Alcotest.(check bool) (label ^ ": valid UTF-8") true
          (String.is_valid_utf_8 line))
      lines;
    let payloads =
      List.mapi
        (fun i line ->
          strip_prefix ~prefix:(if i = 0 then prefix else cont_prefix) line)
        lines
    in
    let reassembled = String.concat "" payloads in
    let expected = Grapheme.sanitize_controls raw in
    Alcotest.(check string) (label ^ ": lossless sanitized roundtrip") expected
      reassembled
  in
  List.iter (check_case ~width:12 ~prefix:"You: " ~cont_prefix:"     ") inputs;
  List.iter (check_case ~width:14 ~prefix:"Keeper (gpt-5): " ~cont_prefix:"  ")
    inputs

(* 2. Single-slot target isolation, swallowed-failure prevention, and
   Update.reserve_first_reads coverage across all affected routes. *)
let test_single_slot_target_isolation_and_reserve () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let err_404 =
    Msg.Http_error { status = 404; body = "not found"; api_error = None }
  in
  let err_500 =
    Msg.Http_error { status = 500; body = "boom"; api_error = None }
  in
  let err_403 =
    Msg.Http_error { status = 403; body = "forbidden"; api_error = None }
  in

  (* 2a. m.infra.runtime_trace: non-retryable failure on alpha does not block
     beta, and cached alpha Value does not swallow beta failure. *)
  let roster : Wire_keepers_roster.keepers_roster =
    { keepers = [ sample_keeper "alpha"; sample_keeper "beta" ]; unreadable = []; declared = [] }
  in
  let m_trace0 =
    {
      base with
      fleet =
        Fleet_roster.apply_roster ~observed_at:t0 roster base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
      keeper_context =
        base.keeper_context
        |> Keeper_context_store.set_trace_section ~keeper:"alpha"
             Keeper_context_store.Trace_runtime
        |> Keeper_context_store.set_trace_section ~keeper:"beta"
             Keeper_context_store.Trace_runtime;
      nav = { base.nav with workspace = Nav.Keepers; pane_index = 0 };
    }
  in
  let m_alpha_404, _ =
    Update.step ~now:t0 m_trace0
      (Msg.Http_reply
         {
           epoch = m_trace0.epoch;
           reply =
             Msg.Reply_keeper_runtime_trace { keeper = "alpha"; result = Error err_404 };
         })
  in
  Alcotest.(check bool) "alpha 404 marks runtime_trace Failed" true
    (is_failed m_alpha_404.infra.runtime_trace);
  Alcotest.(check bool) "alpha 404 skips auto refetch on alpha" false
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_runtime_trace { keeper = "alpha"; _ }; _ } ->
             true
         | _ -> false)
       (View_fetches.fetches_for_current_view ~force:false m_alpha_404));
  let m_beta_moved, cmds_beta =
    Update.step ~now:t1 m_alpha_404 (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check bool) "switching alpha -> beta fetches beta runtime trace" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_runtime_trace { keeper = "beta"; _ }; _ } ->
             true
         | _ -> false)
       cmds_beta);
  Alcotest.(check bool) "reserve_first_reads marks beta runtime_trace Loading" true
    (is_loading m_beta_moved.infra.runtime_trace);
  let m_alpha_ok, _ =
    Update.step ~now:t1 m_trace0
      (Msg.Http_reply
         {
           epoch = m_trace0.epoch;
           reply =
             Msg.Reply_keeper_runtime_trace
               { keeper = "alpha"; result = Ok (sample_trace "alpha") };
         })
  in
  let m_beta_with_stale_alpha =
    {
      m_alpha_ok with
      fleet = Fleet_roster.select_keeper "beta" m_alpha_ok.fleet;
    }
  in
  let m_beta_500, _ =
    Update.step ~now:t2 m_beta_with_stale_alpha
      (Msg.Http_reply
         {
           epoch = m_beta_with_stale_alpha.epoch;
           reply =
             Msg.Reply_keeper_runtime_trace { keeper = "beta"; result = Error err_500 };
         })
  in
  Alcotest.(check bool)
    "beta 500 settles to Failed instead of keeping alpha cached Value" true
    (is_failed m_beta_500.infra.runtime_trace);
  let m_beta_retry, cmds_retry =
    Update.step ~now:t2 m_beta_500 (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "[r] on failed runtime_trace emits GET" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_runtime_trace { keeper = "beta"; _ }; _ } ->
             true
         | _ -> false)
       cmds_retry);
  Alcotest.(check bool) "[r] on failed runtime_trace reserves Loading" true
    (is_loading m_beta_retry.infra.runtime_trace);

  (* 2b. m.work.verification_evidence: non-retryable 404 on verif-1 does not
     block verif-2, and cached verif-1 Value does not swallow verif-2 error. *)
  let verifs : Wire_verification.verification_snapshot =
    {
      requests =
        [ sample_verif "verif-1" "task-1"; sample_verif "verif-2" "task-2" ];
      coverage =
        {
          backlog_issue = None;
          awaiting_unresolved_total = Some 2;
          unreadable_total = Some 0;
          truncated = false;
        };
    }
  in
  let m_work0 =
    {
      base with
      work =
        { base.work with verifications = Observed.known ~observed_at:t0 verifs };
    }
  in
  let m_v1, _ = Nav_open.open_inspector m_work0 (Nav.Verification_inspector "verif-1") in
  let m_v1_404, _ =
    Update.step ~now:t0 m_v1
      (Msg.Http_reply
         {
           epoch = m_v1.epoch;
           reply =
             Msg.Reply_verification_evidence
               { verification_id = "verif-1"; result = Error err_404 };
         })
  in
  Alcotest.(check bool) "verif-1 404 marks verification_evidence Failed" true
    (is_failed m_v1_404.work.verification_evidence);
  let m_v2, cmds_v2 =
    Nav_open.open_inspector m_v1_404 (Nav.Verification_inspector "verif-2")
  in
  Alcotest.(check bool) "opening verif-2 after verif-1 404 fetches verif-2 evidence"
    true
    (List.exists
       (function
         | Cmd.Http_get
             { req = Cmd.Get_verification_evidence { verification_id = "verif-2"; _ }; _ } ->
             true
         | _ -> false)
       cmds_v2);
  let m_v1_ok =
    {
      m_v2 with
      work =
        Work_store.apply_verification_evidence ~observed_at:t0
          ~verification_id:"verif-1" (sample_bundle "task-1" "verif-1") m_v2.work;
    }
  in
  let m_v2_500, _ =
    Update.step ~now:t1 m_v1_ok
      (Msg.Http_reply
         {
           epoch = m_v1_ok.epoch;
           reply =
             Msg.Reply_verification_evidence
               { verification_id = "verif-2"; result = Error err_500 };
         })
  in
  Alcotest.(check bool)
    "verif-2 500 settles to Failed instead of keeping verif-1 Value" true
    (is_failed m_v2_500.work.verification_evidence);
  let m_v2_retry, cmds_v2_retry =
    Update.step ~now:t2 m_v2_500 (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "[r] on failed verification_evidence emits GET" true
    (List.exists
       (function
         | Cmd.Http_get
             { req = Cmd.Get_verification_evidence { verification_id = "verif-2"; _ }; _ } ->
             true
         | _ -> false)
       cmds_v2_retry);
  Alcotest.(check bool) "[r] on failed verification_evidence reserves Loading" true
    (is_loading m_v2_retry.work.verification_evidence);

  (* 2c. m.personal_keepers.conversation: 403/404 on kp-1 does not block kp-2,
     and switching conv-1 -> conv-2 then failing conv-2 settles to Failed. *)
  let m_pk0 =
    let pk =
      Personal_keepers_store.apply_keepers ~observed_at:t0
        [ sample_personal_keeper "kp-1"; sample_personal_keeper "kp-2" ]
        Personal_keepers_store.empty
    in
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers; pane_index = 0 };
      fleet = { base.fleet with fleet_mode = Nav.Fleet_personal };
      personal_keepers = pk;
    }
  in
  let m_kp1_403, _ =
    Update.step ~now:t0 m_pk0
      (Msg.Http_reply
         {
           epoch = m_pk0.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation
               { keeper_id = "kp-1"; conversation_id = None; result = Error err_403 };
         })
  in
  Alcotest.(check bool) "kp-1 403 marks conversation Failed" true
    (is_failed m_kp1_403.personal_keepers.conversation);
  let m_kp2, cmds_kp2 =
    Update.step ~now:t1 m_kp1_403 (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check bool) "selecting kp-2 after kp-1 403 fetches kp-2 conversation"
    true
    (List.exists
       (function
         | Cmd.Http_get
             {
               req =
                 Cmd.Get_auth_keeper_conversation
                   { keeper_id = "kp-2"; conversation_id = None };
               _;
             } ->
             true
         | _ -> false)
       cmds_kp2);
  Alcotest.(check bool) "reserve_first_reads marks kp-2 conversation Loading" true
    (is_loading m_kp2.personal_keepers.conversation);
  let m_kp1_ok, _ =
    Update.step ~now:t1 m_pk0
      (Msg.Http_reply
         {
           epoch = m_pk0.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation
               {
                 keeper_id = "kp-1";
                 conversation_id = None;
                 result = Ok (sample_conv_snap ~keeper_id:"kp-1" ~conv_id:"conv-1" ~turns:[]);
               };
         })
  in
  let m_kp1_p1 = { m_kp1_ok with nav = { m_kp1_ok.nav with pane_index = 1 } } in
  let m_kp1_conv2, _ = Update.step ~now:t1 m_kp1_p1 (Msg.Key_event (char_key "]")) in
  let m_kp1_conv2_500, _ =
    Update.step ~now:t2 m_kp1_conv2
      (Msg.Http_reply
         {
           epoch = m_kp1_conv2.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation
               {
                 keeper_id = "kp-1";
                 conversation_id = Some "conv-2";
                 result = Error err_500;
               };
         })
  in
  Alcotest.(check bool)
    "conv-2 500 settles to Failed instead of keeping conv-1 snapshot" true
    (is_failed m_kp1_conv2_500.personal_keepers.conversation);

  (* The conversations stay listed after one of them fails, so [ goes back. *)
  let reads_current cmds =
    List.exists
      (function
        | Cmd.Http_get
            {
              req =
                Cmd.Get_auth_keeper_conversation
                  { keeper_id = "kp-1"; conversation_id = None };
              _;
            } ->
            true
        | _ -> false)
      cmds
  in
  let listed (m : Model.t) =
    match Personal_keepers_store.listing_for_selected m.personal_keepers with
    | None -> []
    | Some { summaries; _ } ->
        List.map
          (fun (c : Wire_personal_keepers.conversation_summary) ->
            c.conversation_id)
          summaries
  in
  Alcotest.(check (list string)) "conv-2 500 keeps the conversation list"
    [ "conv-1"; "conv-2" ] (listed m_kp1_conv2_500);
  let m_back, cmds_back =
    Update.step ~now:t2 m_kp1_conv2_500 (Msg.Key_event (char_key "["))
  in
  Alcotest.(check bool) "[ after a failed read opens the current conversation"
    true (reads_current cmds_back);
  Alcotest.(check bool) "the current conversation is being read" true
    (is_loading m_back.personal_keepers.conversation);

  (* A conversation deleted elsewhere is not asked for again. *)
  let deliver_404 (m : Model.t) conversation_id =
    Update.step ~now:t2 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation
               { keeper_id = "kp-1"; conversation_id; result = Error err_404 };
         })
  in
  let m_gone, cmds_gone = deliver_404 m_kp1_conv2 (Some "conv-2") in
  Alcotest.(check bool) "conv-2 404 reads the current conversation" true
    (reads_current cmds_gone);
  Alcotest.(check (option string)) "conv-2 404 is no longer the one requested"
    None m_gone.personal_keepers.requested_conversation_id;

  (* Without a current conversation the read after a 404 would open the first
     one listed again, so none goes out until the operator asks. *)
  let without_current : Wire_personal_keepers.conversation_snapshot =
    {
      (sample_conv_snap ~keeper_id:"kp-1" ~conv_id:"conv-1" ~turns:[]) with
      current_conversation_id = None;
      conversation_id = None;
    }
  in
  let m_history, _ =
    Update.step ~now:t1 m_pk0
      (Msg.Http_reply
         {
           epoch = m_pk0.epoch;
           reply =
             Msg.Reply_auth_keeper_conversation
               {
                 keeper_id = "kp-1";
                 conversation_id = None;
                 result = Ok without_current;
               };
         })
  in
  Alcotest.(check (option string)) "history opens by itself" (Some "conv-1")
    m_history.personal_keepers.requested_conversation_id;
  let m_history_gone, cmds_history_gone = deliver_404 m_history (Some "conv-1") in
  Alcotest.(check bool) "no read repeats without a current conversation" false
    (reads_current cmds_history_gone);
  Alcotest.(check (list string)) "the list stays to choose from"
    [ "conv-1"; "conv-2" ] (listed m_history_gone);

  (* 2d. reserve_first_reads covers Kmem_journal and Kmem_health retries. *)
  let m_mem_j =
    {
      m_trace0 with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory m_trace0.fleet;
      nav = { m_trace0.nav with pane_index = 1 };
      knowledge =
        m_trace0.knowledge
        |> Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
        |> Knowledge_memory_store.set_keeper_memory_subview
             Knowledge_state.Kmem_journal
        |> Knowledge_memory_store.mark_keeper_memory_journal_failed ~at:t0
             ~active_keeper:"alpha" ~keeper:"alpha" ~reason:"500"
             ~retryable:true ~auth_denied:false;
    }
  in
  let m_mem_j_retry, cmds_j =
    Update.step ~now:t1 m_mem_j (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "[r] on failed Kmem_journal emits GET" true
    (List.exists
       (function
         | Cmd.Http_get
             { req = Cmd.Get_keeper_memory_journal { keeper = "alpha"; _ }; _ } ->
             true
         | _ -> false)
       cmds_j);
  Alcotest.(check bool) "[r] on failed Kmem_journal reserves Loading" true
    (is_loading m_mem_j_retry.knowledge.keeper_memory_journal);
  (* Leaving alpha while its journal is out: beta's answer is beta's own. *)
  let m_mem_beta, _ =
    Update.step ~now:t1
      { m_mem_j_retry with nav = { m_mem_j_retry.nav with pane_index = 0 } }
      (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check (option string)) "Down selects beta" (Some "beta")
    (Model.selected_keeper_name m_mem_beta);
  let beta_journal : Wire_keeper_memory_journal.keeper_memory_journal =
    {
      keeper = "beta";
      returned = 0;
      undecodable_lines = 0;
      entries = [];
      activity = Activity_unreported;
    }
  in
  let m_beta_journal, _ =
    Update.step ~now:t2 m_mem_beta
      (Msg.Http_reply
         {
           epoch = m_mem_beta.epoch;
           reply =
             Msg.Reply_keeper_memory_journal
               { keeper = "beta"; result = Ok beta_journal };
         })
  in
  Alcotest.(check bool) "beta's journal is read" true
    (Option.is_some
       (Knowledge_memory_store.memory_journal_for_keeper ~keeper:"beta"
          m_beta_journal.knowledge));
  Alcotest.(check bool)
    "beta's journal is fresh after leaving alpha's read in flight" false
    (Observed.is_stale m_beta_journal.knowledge.keeper_memory_journal);
  let m_mem_h =
    {
      m_trace0 with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory m_trace0.fleet;
      nav = { m_trace0.nav with pane_index = 1 };
      knowledge =
        m_trace0.knowledge
        |> Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
        |> Knowledge_memory_store.set_keeper_memory_subview
             Knowledge_state.Kmem_health
        |> Knowledge_memory_store.mark_memory_health_keeper_failed ~at:t0
             ~active_keeper:"alpha" ~keeper:"alpha" ~reason:"500"
             ~retryable:true;
    }
  in
  let m_mem_h_retry, cmds_h =
    Update.step ~now:t1 m_mem_h (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "[r] on failed Kmem_health emits GET" true
    (List.exists
       (function
         | Cmd.Http_get
             { req = Cmd.Get_keeper_memory_health { keeper = Some "alpha" }; _ } ->
             true
         | _ -> false)
       cmds_h);
  Alcotest.(check bool) "[r] on failed Kmem_health reserves Loading" true
    (is_loading m_mem_h_retry.knowledge.memory_health_keeper)

(* 3. Epoch change during Board_new_post upload clears pending_uploads,
   keeps completed files, and allows submitting the drafted post. *)
let test_board_upload_cleared_on_epoch_change () =
  let base = Model.initial ~auth_session:Rbac.worker_session ~cols:140 ~rows:40 () in
  let m0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge; pane_index = 0 };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_board base.knowledge;
    }
  in
  let m_open, _ = Nav_forms.open_inline_modal m0 Nav.Board_new_post in
  let m_title, _ = Update.step ~now:t0 m_open (Msg.Paste_text "Post Title") in
  let m_body_focus, _ =
    Update.step ~now:t0 m_title (Msg.Key_event (key Keymap.Input.Tab))
  in
  let m_body, _ = Update.step ~now:t0 m_body_focus (Msg.Paste_text "Body text") in
  (* Attach first file and complete it in current epoch. *)
  let m_up1, cmds_up1 =
    Update.step ~now:t0 m_body (Msg.Key_event (char_key ~ctrl:true "v"))
  in
  let upload_id_1 =
    match cmds_up1 with
    | [ Cmd.Paste_clipboard_image { target = Cmd.Upload_for_board { upload_id }; _ } ] ->
        upload_id
    | _ -> Alcotest.fail "expected first Paste_clipboard_image for board"
  in
  let att1 = sample_attachment "att-1" in
  let m_done1, _ =
    Update.step ~now:t0 m_up1
      (Msg.Attachment_uploaded
         {
           epoch = m_up1.epoch;
           target = Cmd.Upload_for_board { upload_id = upload_id_1 };
           filename = Some "att-1.png";
           result = Ok att1;
         })
  in
  (* Start second upload that stays pending across an epoch change. *)
  let m_up2, cmds_up2 =
    Update.step ~now:t1 m_done1 (Msg.Key_event (char_key ~ctrl:true "v"))
  in
  let upload_id_2 =
    match cmds_up2 with
    | [ Cmd.Paste_clipboard_image { target = Cmd.Upload_for_board { upload_id }; _ } ] ->
        upload_id
    | _ -> Alcotest.fail "expected second Paste_clipboard_image for board"
  in
  let old_epoch = m_up2.epoch in
  let m_reconnected, _ =
    Update.step ~now:t1 m_up2 (Msg.Server_start_result (Ok ()))
  in
  Alcotest.(check bool) "epoch advanced" true
    (not (Epoch.equal old_epoch m_reconnected.epoch));
  Alcotest.(check bool) "interrupted board upload warns via toast" true
    (Option.is_some m_reconnected.toast);
  (match m_reconnected.inline_modal with
  | Some { board_draft = Model.Workspace_post files; _ } ->
      Alcotest.(check int) "pending_uploads cleared on epoch change" 0
        (List.length files.pending_uploads);
      Alcotest.(check (list string)) "completed attachments preserved"
        [ "att-1" ]
        (List.map (fun (a : Wire_attachment.t) -> a.attachment_id) files.files)
  | _ -> Alcotest.fail "expected Board_new_post Workspace_post to remain open");
  (* Restore session after reconnect handshake and deliver late old-epoch reply. *)
  let m_authed = { m_reconnected with auth_session = Rbac.worker_session } in
  let m_late, _ =
    Update.step ~now:t2 m_authed
      (Msg.Attachment_uploaded
         {
           epoch = old_epoch;
           target = Cmd.Upload_for_board { upload_id = upload_id_2 };
           filename = Some "att-2.png";
           result = Ok (sample_attachment "att-2");
         })
  in
  (* Submitting now emits Post_board_create instead of blocking forever. *)
  let _, submit_cmds =
    Update.step ~now:t2 m_late (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Board_new_post submits cleanly after epoch change" true
    (List.exists
       (function
         | Cmd.Http_post
             { req = Cmd.Post_board_create { attachment_ids = [ "att-1" ]; _ }; _ } ->
             true
         | _ -> false)
       submit_cmds)

(* 4. Personal Keepers narrow-terminal (< 88 cols) stacked transcript scroll
   uses stacked bot_r height, ephemeral turns scroll, and keeper_list_window
   keeps every selected index in view. *)
let test_personal_keepers_narrow_scroll_and_keeper_window () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 () in
  let turns =
    List.init 10 (fun i ->
      {
        Wire_personal_keepers.message = Printf.sprintf "Question %d" i;
        asked_at_ms = 1000 + i;
        outcome =
          Wire_personal_keepers.Turn_answered
            {
              text = Printf.sprintf "Answer line %d with enough detail" i;
              model = "gpt-5";
              answered_at_ms = 1050 + i;
            };
      })
  in
  let pk =
    Personal_keepers_store.apply_keepers ~observed_at:t0
      [ sample_personal_keeper "kp-1" ]
      Personal_keepers_store.empty
    |> Personal_keepers_store.apply_conversation ~observed_at:t0
         ~keeper_id:"kp-1"
         (sample_conv_snap ~keeper_id:"kp-1" ~conv_id:"conv-1" ~turns)
  in
  let m0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers; pane_index = 0 };
      fleet = { base.fleet with fleet_mode = Nav.Fleet_personal };
      personal_keepers = pk;
    }
  in
  let body_r = Pane_layout.body_rect m0 in
  let top_r, bot_r =
    Pane_layout.personal_keepers_panes ~bp:m0.breakpoint body_r
  in
  Alcotest.(check bool) "cols=80 stacks Personal Keepers vertically" true
    (top_r.h > 0 && bot_r.h > 0 && bot_r.h < body_r.h);
  let stacked_max =
    Personal_keepers_store.max_transcript_scroll ~lang:m0.lang ~pane_w:bot_r.w
      ~pane_h:bot_r.h
      m0.personal_keepers
  in
  let full_body_max =
    Personal_keepers_store.max_transcript_scroll ~lang:m0.lang ~pane_w:body_r.w
      ~pane_h:body_r.h
      m0.personal_keepers
  in
  Alcotest.(check bool)
    "stacked pane has strictly larger max_scroll than full body height" true
    (stacked_max > full_body_max);
  let m_scrolled =
    List.fold_left
      (fun acc _ -> fst (Update.step ~now:t0 acc (Msg.Key_event (key Keymap.Input.Page_down))))
      m0 (List.init 10 Fun.id)
  in
  Alcotest.(check int)
    "Page_down reaches full stacked transcript tail on 80x24" stacked_max
    m_scrolled.personal_keepers.transcript_scroll;

  (* Ephemeral-only transcript (snap = None) also scrolls cleanly. *)
  let eph_answer i : Wire_personal_keepers.turn_answer =
    {
      keeper_id = "kp-1";
      runtime_id = "rt-1";
      model = "gpt-5";
      text = Printf.sprintf "Ephemeral reply %d" i;
      recording = Wire_personal_keepers.Turn_ephemeral;
    }
  in
  let pk_eph =
    List.fold_left
      (fun acc i ->
        Personal_keepers_store.finish_turn_ok ~keeper_id:"kp-1"
          ~message:(Printf.sprintf "Prompt %d" i) (eph_answer i) acc)
      (Personal_keepers_store.apply_keepers ~observed_at:t0
         [ sample_personal_keeper "kp-1" ]
         Personal_keepers_store.empty)
      (List.init 6 Fun.id)
  in
  let m_eph = { m0 with personal_keepers = pk_eph } in
  let m_eph_down, _ =
    Update.step ~now:t0 m_eph (Msg.Key_event (key Keymap.Input.Page_down))
  in
  Alcotest.(check bool) "ephemeral turns scroll when snap_opt = None" true
    (m_eph_down.personal_keepers.transcript_scroll > 0);

  (* Keeper list viewport window keeps every selected index visible. *)
  for selected = 0 to 9 do
    let start, visible =
      Personal_keepers_store.keeper_list_window ~total:10 ~avail:4 ~selected
    in
    Alcotest.(check bool)
      (Printf.sprintf "keeper_list_window keeps selected=%d visible" selected)
      true
      (visible > 0 && visible <= 4 && start <= selected
       && selected < start + visible)
  done;
  let visible_at avail =
    snd (Personal_keepers_store.keeper_list_window ~total:10 ~avail ~selected:0)
  in
  for avail = 1 to 12 do
    Alcotest.(check bool)
      (Printf.sprintf "%d rows show no fewer Keepers than %d" (avail + 1) avail)
      true
      (visible_at (avail + 1) >= visible_at avail)
  done

let press k m = fst (Update.step ~now:t0 m (Msg.Key_event (key k)))

let facts_tree_model categories =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:100 ~rows:24 () in
  let empty_events : Wire_keeper_memory.memory_fact_events =
    {
      search_turns = [];
      retrieval = Wire_keeper_memory.Never_retrieved;
      retracted_count = 0;
      revised_from = [];
    }
  in
  let mk_facts (cat, prefix, count) =
    List.init count (fun i ->
      {
        Wire_keeper_memory.memory_id = Printf.sprintf "%s-%d" prefix i;
        claim = Printf.sprintf "%s claim %d" prefix i;
        category = cat;
        origin = Wire_keeper_memory.Origin_authored;
        basis = Wire_keeper_memory.Basis_observed;
        first_seen_unix = 100.0;
        last_seen_unix = 100.0;
        merged_from = [];
        events = empty_events;
      })
  in
  let facts : Wire_keeper_memory.keeper_memory_facts =
    {
      keeper = "alpha";
      ordinary =
        Wire_keeper_memory.Memory_store_present
          {
            revision = 4;
            snapshot_sha256 = "sha-4";
            updated_at_unix = 100.0;
            facts = List.concat_map mk_facts categories;
            support_invalidations = [];
          };
      source_bound = Wire_keeper_memory.Memory_store_absent;
      search_history = None;
      events_unreadable_lines = 0;
      events_read_error = None;
    }
  in
  let roster : Wire_keepers_roster.keepers_roster =
    { keepers = [ sample_keeper "alpha" ]; unreadable = []; declared = [] }
  in
  let model =
    {
      base with
      fleet =
        Fleet_roster.apply_roster ~observed_at:t0 roster base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav = { base.nav with workspace = Nav.Keepers; zoomed = true; pane_index = 0 };
      knowledge =
        base.knowledge
        |> Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
        |> Knowledge_memory_store.set_keeper_memory_subview
             Knowledge_state.Kmem_facts_tree
        |> Knowledge_memory_store.apply_keeper_memory_facts ~observed_at:t0
             ~keeper:"alpha" facts;
    }
  in
  let cw, ch = Chat_transcript.keeper_content_rect_size ~embedded:false ~model in
  let body_h = max 1 (ch - if ch >= 4 then 1 else 0) in
  let inner_w = max 1 (cw - (2 * Pane_layout.card_pad_x model ~width:cw)) in
  let lines (m : Model.t) =
    Memory_detail_lines.keeper_memory_subview_lines ~width:inner_w ~name:"alpha"
      m.knowledge
  in
  (model, facts, body_h, lines)

(* 5. Keepers -> Memory -> Facts Tree: Up/Down reach every category with its
   row inside the viewport, PageDown scrolls without jumping 10 categories,
   Home returns to top, and Enter/Space toggles the visible one. *)
let test_facts_tree_cursor_scroll_sync () =
  let m0, facts, body_h, lines_of =
    facts_tree_model
      [
        (Wire_keeper_memory.Cat_fact, "fact", 12);
        (Wire_keeper_memory.Cat_goal, "goal", 12);
        (Wire_keeper_memory.Cat_blocker, "blocker", 12);
        (Wire_keeper_memory.Cat_lesson, "lesson", 12);
      ]
  in
  let selected_line_of (m : Model.t) =
    let lines = lines_of m in
    match
      List.find_index
        (fun (ln : Detail_text.styled_line) ->
          match ln.tone with
          | Detail_text.Line_selected -> true
          | Detail_text.Line_plain | Detail_text.Line_section | Detail_text.Line_ok
          | Detail_text.Line_warn | Detail_text.Line_error | Detail_text.Line_accent ->
              false)
        lines
    with
    | Some idx -> idx
    | None -> Alcotest.fail "expected selected category line in Facts Tree"
  in
  let rec down_to index presses (m : Model.t) =
    if Int.equal m.knowledge.facts_selected_index index then m
    else if presses = 0 then
      Alcotest.fail (Printf.sprintf "Down never reached category %d" index)
    else down_to index (presses - 1) (press Keymap.Input.Down m)
  in
  let rows = List.length (lines_of m0) in
  let m2 = down_to 2 rows m0 in
  let line2 = selected_line_of m2 in
  let scroll2 = m2.nav.keeper_detail_scroll_offset in
  Alcotest.(check bool)
    "selected category line is inside the viewport when Down selects it" true
    (scroll2 <= line2 && line2 < scroll2 + body_h);
  let m_pg, _ = Update.step ~now:t0 m2 (Msg.Key_event (key Keymap.Input.Page_down)) in
  Alcotest.(check int) "Page_down scrolls without jumping facts_selected_index" 2
    m_pg.knowledge.facts_selected_index;
  Alcotest.(check bool) "Page_down advances viewport scroll" true
    (m_pg.nav.keeper_detail_scroll_offset > scroll2);
  let m_home, _ = Update.step ~now:t0 m_pg (Msg.Key_event (key Keymap.Input.Home)) in
  Alcotest.(check int) "Home resets facts_selected_index to 0" 0
    m_home.knowledge.facts_selected_index;
  Alcotest.(check int) "Home resets scroll to 0" 0
    m_home.nav.keeper_detail_scroll_offset;
  let m_cat1 = down_to 1 rows m_home in
  let m_folded, _ = Update.step ~now:t0 m_cat1 (Msg.Key_event (key Keymap.Input.Enter)) in
  let cats = Memory_diagram_open.keeper_facts_categories facts in
  let cat1_name = fst (List.nth cats 1) in
  Alcotest.(check bool) "Enter toggles the visible selected category" true
    (Knowledge_state.String_set.mem cat1_name
       m_folded.knowledge.collapsed_fact_categories)

(* 6. A category longer than the pane is read row by row with Down and with the
   wheel, and End shows the last row. *)
let test_facts_tree_reads_a_long_category () =
  let m0, _, body_h, lines_of =
    facts_tree_model [ (Wire_keeper_memory.Cat_fact, "fact", 40) ]
  in
  let offset (m : Model.t) = m.nav.keeper_detail_scroll_offset in
  let max_scroll = List.length (lines_of m0) - body_h in
  Alcotest.(check bool) "the category is longer than the pane" true
    (max_scroll > 10);
  let times n f m = List.fold_left (fun m _ -> f m) m (List.init n Fun.id) in
  Alcotest.(check int) "Down reads on row by row" 5
    (offset (times 5 (press Keymap.Input.Down) m0));
  Alcotest.(check int) "End shows the last row" max_scroll
    (offset (press Keymap.Input.End m0));
  let body = Pane_layout.body_rect m0 in
  let wheel dir m =
    fst
      (Update.step ~now:t0 m
         (Msg.Mouse_event
            (Input_decoder.Wheel
               { dir; col = body.x + (body.w / 2); row = body.y + (body.h / 2) })))
  in
  let m_wheel = times 3 (wheel Input_decoder.Wheel_down) m0 in
  Alcotest.(check int) "the wheel reads on row by row" 3 (offset m_wheel);
  Alcotest.(check int) "the wheel goes back" 2
    (offset (wheel Input_decoder.Wheel_up m_wheel));
  (* Two short categories are both in view: the arrow selects, the wheel only
     moves the view. *)
  let m_two, _, _, _ =
    facts_tree_model
      [
        (Wire_keeper_memory.Cat_blocker, "blocker", 2);
        (Wire_keeper_memory.Cat_fact, "fact", 40);
      ]
  in
  Alcotest.(check int) "Down selects a category in view" 1
    (press Keymap.Input.Down m_two).knowledge.facts_selected_index;
  let m_two_wheel = wheel Input_decoder.Wheel_down m_two in
  Alcotest.(check int) "the wheel leaves the selection" 0
    m_two_wheel.knowledge.facts_selected_index;
  Alcotest.(check int) "the wheel moves the view" 1 (offset m_two_wheel)

let () =
  Alcotest.run "tui_ux_round2"
    [
      ( "round2_fixes"
      , [
          Alcotest.test_case "UTF-8 safe personal keeper transcript wrap" `Quick
            test_wrap_transcript_text_utf8_controls;
          Alcotest.test_case
            "Single-slot target isolation, failure preservation, and reserve_first_reads"
            `Quick test_single_slot_target_isolation_and_reserve;
          Alcotest.test_case
            "Epoch change clears pending board attachment uploads without locking modal"
            `Quick test_board_upload_cleared_on_epoch_change;
          Alcotest.test_case
            "Personal Keepers narrow-terminal scroll, ephemeral scroll, and keeper window"
            `Quick test_personal_keepers_narrow_scroll_and_keeper_window;
          Alcotest.test_case
            "Facts Tree selection cursor stays synchronized with viewport scroll"
            `Quick test_facts_tree_cursor_scroll_sync;
          Alcotest.test_case
            "Facts Tree reads a category longer than the pane with Down, End and the wheel"
            `Quick test_facts_tree_reads_a_long_category;
        ] );
    ]
