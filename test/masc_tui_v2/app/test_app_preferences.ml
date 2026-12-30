open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

module R = Runtime_commit_wire
module Bus = Masc_tui_app.Executor_bus

let now = Clock.Mono.zero
let admin () = Model.initial ~lang:Say.Lang_ko ~auth_session:Rbac.admin_session ()
let answer (m : Model.t) reply =
  Update.step ~now m (Msg.Http_reply { epoch = m.epoch; reply })

let read ?board_sort (m : Model.t) generation language =
  let result = Ok { Wire_config.language = Some language; theme = None; board_sort;
    reduce_motion = None; hints_visible = None; coalesce_queued_input = None;
    send_on_stop = None; audio_input_device = None; pele_timeout_s = None } in
  fst (answer m (Msg.Reply_tui_preferences { generation; result }))

let saves commands =
  List.filter_map (function
    | Cmd.Http_post { req = Cmd.Post_tui_preference submission; _ } -> Some submission
    | _ -> None) commands

let only commands = match saves commands with
  | [ request ] -> request
  | _ -> Alcotest.fail "expected exactly one preference write"

let refresh commands =
  List.find_map (function
    | Cmd.Http_get { req = Cmd.Get_tui_preferences generation; _ } -> Some generation
    | _ -> None) commands |> Option.get

let reports level (m : Model.t) =
  match m.toast with Some toast -> toast.level = level | None -> false

let revision = R.config_source_revision_of_text "[tui]\nlanguage = \"en\"\n"
let change = `Assoc [ "language", `String "en"; "change", `String "language" ]
let unchanged ?(actual = change) ?(warnings = []) extra =
  `Assoc ([ "ok", `Bool true; "state", `String "unchanged"; "change", actual;
            "source_revision", `String (R.config_source_revision_to_string revision);
            "warnings", `List warnings ] @ extra)

let committed durability =
  let commit = R.Commit.make ~source_revision:revision ~order:(R.next_config_commit_order None)
      ~durability ~lock_warnings:[] in
  `Assoc [ "ok", `Bool true; "state", `String "committed"; "change", change;
           "commit", R.Commit.to_yojson commit ]

let language m lang = Update.execute_slash ~now m (Slash.Lang (Some lang))

let test_receipts () =
  let pending, commands = language (admin ()) Say.Lang_en in
  let request = Cmd.Post_tui_preference (only commands) in
  Alcotest.(check bool) "no invented observation on preview" true
    (pending.lang = Say.Lang_en && not (Observed.is_value pending.config.preferences)
     && not (reports Model.Toast_success pending));
  Test_app_writes.with_writes @@ fun post ->
  let check valid level raw =
    let reply, after, follow = post pending request raw in
    let decoded = match reply with
      | Msg.Reply_tui_preference { result; _ } -> Result.is_ok result
      | _ -> Alcotest.fail "missing preference result"
    in
    Alcotest.(check bool) "only a matching change with a complete receipt is confirmed" true
      (Bool.equal decoded valid && reports level after && refresh follow > 0
       && not (Preference_writes.busy after.config.preference_writes)
       && not (Observed.is_value after.config.preferences) && saves follow = [])
  in
  check true Model.Toast_success (unchanged []);
  check true Model.Toast_success (committed R.Durable);
  check true Model.Toast_warning (committed (R.Durability_unconfirmed { detail = "fsync" }));
  check true Model.Toast_warning
    (unchanged ~warnings:[ R.config_lock_warning_to_yojson (R.Config_lock_release_unconfirmed "EIO") ] []);
  List.iter (check false Model.Toast_warning)
    [ `Assoc [ "ok", `Bool true ]; unchanged [ "error", `String "not written" ];
      unchanged ~actual:(Wire_config.encode_tui_preference_change (Pref_language Say.Lang_ko)) [];
      unchanged ~actual:(Wire_config.encode_tui_preference_change (Pref_theme None)) [];
      unchanged ~warnings:[ `String "ok" ] []; unchanged [ "commit", `Null ];
      `Assoc [ "ok", `Bool true; "state", `String "committed"; "change", change;
               "commit", `Assoc [] ] ]

let test_ordering () =
  let base = read (admin ()) 0 Say.Lang_ko in
  let m, commands = language base Say.Lang_en in
  let first = only commands in
  let m, second = language m Say.Lang_ko in
  let m, third = language m Say.Lang_en in
  let m, fourth = language m Say.Lang_ko in
  let m, board = Update_preference.choose ~now (Board_sort Wire_board.Sort_hot) m in
  Alcotest.(check bool) "choices preview immediately and wait in order" true
    (saves (second @ third @ fourth @ board) = [] && m.lang = Say.Lang_ko
     && m.knowledge.board_sort_by = Wire_board.Sort_hot && m.config.saved_board_sort = None);
  let m = read m 0 Say.Lang_en in
  let confirms submission warnings =
    Msg.Reply_tui_preference { submission;
      result = Ok (Wire_config.Preference_unchanged { revision; warnings }) }
  in
  let late = confirms first [ R.Config_lock_release_unconfirmed "busy" ] in
  let next, follow = answer m late in
  let last_language = only follow in
  let next, duplicate = answer next late in
  Alcotest.(check bool) "old GET and duplicate acknowledgment cannot undo or advance a choice" true
    (next.lang = Say.Lang_ko && last_language.change = Wire_config.Pref_language Say.Lang_ko
     && last_language.id <> first.id && saves duplicate = []);
  let next, follow = answer next (confirms last_language []) in
  let order = only follow in
  Alcotest.(check bool) "one waiting write for each field" true
    (order.change = Wire_config.Pref_board_sort "hot");
  let after, follow = answer next (confirms order []) in
  Alcotest.(check bool) "later success cannot hide a lock warning" true
    (reports Model.Toast_warning after && saves follow = []);
  let generation = refresh follow in
  let keys n =
    Bus.get_request_keys ~epoch:after.epoch ~path:Wire_config.tui_preferences_read_path
      ~requested_at:now (Cmd.Get_tui_preferences n) in
  let old_slot, old = keys 0 and fresh_slot, fresh = keys generation in
  let stale = read after order.id Say.Lang_en in
  Alcotest.(check bool) "post-save read has its own execution slot and UI key" true
    (old_slot <> fresh_slot && not (Bus.equal_bus_key old fresh) && stale.lang = Say.Lang_ko);
  let changed = read after generation Say.Lang_en in
  Alcotest.(check bool) "a later different server result is visible" true
    (changed.lang = Say.Lang_en && reports Model.Toast_warning changed)

let test_unknown () =
  let m, first = language (admin ()) Say.Lang_en in
  let m, _ = Update_preference.choose ~now (Theme Theme.Paper_light) m in
  let result = Error (Msg.Decode_error "response interrupted") in
  let after, commands = answer m (Msg.Reply_tui_preference { submission = only first; result }) in
  Alcotest.(check bool) "an uncertain write reads back without sending a deferred edit" true
    (refresh commands > 0 && saves commands = [] && reports Model.Toast_warning after
     && not (Preference_writes.busy after.config.preference_writes));
  let disconnected = Config_store.clear_in_flight m.config in
  let _, commands = answer { m with config = disconnected }
    (Msg.Reply_tui_preference { submission = only first; result }) in
  Alcotest.(check bool) "detached session cannot release a queued post" true (saves commands = []);
  let player = Model.initial ~auth_session:Rbac.worker_session ~lang:Say.Lang_ko () in
  let local, commands = Update_preference.choose ~now (Language Say.Lang_en) player in
  Alcotest.(check bool) "a local choice is never offered as a save" true
    (local.lang = Say.Lang_en && (read local 0 Say.Lang_ko).lang = Say.Lang_en
     && saves commands = [] && reports Model.Toast_info local
     && not (Preference_writes.busy local.config.preference_writes))

let test_queued_board_sort () =
  let recent = Wire_board.board_sort_to_string Wire_board.Sort_recent in
  let base = read ~board_sort:recent (admin ()) 0 Say.Lang_ko in
  let choose m = Update_preference.choose ~now (Board_sort Wire_board.Sort_hot) m in
  let check m first =
    let result = Error (Msg.Http_error { status = 403; body = ""; api_error = None }) in
    let pending, commands =
      answer m (Msg.Reply_tui_preference { submission = only first; result }) in
    let recovered = read ~board_sort:recent pending (refresh commands) Say.Lang_ko in
    Alcotest.(check bool) "a recovery read replaces the preview even with the same saved value" true
      (m.knowledge.board_sort_by = Wire_board.Sort_hot
       && recovered.knowledge.board_sort_by = Wire_board.Sort_recent
       && recovered.config.saved_board_sort = Some Wire_board.Sort_recent)
  in
  let saving, first = language base Say.Lang_en in
  let queued, _ = choose saving in
  check queued first;
  let worker = Model.initial ~auth_session:Rbac.worker_session () in
  let worker = read ~board_sort:recent worker 0 Say.Lang_ko in
  let local, commands = choose worker in
  let reread = read ~board_sort:recent local 0 Say.Lang_ko in
  Alcotest.(check bool) "the same server value preserves a session-only choice" true
    (saves commands = [] && reread.knowledge.board_sort_by = Wire_board.Sort_hot)

let test_recovery_read () =
  let m = read ~board_sort:"updated" (admin ()) 0 Say.Lang_ko in
  let m = { m with nav = { m.nav with workspace = Nav.Knowledge };
                   knowledge = Knowledge_store.set_tab Nav.Knowledge_board m.knowledge } in
  let pending, commands = Update_preference.choose ~now (Board_sort Wire_board.Sort_hot) m in
  Test_app_writes.with_writes ~status:403 @@ fun post ->
  let _, refused, commands = post pending (Cmd.Post_tui_preference (only commands))
    (`Assoc [ "error", `String "refused" ]) in
  let generation = refresh commands in
  let restored = read ~board_sort:"updated" refused generation Say.Lang_ko in
  Alcotest.(check bool) "reading the same saved order rolls back a refused preview" true
    (reports Model.Toast_warning refused && restored.knowledge.board_sort_by = Wire_board.Sort_updated
     && restored.config.saved_board_sort = Some Wire_board.Sort_updated);
  let unset = read refused generation Say.Lang_ko in
  Alcotest.(check bool) "without a saved key recover the order from before the preview" true
    (unset.knowledge.board_sort_by = Wire_board.Sort_updated && unset.config.saved_board_sort = None);
  let local, _ = Update.execute_action ~now refused Keymap.Cycle_sort_or_speak in
  let after = read ~board_sort:"recent" local generation Say.Lang_ko in
  Alcotest.(check bool) "a newer Board shortcut remains local when the read returns" true
    (local.knowledge.board_sort_by = Wire_board.Sort_trending
     && after.knowledge.board_sort_by = local.knowledge.board_sort_by
     && after.config.saved_board_sort = Some Wire_board.Sort_recent)

let test_unknown_language () =
  let m = admin () in
  let key = "tui.language" in
  let config = Config_store.stage_patch ~full_key:key
    (Wire_config.Set_scalar { table = "tui"; key = "language"; value = "unknown" }) m.config in
  let next, commands =
    Option.get (Update_action_steps.apply_staged_tui_pref_if_needed ~now ~key m config)
  in
  Alcotest.(check bool) "an unknown language cannot become a request for Korean" true
    (reports Model.Toast_warning next && saves commands = [] && not (Observed.is_value next.config.preferences))

let suites =
  [ "preferences",
    [ Alcotest.test_case "Matching changes, commit evidence and warnings" `Quick test_receipts;
      Alcotest.test_case "Rapid changes and delayed reads" `Quick test_ordering;
      Alcotest.test_case "Recovery read respects local Board choices" `Quick test_recovery_read;
      Alcotest.test_case "No guessed language" `Quick test_unknown_language;
      Alcotest.test_case "Queued and local Board choices" `Quick test_queued_board_sort;
      Alcotest.test_case "Lost response, session change and local preview" `Quick test_unknown ] ]
