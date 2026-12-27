open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* 3. Compact composer auto-fold, draft preservation & transmission lifecycle *)
let test_compact_composer_and_drafts () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:90 ~rows:28 () in
  Alcotest.(check bool) "90x28 is Compact" true
    (Model.equal_breakpoint m0.breakpoint Model.Compact);
  Alcotest.(check bool) "Compact idle+empty folds" true
    (Model.equal_composer_mode (Model.composer_mode m0) Model.Auto_folded_pill);
  (* Focus composer -> expands *)
  let m1, _ = Update.execute_action ~now:t0 m0 Keymap.Focus_composer in
  Alcotest.(check bool) "focused composer expands" true
    (Model.equal_composer_mode (Model.composer_mode m1) Model.Expanded_multiline);
  (* Type draft then unfocus -> stays visible (Collapsed_bar) *)
  let m2 = { m1 with drafts = Drafts.set_active_keeper "alpha" m1.drafts } in
  let m3, _ = Update.step ~now:t0 m2 (Msg.Key_event (char_key "h")) in
  let m4, _ = Update.step ~now:t0 m3 (Msg.Key_event (char_key "i")) in
  let m5, _ = Update.execute_action ~now:t0 m4 Keymap.Pop_back_or_close in
  Alcotest.(check bool) "non-empty unfocused draft stays visible at 90x28" true
    (Model.equal_composer_mode (Model.composer_mode m5) Model.Collapsed_bar);
  (* Draft survives switching Pulse -> Work -> Keepers *)
  let m6, _ = Update.execute_action ~now:t0 m5 (Keymap.Switch_workspace Nav.Work) in
  let m7, _ =
    Update.execute_action ~now:t0 m6 (Keymap.Switch_workspace Nav.Keepers)
  in
  Alcotest.(check string) "draft survived Pulse -> Work -> Keepers" "hi"
    (Drafts.draft_for ~keeper:"alpha" m7.drafts).text;
  (* Clear draft -> folds again on Keepers fleet list *)
  let m8 = { m7 with drafts = Drafts.clear_current_draft_all m7.drafts } in
  Alcotest.(check bool) "cleared draft folds on Keepers roster" true
    (Model.equal_composer_mode (Model.composer_mode m8) Model.Auto_folded_pill);
  (* Active voice keeps composer visible *)
  let m9, _ = Update.step ~now:t0 m8 (Msg.Voice_event Msg.Voice_started) in
  Alcotest.(check bool) "active voice stays visible at 90x28" true
    (Model.equal_composer_mode (Model.composer_mode m9) Model.Expanded_multiline);
  let m10 = { m9 with drafts = Drafts.voice_cancel m9.drafts } in
  Alcotest.(check bool) "voice off folds again" true
    (Model.equal_composer_mode (Model.composer_mode m10) Model.Auto_folded_pill);
  (* Entering Keepers > Chat keeps composer visible even when idle+empty *)
  let m11, _ =
    Update.execute_slash ~now:t0 m10 (Slash.Keeper (Some "alpha"))
  in
  Alcotest.(check bool) "Keepers > Chat stays visible at 90x28" true
    (Model.equal_composer_mode (Model.composer_mode m11) Model.Collapsed_bar);
  (* Micro viewport protects hidden draft from typing & paste *)
  let m12 = { m11 with drafts = Drafts.insert_text "keep" m11.drafts } in
  let m13, _ = Update.step ~now:t0 m12 (Msg.Resize { cols = 30; rows = 10 }) in
  let m14, _ = Update.step ~now:t0 m13 (Msg.Key_event (char_key "x")) in
  let m15, _ = Update.step ~now:t0 m14 (Msg.Paste_text "pasted") in
  Alcotest.(check string) "micro viewport preserves draft untouched" "keep"
    (Drafts.draft_for ~keeper:"alpha" m15.drafts).text;
  (* Typing before any keeper selected cannot POST to synthetic _default *)
  let m_nokeep = Model.initial ~auth_session:Rbac.admin_session () in
  let m_nokeep = { m_nokeep with drafts = Drafts.insert_text "early" m_nokeep.drafts } in
  let m_nokeep2, cmds_nokeep =
    Update.execute_action ~now:t0 m_nokeep Keymap.Submit_followup
  in
  Alcotest.(check int) "no-keeper submit emits 0 cmds" 0
    (List.length cmds_nokeep);
  Alcotest.(check string) "draft preserved when no keeper selected" "early"
    (Drafts.current_draft m_nokeep2.drafts).text;
  (* Once roster loads, early draft migrates seamlessly to active keeper *)
  let m_migrated, _ =
    Update.step ~now:t0 m_nokeep2
      (Msg.Http_reply
         {
           epoch = m_nokeep2.epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "alpha" ]));
         })
  in
  Alcotest.(check string) "early draft migrated to alpha" "early"
    (Drafts.draft_for ~keeper:"alpha" m_migrated.drafts).text;
  (* Honest pending transmission lifecycle: Sending -> Pending_processing -> Confirming -> Delivered *)
  let m16, _ = Update.step ~now:t0 m15 (Msg.Resize { cols = 90; rows = 28 }) in
  let m17, cmds17 = Update.execute_action ~now:t0 m16 Keymap.Submit_followup in
  Alcotest.(check int) "chat stream command emitted" 1 (List.length cmds17);
  let tx_id =
    match Drafts.active_tx_for_keeper ~keeper:"alpha" m17.drafts with
    | Some tx ->
        Alcotest.(check bool) "tx starts in Sending" true
          (Drafts.equal_tx_state tx.state Drafts.Sending);
        tx.request_id
    | None -> Alcotest.fail "missing active tx"
  in
  let m18, _ =
    Update.step ~now:t1 m17
      (Msg.Chat_stream_chunk
         {
           epoch = m17.epoch;
           keeper = "alpha";
           request_id = tx_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_accepted
               {
                 operation_id = "op-1";
                 queued_count = 0;
                 state = Keeper_chat_operation.State_name.Running;
                 interactive_outcome = None;
                 control_token = None;
               };
         })
  in
  let st_after_accept =
    match Drafts.active_tx_for_keeper ~keeper:"alpha" m18.drafts with
    | Some tx -> tx.state
    | None -> Alcotest.fail "missing tx after accept"
  in
  Alcotest.(check bool) "accepted transitions to Pending_processing" true
    (Drafts.equal_tx_state st_after_accept Drafts.Pending_processing);
  let m19, _ =
    Update.step ~now:t1 m18
      (Msg.Chat_stream_chunk
         {
           epoch = m18.epoch;
           keeper = "alpha";
           request_id = tx_id;
           is_btw = false;
           position = None;
           chunk =
             Wire_chat_stream.Chunk_turn_done
               {
                 operation_id = Some "op-1";
                 turn_ref = Some "t-1";
                 reply = Some "ok";
               };
         })
  in
  let st_after_done =
    match Drafts.active_tx_for_keeper ~keeper:"alpha" m19.drafts with
    | Some tx -> tx.state
    | None -> Alcotest.fail "missing tx after turn done"
  in
  Alcotest.(check bool) "turn done transitions to Confirming_delivery" true
    (Drafts.equal_tx_state st_after_done Drafts.Confirming_delivery);
  let m20, _ =
    Update.step ~now:t2 m19
      (Msg.Http_reply
         {
           epoch = m19.epoch;
           reply =
             Msg.Reply_chat_history
               {
                 keeper = "alpha";
                 result =
                   Ok
                     {
                       messages =
                         [
                           {
                             id = "m-1";
                             role = Wire_chat_history.Role_user;
                             content = "keep";
                             ts_unix = 100.0;
                             turn_ref = None;
                             model_used = None;
                             tool_call_id = None;
                             tool_call_name = None;
                             execution_id = None;
                             provenance = None;
                             failure_kind = None;
                             thinking = None;
                             retained_images = [];
                             tool_meta = None;
                             trace_tools = [];
                           };
                         ];
                       has_more = false;
                       next_cursor = None;
                     };
               };
         })
  in
  Alcotest.(check bool) "an unrelated row with the same body leaves the request unconfirmed" true
    (Drafts.has_active_tx_for ~keeper:"alpha" m20.drafts)

let test_nav_fix5_keeper_chat_scroll_direction_and_home_bound () =
  let msgs =
    List.init 40 (fun i : Wire_chat_history.chat_message ->
        {
          id = Printf.sprintf "m-%d" i;
          role =
            (if i mod 2 = 0 then Wire_chat_history.Role_user
             else Wire_chat_history.Role_assistant);
          content = Printf.sprintf "Message line %d with enough detail" i;
          ts_unix = 1_700_000_000.0 +. float_of_int i;
          turn_ref = None;
          model_used = None;
          tool_call_id = None;
          tool_call_name = None;
          execution_id = None;
          provenance = None;
          failure_kind = None;
          thinking = None;
          retained_images = [];
          tool_meta = None;
          trace_tools = [];
        })
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:30 () in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha-1" ]
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha-1"
         { messages = msgs; has_more = false; next_cursor = None }
  in
  let m_chat =
    {
      m0 with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat fleet;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  Alcotest.(check int) "chat scroll starts at bottom (0)" 0
    m_chat.fleet.chat_scroll_offset;
  let m_up, _ =
    Update.step ~now:t0 m_chat (Msg.Key_event (key Keymap.Input.Up))
  in
  Alcotest.(check int) "Up scrolls UP to older messages (+1)" 1
    m_up.fleet.chat_scroll_offset;
  let m_pgup, _ =
    Update.step ~now:t0 m_up (Msg.Key_event (key Keymap.Input.Page_up))
  in
  Alcotest.(check int) "Page_up scrolls UP by +10" 11
    m_pgup.fleet.chat_scroll_offset;
  let m_wup, _ =
    Update.step ~now:t0 m_pgup
      (Msg.Mouse_event
         (Keymap.Input.Wheel { dir = Keymap.Input.Wheel_up; col = 10; row = 10 }))
  in
  Alcotest.(check int) "Wheel_up scrolls UP (+1)" 12
    m_wup.fleet.chat_scroll_offset;
  let m_dn, _ =
    Update.step ~now:t0 m_wup (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Down scrolls DOWN toward latest (-1)" 11
    m_dn.fleet.chat_scroll_offset;
  let m_wdn, _ =
    Update.step ~now:t0 m_dn
      (Msg.Mouse_event
         (Keymap.Input.Wheel
            { dir = Keymap.Input.Wheel_down; col = 10; row = 10 }))
  in
  Alcotest.(check int) "Wheel_down scrolls DOWN (-1)" 10
    m_wdn.fleet.chat_scroll_offset;
  let m_end, _ =
    Update.step ~now:t0 m_wdn (Msg.Key_event (key Keymap.Input.End))
  in
  Alcotest.(check int) "End jumps straight to bottom (0)" 0
    m_end.fleet.chat_scroll_offset;
  let m_home, _ =
    Update.step ~now:t0 m_end (Msg.Key_event (key Keymap.Input.Home))
  in
  let bound = Chat_transcript.max_scroll_for_model ~model:m_chat ~keeper:"alpha-1" in
  Alcotest.(check bool) "Home bound is tight (>0 and <1000)" true
    (bound > 0 && bound < 1000);
  Alcotest.(check int) "Home clamps to tight upper bound (no 100000 overshoot)"
    bound m_home.fleet.chat_scroll_offset;
  let m_home_dn, _ =
    Update.step ~now:t1 m_home (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Single Down right after Home decrements immediately"
    (bound - 1) m_home_dn.fleet.chat_scroll_offset

let test_p1_chat_transcript_ssot_exact_bounds () =
  let mk_msg ~id ~role ~content ?tool_call_name ?provenance ts : Wire_chat_history.chat_message =
    {
      id;
      role;
      content;
      ts_unix = ts;
      turn_ref = None;
      model_used = None;
      tool_call_id = None;
      tool_call_name;
      execution_id = None;
      provenance;
      failure_kind = None;
      thinking = None;
      retained_images = [];
      tool_meta = None;
      trace_tools = [];
    }
  in
  let json_1line =
    "{\"k1\":1,\"k2\":2,\"k3\":3,\"k4\":4,\"k5\":5,\"k6\":6,\"k7\":7,\"k8\":8,\"k9\":9,\"k10\":10,\"k11\":11,\"k12\":12,\"k13\":13,\"k14\":14}"
  in
  let md_msgs =
    [
      mk_msg ~id:"m-1" ~role:Wire_chat_history.Role_user
        ~content:"TOP_MARKER_001 Please inspect board:p-1234567890 and https://example.invalid/very/long/path/for/word/wrapping/check"
        1_700_000_001.0;
      mk_msg ~id:"m-2" ~role:Wire_chat_history.Role_assistant
        ~content:"# Release Audit\n\n- First bullet with enough words to wrap across multiple narrow lines at eighty columns\n- Second bullet with `inline_code` and **bold text** for markdown expansion\n- Third bullet closing the check"
        1_700_000_002.0;
      mk_msg ~id:"m-3" ~role:Wire_chat_history.Role_tool ~tool_call_name:"inspect_json"
        ~content:json_1line 1_700_000_003.0;
    ]
    @ List.init 10 (fun i ->
          mk_msg
            ~id:(Printf.sprintf "m-tail-%d" i)
            ~role:
              (if i mod 2 = 0 then Wire_chat_history.Role_user
               else Wire_chat_history.Role_assistant)
            ~content:
              (Printf.sprintf
                 "Follow-up turn %d with long descriptive prose that definitely wraps when the viewport is narrow eighty columns wide."
                 i)
            (1_700_000_010.0 +. float_of_int i))
    @ [
        mk_msg ~id:"m-last" ~role:Wire_chat_history.Role_assistant ?provenance:(operation_provenance "op-dup" Terminal_result)
          ~content:"Final persisted assistant reply." 1_700_000_099.0;
      ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 () in
  let base_fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha-1" ]
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha-1"
         { messages = md_msgs; has_more = false; next_cursor = None }
  in
  let make_chat_model fleet drafts =
    {
      m0 with
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat fleet;
      drafts;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  (* (a) Compact vs Tools_results (12+1 JSON rows) vs Tools_full (15 JSON rows) *)
  let m_compact = make_chat_model base_fleet m0.drafts in
  let g_compact = Chat_transcript.chat_viewport_geometry ~model:m_compact in
  let rows_compact =
    Chat_transcript.count_transcript_rows ~model:m_compact ~keeper:"alpha-1"
      ~width:g_compact.prose_w
  in
  let m_results =
    make_chat_model
      (Fleet_transcript_view.set_tools_mode Slash.Tools_results base_fleet)
      m0.drafts
  in
  let rows_results =
    Chat_transcript.count_transcript_rows ~model:m_results ~keeper:"alpha-1"
      ~width:g_compact.prose_w
  in
  Alcotest.(check int)
    "Tools_results expands 1-line JSON via Json_tree.flatten (+12 shown +1 hidden = +13)"
    (rows_compact + 13) rows_results;
  let m_full =
    make_chat_model
      (Fleet_transcript_view.set_tools_mode Slash.Tools_full base_fleet)
      m0.drafts
  in
  let rows_full =
    Chat_transcript.count_transcript_rows ~model:m_full ~keeper:"alpha-1"
      ~width:g_compact.prose_w
  in
  Alcotest.(check int)
    "Tools_full expands all 15 Json_tree lines (+15)" (rows_compact + 15)
    rows_full;

  (* (a2) Delegate summary (incl. status_many + secret scrubbing) + persisted thinking row counts *)
  let del_json =
    {|{"target":{"kind":"keeper","name":"@worker-alpha"},"prompt":"Verify diff","artifacts":["a","b"]}|}
  in
  (match
     Chat_tool_groups.extract_delegate_summary ~tool_name:"masc_keeper_delegate"
       ~raw_json:del_json
   with
  | Some d ->
      Alcotest.(check (option string))
        "delegate target strips leading @" (Some "worker-alpha") d.target_keeper;
      Alcotest.(check (list string))
        "delegate targets" [ "worker-alpha" ] d.target_keepers;
      Alcotest.(check (option string))
        "delegate prompt" (Some "Verify diff") d.prompt_preview;
      Alcotest.(check int) "delegate artifacts" 2 d.artifact_count
  | None -> Alcotest.fail "expected delegate summary");
  let status_many_json =
    {|{"operations":[{"target":{"kind":"keeper","name":"worker-a"},"operation_id":"op-1"},{"target":{"kind":"keeper","name":"worker-b"},"operation_id":"op-2"}]}|}
  in
  (match
     Chat_tool_groups.extract_delegate_summary
       ~tool_name:"masc_keeper_delegate_status_many" ~raw_json:status_many_json
   with
  | Some d ->
      Alcotest.(check (list string))
        "status_many targets" [ "worker-a"; "worker-b" ] d.target_keepers;
      Alcotest.(check int) "status_many operation_count" 2 d.operation_count;
      Alcotest.(check (option string))
        "status_many first op_id" (Some "op-1") d.operation_id
  | None -> Alcotest.fail "expected status_many delegate summary");
  let secret_del_json =
    {|{"target":"Bearer\tsecret_tok_999","operation_id":"sk-ant-api03-secret_op_111","prompt":"Bearer\njwt_leak_222 and api_key:\nplain_api_secret_333"}|}
  in
  (match
     Chat_tool_groups.extract_delegate_summary ~tool_name:"masc_keeper_delegate"
       ~raw_json:secret_del_json
   with
  | Some d ->
      let has_sub haystack needle =
        let hlen = String.length haystack and nlen = String.length needle in
        let rec scan i =
          if i + nlen > hlen then false
          else if String.equal (String.sub haystack i nlen) needle then true
          else scan (i + 1)
        in
        nlen = 0 || scan 0
      in
      let check_clean field_name = function
        | None -> ()
        | Some s ->
            Alcotest.(check bool)
              (field_name ^ " scrubs secrets")
              false
              (has_sub s "secret_tok_999"
               || has_sub s "secret_op_111"
               || has_sub s "jwt_leak_222"
               || has_sub s "plain_api_secret_333")
      in
      check_clean "target_keeper" d.target_keeper;
      check_clean "operation_id" d.operation_id;
      check_clean "prompt_preview" d.prompt_preview
  | None -> Alcotest.fail "expected secret delegate summary");
  (* Direct scrub_secrets_in_text edge cases: single line-break/tab evasions
     must redact, while blank-line paragraph breaks, trailing newlines, and
     empty/punctuation delimiters must not corrupt following prose. *)
  List.iter
    (fun (label, input, expected) ->
      Alcotest.(check string) label expected
        (Chat_secrets.scrub_secrets_in_text input))
    [
      ("scrub Bearer+tab", "Bearer\tsecret_tok_999", "Bearer [redacted]");
      ("scrub Bearer+LF", "Bearer\njwt_leak_222", "Bearer [redacted]");
      ("scrub Bearer+CRLF+spaces", "Bearer\r\n  jwt_leak_crlf", "Bearer [redacted]");
      ("scrub api_key:+LF", "api_key:\nplain_api_secret_333", "api_key:\n[redacted]");
      ( "scrub api_key:+CRLF+spaces"
      , "api_key:\r\n  plain_api_secret_crlf"
      , "api_key:\r\n  [redacted]" );
      ( "scrub the pair under a name that only JSON knows"
      , "accessToken =\npassword = fake1"
      , "accessToken =\npassword = [redacted]" );
      ( "scrub Authorization Bearer+LF+indent"
      , "Authorization: Bearer\n  hdr_secret_444"
      , "Authorization: Bearer [redacted]" );
      ("preserve bearer+blank-line prose", "bearer\n\nhello", "bearer\n\nhello");
      ("preserve bearer+CRLF blank-line prose", "bearer\r\n\r\nhello", "bearer\r\n\r\nhello");
      ("preserve bearer+spaced blank-line prose", "bearer\n  \nhello", "bearer\n  \nhello");
      ("preserve token:+blank-line prose", "token:\n\nparagraph text", "token:\n\nparagraph text");
      ("preserve token:+blank-line quoted", "token:\n\n\"quoted\"", "token:\n\n\"quoted\"");
      ( "preserve token:+CRLF blank-line prose"
      , "token:\r\n\r\nparagraph text"
      , "token:\r\n\r\nparagraph text" );
      ( "preserve Authorization Bearer+blank-line prose"
      , "Authorization: Bearer\n\nhello world"
      , "Authorization: [redacted]\n\nhello world" );
      ("preserve trailing Bearer+LF", "Bearer\n", "Bearer\n");
      ("preserve trailing api_key:+LF", "api_key:\n", "api_key:\n");
      ("preserve api_key:+brace delimiter", "api_key: }", "api_key: }");
      ("preserve api_key:+comma delimiter", "api_key: , next", "api_key: , next");
      ("preserve ASIA/SEOUL timezone", "TZ=ASIA/SEOUL", "TZ=ASIA/SEOUL");
      ("preserve ASIAN word", "ASIAN cuisine", "ASIAN cuisine");
      ("preserve task-1234 id", "task-1234", "task-1234");
      ("scrub arg=sk- token", "arg=sk-proj-secret123", "arg=[redacted]");
      ("scrub header:ghp_ token", "header:ghp_secret123", "header:[redacted]");
      ("scrub semicolon-separated secrets", "a=1;token=abc;secret=xyz", "a=1;token=[redacted];secret=[redacted]");
      ("scrub single-quoted api_key", "api_key='plain_secret'", "api_key='[redacted]'");
      ( "scrub multi-line PEM block"
      , "before\n-----BEGIN PRIVATE KEY-----\nMIIEbody\n-----END PRIVATE KEY-----\nafter"
      , "before\n[redacted]\nafter" );
      ( "scrub a PEM block behind a name that only JSON knows"
      , "privateKey = -----BEGIN PRIVATE KEY-----\nMIIEbody\n-----END PRIVATE KEY-----\nafter"
      , "privateKey = [redacted]\nafter" );
      ( "scrub Cookie header with multiple pairs"
      , "Cookie: session=abc123; csrf=xyz987\nnext"
      , "Cookie: [redacted]\nnext" );
      ( "scrub Set-Cookie header with attributes"
      , "Set-Cookie: session=abc123; HttpOnly; Secure"
      , "Set-Cookie: [redacted]" );
      ( "scrub Cookie header inside JSON string without eating quotes"
      , {|"detail":"Cookie: session=abc123; HttpOnly"|}
      , {|"detail":"Cookie: [redacted]"|} );
      ( "scrub RFC quoted Cookie pairs completely"
      , {|Cookie: session="abc123"; csrf="xyz987"|}
      , "Cookie: [redacted]" );
      ( "scrub spaced double/single-quoted Cookie pairs completely"
      , {|Cookie: session= "abc123"; csrf = 'xyz987'|}
      , "Cookie: [redacted]" );
      ( "scrub unquoted RFC 6265 apostrophe Cookie values completely"
      , "Cookie: session=abc'def456; csrf=xyz987"
      , "Cookie: [redacted]" );
      ( "scrub unquoted RFC 6265 apostrophe Set-Cookie value with attributes"
      , "Set-Cookie: sid=it's; HttpOnly"
      , "Set-Cookie: [redacted]" );
      ( "preserve outer JSON delimiter after apostrophe Cookie value"
      , {|{"detail":"Cookie: session=abc'def456", "other":"ok"}|}
      , {|{"detail":"Cookie: [redacted]", "other":"ok"}|} );
      ( "preserve outer JSON delimiter after leading-apostrophe Cookie value"
      , {|{"detail":"Cookie: a='bc", "other":"ok"}|}
      , {|{"detail":"Cookie: [redacted]", "other":"ok"}|} );
      ( "preserve outer single quote wrapping Cookie header"
      , "{'detail': 'Cookie: session=abc', 'other': 'ok'}"
      , "{'detail': 'Cookie: [redacted]', 'other': 'ok'}" );
      ( "scrub RFC quoted Set-Cookie value with attributes"
      , {|Set-Cookie: sid="secret999"; HttpOnly|}
      , "Set-Cookie: [redacted]" );
      ( "scrub JSON-escaped quoted Cookie pairs preserving outer quote"
      , {|"detail":"Cookie: session=\"abc123\"; csrf = \"xyz987\""|}
      , {|"detail":"Cookie: [redacted]"|} );
      ( "preserve outer JSON delimiter after empty cookie value"
      , {|{"detail":"Cookie: a=", "other":"ok"}|}
      , {|{"detail":"Cookie: [redacted]", "other":"ok"}|} );
      ( "preserve outer JSON delimiter after spaced empty cookie value"
      , {|{"detail":"Cookie: a= ", "other":"ok"}|}
      , {|{"detail":"Cookie: [redacted]", "other":"ok"}|} );
      ( "preserve Cookie blank-line prose"
      , "Cookie:\n\nparagraph text"
      , "Cookie:\n\nparagraph text" );
      ( "scrub multiline Cookie header value"
      , "Cookie:\n  session=abc123; csrf=xyz987"
      , "Cookie:\n  [redacted]" );
      ( "scrub camelCase accessToken="
      , "accessToken=tok_secret_1"
      , "accessToken=[redacted]" );
      ( "scrub camelCase apiKey:"
      , "apiKey: key_secret_2"
      , "apiKey: [redacted]" );
      ( "scrub camelCase clientSecret="
      , "clientSecret='sec_3'"
      , "clientSecret='[redacted]'" );
      ( "scrub camelCase signingKey="
      , {|signingKey="sig_4"|}
      , {|signingKey="[redacted]"|} );
      ( "preserve camelCase non-secret metadata keys"
      , "maxTokens=128 accessTokenCount=4 signingKeyPath=/etc/key"
      , "maxTokens=128 accessTokenCount=4 signingKeyPath=/etc/key" );
      ( "scrub snake_case empty assignment above password"
      , "api_key =\npassword = fake1"
      , "api_key =\npassword = [redacted]" );
      ( "scrub snake_case PEM block behind key"
      , "private_key = -----BEGIN PRIVATE KEY-----\nMIIEbody\n-----END PRIVATE KEY-----\nafter"
      , "private_key = [redacted]\nafter" );
      ( "scrub nested spaced secret key on same line"
      , "token: apiKey: secret_inner"
      , "token: apiKey: [redacted]" );
      ( "scrub multiline base64 value with padding"
      , "api_key:\nYWJjZA=="
      , "api_key:\n[redacted]" );
    ];
  let grouped_msgs =
    [
      mk_msg ~id:"g-1" ~role:Wire_chat_history.Role_user ~content:"Audit"
        1_700_000_001.0;
      {
        (mk_msg ~id:"g-2" ~role:Wire_chat_history.Role_tool ~tool_call_name:"Read"
           ~content:{|{"path":"a.ml"}|} 1_700_000_002.0)
        with
        turn_ref = Some "tr-grp-1";
      };
      {
        (mk_msg ~id:"g-3" ~role:Wire_chat_history.Role_tool ~tool_call_name:"Read"
           ~content:{|{"path":"b.ml"}|} 1_700_000_003.0)
        with
        turn_ref = Some "tr-grp-1";
      };
      {
        (mk_msg ~id:"g-4" ~role:Wire_chat_history.Role_assistant ~content:"Done."
           1_700_000_004.0)
        with
        thinking = Some (Wire_chat_history.Thinking_visible "Checked both files.");
      };
      {
        (mk_msg ~id:"g-5" ~role:Wire_chat_history.Role_assistant ~content:"Redacted."
           1_700_000_005.0)
        with
        thinking = Some Wire_chat_history.Thinking_redacted;
      };
    ]
  in
  let grouped_items =
    Chat_tool_groups.history_tool_groups ~tools_mode:Slash.Tools_compact
      grouped_msgs
  in
  Alcotest.(check int)
    "2 same-turn Role_tool collapse into 1 Grouped item (4 items total)"
    4 (List.length grouped_items);
  let fleet_grouped =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha-1" ]
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha-1"
         { messages = grouped_msgs; has_more = false; next_cursor = None }
  in
  let m_grp_compact = make_chat_model fleet_grouped m0.drafts in
  let m_grp_hidden_think =
    make_chat_model
      { fleet_grouped with chat_thinking_mode = Fleet_state.Thinking_hidden }
      m0.drafts
  in
  let m_grp_full_think =
    make_chat_model
      { fleet_grouped with chat_thinking_mode = Fleet_state.Thinking_full }
      m0.drafts
  in
  let rows_grp_folded =
    Chat_transcript.count_transcript_rows ~model:m_grp_compact ~keeper:"alpha-1"
      ~width:g_compact.prose_w
  in
  let rows_grp_hidden =
    Chat_transcript.count_transcript_rows ~model:m_grp_hidden_think
      ~keeper:"alpha-1" ~width:g_compact.prose_w
  in
  let rows_grp_full =
    Chat_transcript.count_transcript_rows ~model:m_grp_full_think
      ~keeper:"alpha-1" ~width:g_compact.prose_w
  in
  Alcotest.(check int)
    "folded persisted visible + redacted thinking adds exactly 2 rows over hidden"
    (rows_grp_hidden + 2) rows_grp_folded;
  Alcotest.(check int)
    "full persisted thinking expands visible (+1 body line) without adding body to redacted"
    (rows_grp_folded + 1) rows_grp_full;

  (* (b) Persisted finished stream is deduped (adds 0 rows) so Home+Down has 0 dead presses *)
  let fleet_persisted =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha-1" ]
    |> Fleet_chat_stream.start_chat_stream ~keeper:"alpha-1" ~request_id:"r-dup"
    |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha-1" ~request_id:"r-dup"
         (Wire_chat_stream.Chunk_turn_done
            {
              operation_id = Some "op-dup";
              turn_ref = Some "t-dup";
              reply = Some "Final persisted assistant reply.";
            })
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha-1"
         { messages = md_msgs; has_more = false; next_cursor = None }
  in
  let m_persisted = make_chat_model fleet_persisted m0.drafts in
  let rows_persisted =
    Chat_transcript.count_transcript_rows ~model:m_persisted ~keeper:"alpha-1"
      ~width:g_compact.prose_w
  in
  Alcotest.(check int) "persisted finished stream adds 0 duplicate rows"
    rows_compact rows_persisted;
  let max_s =
    Chat_transcript.max_scroll_for_model ~model:m_persisted ~keeper:"alpha-1"
  in
  let m_home, _ =
    Update.step ~now:t0 m_persisted (Msg.Key_event (key Keymap.Input.Home))
  in
  Alcotest.(check int) "Home lands on exact SSOT max_scroll" max_s
    m_home.fleet.chat_scroll_offset;
  let m_home_dn, _ =
    Update.step ~now:t1 m_home (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Single Down after Home steps off top immediately"
    (max_s - 1) m_home_dn.fleet.chat_scroll_offset;

  (* (c) Pending tx adds blank separator + 1 row (+2) *)
  let drafts_tx =
    let d1 =
      m0.drafts
      |> Drafts.set_active_keeper "alpha-1"
      |> Drafts.insert_text "Pending steer message"
    in
    match
      Drafts.enqueue_submission ~now:t0 ~keeper:"alpha-1"
        ~mode:Drafts.Mode_steer d1
    with
    | Some (d2, tx) -> Drafts.mark_sending ~now:t0 ~request_id:tx.request_id d2
    | None -> Alcotest.fail "expected pending tx"
  in
  let m_pending = make_chat_model base_fleet drafts_tx in
  let rows_pending =
    Chat_transcript.count_transcript_rows ~model:m_pending ~keeper:"alpha-1"
      ~width:g_compact.prose_w
  in
  Alcotest.(check int) "pending tx adds 1 separator + 1 row (+2)"
    (rows_compact + 2) rows_pending

let test_reopen_keeper_queue_and_reconcile () =
  let model = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let drafts = Drafts.set_active_keeper "alpha" model.drafts in
  let model, cmds = Update.execute_action ~now:t0 { model with drafts } Keymap.Open_queue_context in
  Alcotest.(check bool) "fresh drawer asks for the selected keeper's server queue" true
    (List.exists (function
      | Cmd.Http_get { req = Cmd.Get_chat_queue { keeper = "alpha" }; _ } -> true
      | _ -> false) cmds);
  let op : Wire_chat_operations.chat_operation = {
    id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string "queued-from-another-session");
    state = Keeper_chat_operation.State_name.Queued;
    sequence = 11L; message = Some "prior input"; failure_detail = None;
    batch_execution_id = None } in
  let receive model ~keeper ~requested_at operations result =
    Update.step ~now:t2 model (Msg.Http_reply { epoch = model.Model.epoch;
       reply = Msg.Reply_chat_queue { keeper; requested_at; operations; running_batch = None; result } }) |> fst in
  let progress = receive model ~keeper:"alpha" ~requested_at:t1 [op] None in
  Alcotest.(check bool)
    "a partial receipt keeps when its read began and waits for the next page"
    true
    (match (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" progress.fleet).read with
     | Observed.Loading (read : Observed.read) ->
         let next_page =
           Cmd.read_of_get ~epoch:progress.epoch ~now:t2
             (Cmd.Get_chat_queue { keeper = "alpha" })
         in
         Clock.Mono.equal read.since_ns t1
         && Clock.Mono.equal read.deadline_ns next_page.deadline_ns
     | Observed.Value _ | Observed.Unreported | Observed.Absent
     | Observed.Failed _ ->
         false);
  Alcotest.(check bool) "a partial receipt keeps its active read"
    false (List.exists (function Cmd.Http_get { req = Cmd.Get_chat_queue _; _ } -> true | _ -> false)
             (View_fetches.overlay_fetches progress));
  let loaded = receive progress ~keeper:"alpha" ~requested_at:t1 [op] (Some (Ok ())) in
  let _, reopened = Nav_open.open_overlay loaded (Nav.Queue_context Nav.Drawer_queue) in
  Alcotest.(check bool) "reopening asks again even after a complete read"
    true (List.exists (function Cmd.Http_get { req = Cmd.Get_chat_queue { keeper = "alpha" }; _ } -> true | _ -> false)
            reopened);
  let loaded = receive loaded ~keeper:"alpha" ~requested_at:t0 [] (Some (Ok ())) in
  let loaded = receive loaded ~keeper:"beta" ~requested_at:t2 [] (Some (Ok ())) in
  let queue, local = Model.drawer_queue ~keeper:"alpha" loaded in
  Alcotest.(check (option (list string))) "older or foreign replies leave the queued operation visible"
    (Some ["queued-from-another-session"]) (Option.map (fun () -> List.map (fun (row : Wire_chat_operations.chat_operation) -> Keeper_chat_operation.Operation_id.to_string row.id) queue.operations) (Observed.to_option queue.read));
  Alcotest.(check int) "server-only row has no local claim" 0 (List.length local);
  let queue_after operations result =
    let model = receive loaded ~keeper:"alpha" ~requested_at:t2 operations (Some result) in
    Fleet_chat_stream.chat_queue_for ~keeper:"alpha" model.fleet in
  let reset = queue_after [] (Ok ()) in
  Alcotest.(check bool) "an authoritative empty first page clears the previous inventory" true
    (Observed.to_option reset.read = Some () && reset.operations = []);
  List.iter (fun error ->
    let retained = queue_after [] (Error error) in
    Alcotest.(check bool) "a failed first page shows its error and the last observed operations" true
      (match retained.read with Observed.Failed _ -> retained.operations = [op] | _ -> false))
    [Msg.Transport (Health.Other_io "connection reset");
     Msg.Http_error { status = 503; body = ""; api_error = None };
     Msg.Decode_error "invalid first page"];
  let next_page = { op with id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string "new-queue-id") } in
  let partial_failure = queue_after [next_page] (Error (Msg.Transport (Health.Other_io "second page"))) in
  Alcotest.(check bool) "a new partial page supersedes the earlier read" true
    (partial_failure.operations = [next_page]);
  let denied = receive loaded ~keeper:"alpha" ~requested_at:t2 [op]
      (Some (Error (Msg.Http_error { status = 403; body = ""; api_error = None }))) in
  Alcotest.(check bool) "unreadable queue keeps an explicit failure" true
    (match (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" denied.fleet).read with
     | Observed.Failed { retryable = false; _ } -> true | _ -> false);
  Alcotest.(check int) "denial withdraws the earlier page" 0
    (List.length (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" denied.fleet).operations);
  let partial = receive loaded ~keeper:"alpha" ~requested_at:t2 [op]
      (Some (Error (Msg.Transport Health.Timeout))) in
  Alcotest.(check int) "a later transport failure keeps the earlier page" 1
    (List.length (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" partial.fleet).operations);
  let typed = Drafts.set_current_text "same input" drafts in
  let pending, tx = Option.get (Drafts.enqueue_submission ~now:t0 ~keeper:"alpha"
      ~mode:Drafts.Mode_follow_up typed) in
  let detached = { loaded with drafts = pending } in
  let exact state (model : Model.t) =
    let operation = { op with id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string tx.request_id); state } in
    Update.step ~now:t2 model (Msg.Http_reply { epoch = model.epoch;
      reply = Msg.Reply_chat_status { keeper = "alpha"; operation_id = tx.request_id; requested_at = t2; result = Ok operation } }) |> fst in
  let tx_state model =
    match List.find_opt (fun (row : Drafts.pending_message) -> String.equal row.request_id tx.request_id)
            (Drafts.pending_txs_for_keeper ~keeper:"alpha" model.Model.drafts) with
    | Some row -> row.state | None -> Alcotest.fail "missing transmission" in
  let queued = exact Queued detached in
  Alcotest.(check bool) "an exact queued status accepts detached sending" true (tx_state queued = Drafts.Queued);
  let running = exact Running queued in
  Alcotest.(check bool) "the detached queue starts on the exact running read" true
    (tx_state running = Drafts.Pending_processing &&
     Chat_live_phase.equal_live_chat_phase (Chat_live_phase.live_chat_phase ~model:running ~keeper:"alpha")
       Chat_live_phase.Phase_awaiting_turn);
  Alcotest.(check bool) "running can also be the first observed status of a send" true
    (tx_state (exact Running detached) = Drafts.Pending_processing);
  Alcotest.(check bool) "a delayed queue read cannot rewind processing" true
    (tx_state (exact Queued running) = Drafts.Pending_processing);
  let interrupting =
    { running with drafts = Drafts.set_operation_interrupting ~now:t1 ~keeper:"alpha"
        ~operation_id:tx.request_id ~interrupting:true running.drafts }
  in
  Alcotest.(check bool) "a running or queued read preserves a pending interrupt" true
    (tx_state (exact Queued (exact Running interrupting)) = Drafts.Interrupting);
  let settled = exact Succeeded running in
  Alcotest.(check bool) "nonterminal reads leave the confirmed terminal state intact" true
    (tx_state (exact Queued (exact Running settled)) = Drafts.Delivered);
  let pending = Drafts.mark_confirming ~now:t1 ~request_id:tx.request_id pending in
  let source = Result.get_ok (Keeper_chat_delivery_identity.Request_id.of_string "another-message") in
  let peer = chat_row ~id:"different-row" ~role:Wire_chat_history.Role_user
      ~provenance:{ delivery_key = Workspace_message source; transcript_slot = Accepted_user } tx.body in
  let pending, _ = history_reply ~keeper:"alpha" [peer] { loaded with drafts = pending } in
  let local_visible model =
    Chat_transcript.project_transcript ~model ~keeper:"alpha"
    |> List.exists (function
      | Chat_transcript.Section_pending rows ->
          List.exists (fun (row : Chat_transcript.pending_tx_projection) ->
              String.equal tx.request_id row.tx.request_id) rows
      | _ -> false)
  in
  Alcotest.(check bool) "foreign same-body row keeps the session input visible" true
    (local_visible pending);
  let accepted = chat_row ~id:"accepted-row" ~role:Wire_chat_history.Role_user
      ?provenance:(operation_provenance tx.request_id Accepted_user) tx.body in
  let model, _ = history_reply ~keeper:"alpha" [accepted] pending in
  let current = Option.get (Drafts.active_tx_for_keeper ~keeper:"alpha" model.drafts) in
  Alcotest.(check bool) "exact visible accepted row substitutes the local row" false (local_visible model);
  Alcotest.(check bool) "accepted input alone keeps the operation open" true
    (current.state = Drafts.Confirming_delivery);
  let model, _ = history_reply ~keeper:"alpha" [] model in
  Alcotest.(check bool) "pending input returns when its receipt leaves the page" true (local_visible model)

let test_exact_operation_absence_recovery () =
  let keeper = "alpha" in
  let initial = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let send (m : Model.t) now =
    let drafts = Drafts.insert_text "one original input" (Drafts.set_active_keeper keeper m.drafts) in
    let sent, cmds = Update.execute_action ~now { m with drafts } Keymap.Submit_followup in
    match List.filter_map (function
        | Cmd.Http_post_stream { req = Cmd.Stream_keeper_chat { request; is_btw = false }; _ } ->
            Some request.request_id
        | _ -> None) cmds with
    | [id] -> sent, id
    | _ -> Alcotest.fail "expected one explicit chat POST" in
  let sent, id = send initial t0 in
  let row (m : Model.t) = List.find (fun (tx : Drafts.pending_message) -> String.equal tx.request_id id)
      (Drafts.pending_txs_for_keeper ~keeper m.drafts) in
  let read ?(request_keeper = keeper) ?(request_id = id) ~started ~now result (m : Model.t) =
    let reply = Msg.chat_status_reply ~keeper:request_keeper ~operation_id:request_id ~requested_at:started result in
    Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply }) |> fst in
  let disconnect ~now (m : Model.t) =
    Update.step ~now m (Msg.Chat_stream_done { epoch = m.epoch; keeper; request_id = id; is_btw = false;
                                             result = Error (Msg.Transport (Health.Other_io "connection closed")) }) in
  let detached, cmds = disconnect ~now:t1 sent in
  Alcotest.(check bool) "a disconnect asks about the original POST id" true
    (List.exists (function Cmd.Http_get { req = Cmd.Get_chat_status { operation_id; _ }; _ } ->
                       String.equal operation_id id | _ -> false) cmds);
  let elsewhere = { detached with nav = { detached.nav with workspace = Nav.Pulse } } in
  let _, cmds = Update.step ~now:t1 elsewhere (Msg.Stream_gap 1) in
  Alcotest.(check bool) "so does any screen that missed notices" true
    (Cmd.reads (Cmd.Get_chat_status { keeper; operation_id = id }) cmds);
  let op_id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string id) in
  let scope = { Keeper_chat_operation_read.keeper_name = keeper; operation_id = op_id } in
  let envelope ?absence () = Keeper_chat_operation_read.public_error_json ?absence
      ~code:Keeper_chat_operation_read.unknown_operation_code ~message:"The operation was not found."
      ~incident_id:"server-incident" () |> Yojson.Safe.to_string in
  let http status body = Error (Msg.Http_error { status; body; api_error = None }) in
  let absent = http 404 (envelope ~absence:scope ()) in
  let later = Clock.Mono.after_s t2 1. in
  List.iter (fun response ->
      let model = read ~started:t1 ~now:t2 response detached in
      Alcotest.(check bool) "unsupported or unreadable responses preserve unconfirmed delivery" true
        ((row model).state = Drafts.Confirming_delivery))
    [http 404 (envelope ()); http 404 "{}"; http 404 "invalid JSON";
     http 404 (envelope ~absence:{scope with keeper_name = "beta"} ());
     http 404 (envelope ~absence:{scope with operation_id = Result.get_ok
                    (Keeper_chat_operation.Operation_id.of_string "another-request")} ());
     http 410 (envelope ~absence:scope ()); http 403 (envelope ~absence:scope ());
     http 503 (envelope ~absence:scope ())];
  let missing = read ~started:t1 ~now:t2 absent detached in
  Alcotest.(check bool) "exact readable absence preserves input and identity without a terminal verdict" true
    (let tx = row missing in tx.state = Drafts.No_operation_record && tx.operation_id = None &&
        tx.body = "one original input" && not (Drafts.has_active_tx_for ~keeper missing.drafts));
  Alcotest.(check bool) "the missing operation leaves automatic status polling" true
    (View_fetches.chat_status_fetches ~keeper missing = []);
  let after_disconnect, cmds = disconnect ~now:later missing in
  Alcotest.(check bool) "a delayed disconnect cannot restart polling the missing operation" true
    ((row after_disconnect).state = Drafts.No_operation_record &&
     not (List.exists (function Cmd.Http_get { req = Cmd.Get_chat_status _; _ } -> true | _ -> false) cmds));
  let dismissed, _ = Update.execute_action ~now:later missing Keymap.Dismiss_errors in
  Alcotest.(check int) "the original unresolved input can be dismissed with X" 0
    (List.length (Drafts.pending_txs_for_keeper ~keeper dismissed.drafts));
  let _, second_id = send missing later in
  Alcotest.(check bool) "a deliberate second POST gets a fresh request id" false (String.equal second_id id);
  let exact ?batch_execution_id state =
    Ok Wire_chat_operations.{ id = op_id; sequence = 1L; state; message = None; failure_detail = None; batch_execution_id }
  in
  let execution_id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string "batch-lead") in
  let batched = read ~started:t1 ~now:t2 (exact ~batch_execution_id:execution_id Running) detached in
  Alcotest.(check bool) "exact status retains the batch binding of the submitted operation"
    true (Option.equal Keeper_chat_operation.Operation_id.equal
      (Some execution_id) (row batched).batch_execution_id);
  let accepted = read ~started:t1 ~now:t2 (exact Running) detached in
  let late_absence = read ~started:t1 ~now:later absent accepted in
  Alcotest.(check bool) "an absence lookup started before a later acceptance cannot erase it" true
    ((row late_absence).state = Drafts.Pending_processing);
  let formerly_accepted = read ~started:later ~now:later absent accepted in
  Alcotest.(check bool) "absent now, previously accepted remains distinguishable" true
    ((row formerly_accepted).state = Drafts.No_operation_record && (row formerly_accepted).operation_id = Some id);
  let replay = chat_row ~id:"operator-accepted" ~role:Wire_chat_history.Role_user
      ?provenance:(operation_provenance id Accepted_user) "one original input" in
  let old_ack, _ = history_reply ~keeper [replay] formerly_accepted in
  Alcotest.(check bool) "replaying the known accepted row leaves the absence notice in view" true
    ((row old_ack).state = Drafts.No_operation_record &&
     List.exists (function Chat_transcript.Section_pending rows ->
       List.exists (fun (p : Chat_transcript.pending_tx_projection) -> p.notice_only) rows | _ -> false)
       (Chat_transcript.project_transcript ~model:old_ack ~keeper));
  let first_ack, _ = history_reply ~keeper [replay] missing in
  Alcotest.(check bool) "new exact accepted input recovers the previously unknown submission" true
    ((row first_ack).state = Drafts.Pending_processing && (row first_ack).operation_id = Some id);
  let stale_positive = read ~started:t1 ~now:later (exact Queued) missing in
  Alcotest.(check bool) "a stale queue observation cannot reopen a later absence" true
    ((row stale_positive).state = Drafts.No_operation_record);
  let queued = Result.get_ok (exact Queued) in
  let receive_queue (m : Model.t) at operations result =
    Update.step ~now:later m (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_chat_queue {
        keeper; requested_at = at; operations; running_batch = None; result } }) |> fst in
  let queue m at = receive_queue m at [queued] (Some (Ok ())) in
  Alcotest.(check bool) "stale drawer evidence cannot reopen a later absence" true
    ((row (queue missing t1)).state = Drafts.No_operation_record);
  Alcotest.(check bool) "a newly read scoped queue can recover the exact id" true
    ((row (queue missing later)).state = Drafts.Queued);
  let interrupted_read = Some (Error (Msg.Transport (Health.Other_io "next page unavailable"))) in
  let final m = receive_queue m later [queued] interrupted_read in
  let partial = receive_queue missing later [queued] None in
  let coalesced = final missing in
  let retained (m : Model.t) = (Fleet_chat_stream.chat_queue_for ~keeper m.fleet).operations in
  Alcotest.(check bool) "a received row recovers its exact draft even when only the failed terminal page is consumed" true
    ((row coalesced).state = Drafts.Queued && row coalesced = row (final partial) &&
     retained coalesced = [queued]);
  let absent_again = read ~started:later ~now:later absent (queue missing later) in
  let no_page = receive_queue absent_again later [] interrupted_read in
  Alcotest.(check bool) "retained rows from an earlier read cannot reopen an absent draft" true
    ((row no_page).state = Drafts.No_operation_record && retained no_page = [queued]);
  let denied = receive_queue missing later [queued] (Some (http 403 "")) in
  Alcotest.(check bool) "a refused inventory clears queue rows without confirming a draft" true
    ((row denied).state = Drafts.No_operation_record && retained denied = []);
  let failed = read ~started:later ~now:later (exact Failed) missing in
  Alcotest.(check bool) "only the later failed operation observation establishes failure" true
    (match (row failed).state with Drafts.Failed_retryable _ -> true | _ -> false);
  let started = read ~started:later ~now:later (exact Running) missing in
  Alcotest.(check bool) "subsequent exact running receipt recovers the local submission" true
    ((row started).state = Drafts.Pending_processing);
  let settled = read ~started:later ~now:later (exact Succeeded) formerly_accepted in
  Alcotest.(check bool) "a later exact terminal status settles a previously absent record" true
    ((row settled).state = Drafts.Delivered);
  let after_terminal = read ~started:later ~now:later absent settled in
  Alcotest.(check bool) "absence cannot replace an established terminal result" true
    ((row after_terminal).state = Drafts.Delivered)

let suites =
  [ ( "composer_drafts"
    , [ Alcotest.test_case "compact auto-fold, drafts & tx lifecycle" `Quick
            test_compact_composer_and_drafts
      ] )
  ; ( "exact chat lookup"
    , [ Alcotest.test_case "retain and dismiss scoped absent operations" `Quick test_exact_operation_absence_recovery
      ] )
  ; ( "chat_transcript"
    , [ Alcotest.test_case "Fix 5: Keeper Dive Chat Up/Down/Wheel/Home/End scroll direction & tight bound"
            `Quick test_nav_fix5_keeper_chat_scroll_direction_and_home_bound
      ; Alcotest.test_case "P1 #1: Chat_transcript SSOT exact bounds (Markdown/JSON/dedup/pending)"
            `Quick test_p1_chat_transcript_ssot_exact_bounds
      ; Alcotest.test_case "reopened queue reads the server and preserves input provenance"
            `Quick test_reopen_keeper_queue_and_reconcile
      ] )
  ]
