(** Infra › Code › language-server results: only the question last asked
    fills the pane, Up and Down select a place, and Enter opens a place in
    the Keeper's tree but only shows one outside it. [o] asks for the open
    file's outline, whose symbols select and jump the same way. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L

let key k : Keymap.Input.key_event =
  { key = k; mods = { ctrl = false; alt = false; shift = false } }

let reply (m : Model.t) r =
  Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply = r })

let file_reads cmds =
  List.filter_map
    (function
      | Cmd.Http_get { req = Cmd.Get_workspace_file { path; _ }; _ } -> Some path
      | _ -> None)
    cmds

let request ?(symbol = "run") () : Wire_infra.lsp_ask =
  Wire_infra.Lsp_at
    {
      keeper = "alpha";
      question = Wire_infra.Lsp_definition;
      path = "lib/a.ml";
      line = 3;
      symbol;
      occurrence = 1;
    }

let place ?(inside = true) path line : Wire_infra.lsp_location =
  { path; in_workspace = inside; line; character = 5 }

let answered attempt places =
  Msg.Reply_lsp_question { attempt; result = Ok (Wire_infra.Lsp_locations places) }

let rejected attempt =
  Msg.Reply_lsp_question
    {
      attempt;
      result =
        Error
          (Msg.Http_error
             {
               status = 503;
               body = {|{"ok":false,"error":"the Keeper's sandbox is not reachable"}|};
               api_error = None;
             });
    }

let ask (m : Model.t) question =
  let infra, attempt = Infra_store.ask_lsp question m.infra in
  { m with infra }, attempt

let asked_model () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
  let infra =
    m.infra
    |> Infra_store.set_tab Nav.Infra_code
    |> Infra_store.set_code_scope (Wire_infra.Ws_keeper "alpha")
  in
  let m = { m with nav = { m.nav with workspace = Nav.Infra; pane_index = 1 }; infra } in
  ask m (request ())

let test_asking_shows_the_pane_empty () =
  let m, _ = asked_model () in
  Alcotest.(check bool) "the right pane shows the results" true
    (Infra_store.equal_code_right_mode m.infra.code.right_mode
       Infra_store.Code_lsp_results);
  Alcotest.(check bool) "with no answer yet" false
    (Observed.is_value m.infra.code.lsp_answer)

let test_only_the_last_question_fills_the_pane () =
  let m, first = asked_model () in
  let m, latest = ask m (request ~symbol:"other" ()) in
  let m, _ = reply m (answered first [ place "lib/b.ml" 7 ]) in
  Alcotest.(check bool) "an answer to an earlier question is dropped" false
    (Observed.is_value m.infra.code.lsp_answer);
  let m, _ = reply m (answered latest [ place "lib/b.ml" 7 ]) in
  Alcotest.(check bool) "the answer to the question asked fills it" true
    (Observed.is_value m.infra.code.lsp_answer);
  let m, current = ask m (request ()) in
  let failed, _ = reply m (rejected current) in
  Alcotest.(check bool) "a failed question shows as failed" true
    (Observed.is_failed failed.infra.code.lsp_answer)

let test_repeated_question_ignores_both_earlier_outcomes () =
  let m, first = asked_model () in
  let m, _ = ask m (request ~symbol:"other" ()) in
  let m, latest = ask m first.request in
  let unchanged, _ = reply m (answered first [ place "lib/old.ml" 3 ]) in
  Alcotest.(check bool) "same-wire earlier answer is discarded" false
    (Observed.is_value unchanged.infra.code.lsp_answer);
  let unchanged, _ = reply unchanged (rejected first) in
  Alcotest.(check bool) "same-wire earlier failure is discarded" false
    (Observed.is_failed unchanged.infra.code.lsp_answer);
  let answered, _ = reply unchanged (answered latest [ place "lib/new.ml" 7 ]) in
  Alcotest.(check (option string)) "latest attempt owns the pane" (Some "lib/new.ml")
    (Option.map (fun (_, (location : Wire_infra.lsp_location)) -> location.path)
      (Infra_store.selected_lsp_location answered.infra))

let test_demotion_clears_admin_result () =
  let m, attempt = asked_model () in
  let m, _ = reply m (answered attempt [ place "lib/private.ml" 7 ]) in
  let m, _ =
    Update_session.apply_auth_session_transition ~now:t0 ~next_session:Rbac.worker_session m
  in
  let m, _ = reply m (answered attempt [ place "lib/private.ml" 7 ]) in
  Alcotest.(check bool) "a non-admin cannot see the answer" false
    (Observed.is_value m.infra.code.lsp_answer);
  Alcotest.(check bool) "an old attempt cannot repopulate it" false
    (Infra_store.lsp_attempt_is_current attempt m.infra)

let test_enter_opens_a_place_in_the_tree () =
  let m, attempt = asked_model () in
  let m, _ = reply m (answered attempt [ place "lib/a.ml" 3; place "lib/b.ml" 7 ]) in
  let m, _ = Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Down)) in
  Alcotest.(check int) "Down selects the second place" 1 m.infra.code.lsp_selected_index;
  let m, cmds = Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Enter)) in
  Alcotest.(check (list string)) "Enter reads the place's file" [ "lib/b.ml" ]
    (file_reads cmds);
  Alcotest.(check (option (pair string int))) "and jumps to its line"
    (Some ("lib/b.ml", 7)) m.infra.code.pending_jump_line;
  Alcotest.(check int) "with the cursor on it" 6 m.infra.code.file_cursor_line;
  Alcotest.(check bool) "back in the file view" true
    (Infra_store.equal_code_right_mode m.infra.code.right_mode Infra_store.Code_file)

let test_enter_only_shows_a_place_outside_the_tree () =
  let m, attempt = asked_model () in
  let m, _ =
    reply m
      (answered attempt [ place ~inside:false "/home/opam/.opam/5.5/lib/ocaml/list.ml" 10 ])
  in
  let m, cmds = Update.step ~now:t0 m (Msg.Key_event (key Keymap.Input.Enter)) in
  Alcotest.(check (list string)) "nothing is read" [] (file_reads cmds);
  Alcotest.(check bool) "the results stay" true
    (Infra_store.equal_code_right_mode m.infra.code.right_mode
       Infra_store.Code_lsp_results)

let char_key s : Keymap.Input.key_event =
  { key = Keymap.Input.Char s; mods = { ctrl = false; alt = false; shift = false } }

let lsp_attempts cmds =
  List.filter_map
    (function
      | Cmd.Http_get { req = Cmd.Get_lsp_question attempt; _ } -> Some attempt
      | _ -> None)
    cmds

let lsp_questions cmds = List.map (fun (a : Wire_infra.lsp_attempt) -> a.request) (lsp_attempts cmds)

let asked = function
  | Wire_infra.Lsp_at (r : Wire_infra.lsp_request) ->
      Printf.sprintf "%s %s %s %d %s %d" r.keeper
        (Wire_infra.lsp_question_to_string r.question) r.path r.line r.symbol r.occurrence
  | Wire_infra.Lsp_outline { keeper; path } -> Printf.sprintf "%s outline %s" keeper path
  | Wire_infra.Lsp_symbol_lookup { keeper; symbol; path } ->
      Printf.sprintf "%s lookup %s%s" keeper symbol
        (match path with Some p -> " @" ^ p | None -> "")

let picked (p : Infra_store.name_pick) = (p.name, p.occurrence)

(* The server finds a name's start by substring, so the [ask] after [task] is
   its second start; each name is listed once. *)
let test_names_on_a_line () =
  Alcotest.(check (list (pair string int))) "names and the start the server counts"
    [ ("let", 1); ("task", 1); ("ask", 2); ("x", 1); ("x'", 1) ]
    (List.map picked (Infra_store.names_on_line "let task = ask x + ask x'"));
  Alcotest.(check (list (pair string int))) "a line with no name" []
    (List.map picked (Infra_store.names_on_line "  (* 42 *) + -"))

let file_model scope =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:120 ~rows:40 () in
  let infra =
    m.infra
    |> Infra_store.set_tab Nav.Infra_code
    |> Infra_store.set_code_scope scope
    |> Infra_store.set_code_active_file (Some "lib/a.ml")
    |> Infra_store.apply_workspace_file ~observed_at:t0 ~scope ~path:"lib/a.ml"
         { path = "lib/a.ml"; content = "let run () =\n  let task = ask x in\n  task\n"; revision = "r1" }
  in
  { m with nav = { m.nav with workspace = Nav.Infra; pane_index = 1 }; infra }

let step m k = Update.step ~now:t0 m (Msg.Key_event k)

let test_a_reading_is_shown_only_where_it_was_made () =
  let here = Wire_infra.Ws_keeper "alpha" and there = Wire_infra.Ws_keeper "beta" in
  let infra = (file_model here).infra in
  let read v = Observed.known ~observed_at:t0 v in
  Alcotest.(check (list (option int))) "a tree's reading: this tree, another"
    [ Some 1; None ]
    [ Infra_store.code_answer infra (read (here, 1));
      Infra_store.code_answer infra (read (there, 1)) ];
  Alcotest.(check (list (option (pair string int))))
    "a file's reading: this file, another file, another tree"
    [ Some ("lib/a.ml", 1); None; None ]
    [ Infra_store.code_file_answer infra (read (here, "lib/a.ml", 1));
      Infra_store.code_file_answer infra (read (here, "lib/b.ml", 1));
      Infra_store.code_file_answer infra (read (there, "lib/a.ml", 1)) ]

let test_the_cursor_waits_for_the_file_being_read () =
  let m = file_model (Wire_infra.Ws_keeper "alpha") in
  let m = { m with infra = Infra_store.set_code_active_file (Some "lib/b.ml") m.infra } in
  let m, _ = step m (key Keymap.Input.Down) in
  Alcotest.(check int) "the file read before does not move it" 0
    m.infra.code.file_cursor_line

let test_q_then_d_asks_about_the_picked_name () =
  let m = file_model (Wire_infra.Ws_keeper "alpha") in
  let m, _ = step m (key Keymap.Input.Down) in
  let m, _ = step m (char_key "q") in
  Alcotest.(check (option (list (pair string int)))) "q lists the names on the cursor's line"
    (Some [ ("let", 1); ("task", 1); ("ask", 2); ("x", 1); ("in", 1) ])
    (Option.map (fun (p : Infra_store.name_picker) -> List.map picked p.names)
       m.infra.code.name_picker);
  let m, _ = step m (key Keymap.Input.Down) in
  let m, _ = step m (key Keymap.Input.Down) in
  Alcotest.(check int) "Up/Down pick a name, not a line" 1 m.infra.code.file_cursor_line;
  let m, cmds = step m (char_key "d") in
  Alcotest.(check (list string)) "d asks the definition of ask, its second start on line 2"
    [ "alpha definition lib/a.ml 2 ask 2" ]
    (List.map asked (lsp_questions cmds));
  Alcotest.(check bool) "the list closes and the results pane opens" true
    (Option.is_none m.infra.code.name_picker
    && Infra_store.equal_code_right_mode m.infra.code.right_mode Infra_store.Code_lsp_results)

let test_picker_attempts_reject_stale_answers () =
  let from_picker m question =
    let m, _ = step m (char_key "q") in
    let m, cmds = step m (char_key question) in
    match lsp_attempts cmds with
    | [ attempt ] -> (m, attempt)
    | [] | _ :: _ :: _ -> Alcotest.fail "the picker must send one LSP attempt"
  in
  let m, first = from_picker (file_model (Wire_infra.Ws_keeper "alpha")) "d" in
  let m, _ = from_picker m "h" in
  let m, latest = from_picker m "d" in
  Alcotest.(check bool) "same question" true (Wire_infra.equal_lsp_ask first.request latest.request);
  Alcotest.(check bool) "separate attempts" false (Int.equal first.generation latest.generation);
  let m, _ = reply m (answered first [ place "lib/old.ml" 1 ]) in
  let m, _ = reply m (rejected first) in
  Alcotest.(check bool) "old success and failure leave the picker waiting" true
    (not (Observed.is_value m.infra.code.lsp_answer || Observed.is_failed m.infra.code.lsp_answer));
  let m, _ = reply m (answered latest [ place "lib/new.ml" 2 ]) in
  Alcotest.(check bool) "the latest picker attempt fills the pane" true
    (Observed.is_value m.infra.code.lsp_answer)

let test_q_outside_a_keeper_tree_lists_nothing () =
  let m, cmds = step (file_model Wire_infra.Ws_project) (char_key "q") in
  Alcotest.(check bool) "no list in the project tree" true
    (Option.is_none m.infra.code.name_picker);
  Alcotest.(check int) "and nothing is asked" 0 (List.length (lsp_questions cmds))

let test_file_refresh_closes_a_picker_from_the_old_revision () =
  let scope = Wire_infra.Ws_keeper "alpha" in
  let m, _ = step (file_model scope) (char_key "q") in
  Alcotest.(check bool) "a name picker opened" true (Option.is_some m.infra.code.name_picker);
  let path = "lib/a.ml" in
  let infra =
    Infra_store.apply_workspace_file ~observed_at:t0 ~scope ~path
      { path; content = "let replacement = 0"; revision = "r2" }
      m.infra
  in
  Alcotest.(check bool) "the old names disappear" true (Option.is_none infra.code.name_picker);
  let _, cmds = step { m with infra } (char_key "d") in
  Alcotest.(check int) "the old name cannot dispatch a question" 0 (List.length (lsp_questions cmds))

let test_esc_closes_the_list_and_r_keeps_its_meaning () =
  let m, _ = step (file_model (Wire_infra.Ws_keeper "alpha")) (char_key "q") in
  let m, _ = step m (key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc closes the list" true (Option.is_none m.infra.code.name_picker);
  let _, cmds = step m (char_key "r") in
  Alcotest.(check int) "r with no list asks nothing" 0 (List.length (lsp_questions cmds))

(* --- outline --- *)

let symbol ?(children = []) ?(kind = Wire_infra.Symbol_function) name line :
    Wire_infra.lsp_symbol =
  { name; kind; detail = None; line; character = 5; end_line = line + 1; children }

let outlined attempt symbols =
  Msg.Reply_lsp_question { attempt; result = Ok (Wire_infra.Lsp_symbols symbols) }

let ask_outline m =
  let m, cmds = step m (char_key "o") in
  match lsp_attempts cmds with
  | [ attempt ] -> (m, attempt)
  | [] | _ :: _ :: _ -> Alcotest.fail "o must send one LSP attempt"

let test_o_asks_for_the_open_files_outline () =
  let m, attempt = ask_outline (file_model (Wire_infra.Ws_keeper "alpha")) in
  Alcotest.(check string) "o asks for the outline of the open file" "alpha outline lib/a.ml"
    (asked attempt.request);
  let path = Wire_infra.lsp_question_path attempt.request in
  let contains affix =
    let n = String.length affix and len = String.length path in
    let rec at i = i + n <= len && (String.equal (String.sub path i n) affix || at (i + 1)) in
    at 0
  in
  Alcotest.(check bool) "the route is asked for symbols, with no place" true
    (contains "question=symbols" && not (contains "line="));
  Alcotest.(check bool) "the results pane opens" true
    (Infra_store.equal_code_right_mode m.infra.code.right_mode Infra_store.Code_lsp_results)

let test_o_outside_a_keeper_tree_asks_nothing () =
  let _, cmds = step (file_model Wire_infra.Ws_project) (char_key "o") in
  Alcotest.(check int) "no outline in the project tree" 0 (List.length (lsp_questions cmds))

let test_outline_symbols_select_and_jump () =
  let m, attempt = ask_outline (file_model (Wire_infra.Ws_keeper "alpha")) in
  let m, _ =
    reply m
      (outlined attempt
         [
           symbol ~kind:Wire_infra.Symbol_module ~children:[ symbol "run" 3 ] "Worker" 1;
           symbol "main" 10;
         ])
  in
  Alcotest.(check (list (pair int string))) "a parent before its children, with depth"
    [ (0, "Worker"); (1, "run"); (0, "main") ]
    (List.map (fun (depth, (s : Wire_infra.lsp_symbol)) -> (depth, s.name))
       (Infra_store.lsp_symbol_rows m.infra));
  let m, _ = step m (key Keymap.Input.Down) in
  Alcotest.(check int) "Down selects the child" 1 m.infra.code.lsp_selected_index;
  let m, _ = step m (key Keymap.Input.Enter) in
  Alcotest.(check int) "Enter puts the cursor on its line" 2 m.infra.code.file_cursor_line;
  Alcotest.(check bool) "back in the file view" true
    (Infra_store.equal_code_right_mode m.infra.code.right_mode Infra_store.Code_file)

let test_an_empty_outline_is_an_answer () =
  let m, attempt = ask_outline (file_model (Wire_infra.Ws_keeper "alpha")) in
  let m, _ = reply m (outlined attempt []) in
  Alcotest.(check bool) "no symbols is an answer, not a failure" true
    (Observed.is_value m.infra.code.lsp_answer);
  Alcotest.(check bool) "with nothing to jump to" true
    (Option.is_none (Infra_store.selected_lsp_location m.infra))

let test_an_outline_for_an_earlier_ask_is_dropped () =
  let m, first = ask_outline (file_model (Wire_infra.Ws_keeper "alpha")) in
  let m, latest = ask_outline m in
  let m, _ = reply m (outlined first [ symbol "stale" 1 ]) in
  Alcotest.(check bool) "the earlier outline is dropped" false
    (Observed.is_value m.infra.code.lsp_answer);
  let m, _ = reply m (outlined latest [ symbol "fresh" 1 ]) in
  Alcotest.(check (list string)) "the latest fills the pane" [ "fresh" ]
    (List.map (fun (_, (s : Wire_infra.lsp_symbol)) -> s.name) (Infra_store.lsp_symbol_rows m.infra))

(* --- symbol lookup (rg + ctags) --- *)

let sample_lookup_result : Wire_infra.symbol_lookup_result =
  {
    symbol = "ask";
    path = None;
    definitions =
      [
        {
          path = "lib/def.ml";
          line = 14;
          declaration = Some "let ask x = x";
          comment = Some "(* Ask helper *)";
        };
      ];
    other_places =
      [
        { path = "lib/use1.ml"; lines = [ 3; 9 ] };
        { path = "lib/use2.ml"; lines = [ 22 ] };
      ];
    truncated = true;
    definitions_complete = false;
    notes = [ "ctags skipped generated files" ];
  }

let looked_up attempt result =
  Msg.Reply_lsp_question
    { attempt; result = Ok (Wire_infra.Lsp_symbol_lookup_result result) }

let sandbox_not_running attempt =
  let api_error : Wire_common.api_error =
    {
      code = Wire_common.Workspace_sandbox_not_running;
      message = "The Keeper's sandbox is not running";
      field = None;
      expected_instance = None;
      observed_instance = None;
      observed_workspace_sha256 = None;
    }
  in
  Msg.Reply_lsp_question
    {
      attempt;
      result =
        Error
          (Msg.Http_error
             {
               status = 503;
               body =
                 {|{"ok":false,"code":"workspace_sandbox_not_running","error":"The Keeper's sandbox is not running"}|};
               api_error = Some api_error;
             });
    }

let test_q_then_l_dispatches_symbol_lookup_and_reserves_loading () =
  let m = file_model (Wire_infra.Ws_keeper "alpha") in
  let m, _ = step m (key Keymap.Input.Down) in
  let m, _ = step m (char_key "q") in
  let m, _ = step m (key Keymap.Input.Down) in
  let m, _ = step m (key Keymap.Input.Down) in
  let m, cmds = step m (char_key "l") in
  let attempt =
    match lsp_attempts cmds with
    | [ a ] -> a
    | [] | _ :: _ :: _ ->
        Alcotest.fail "q then l must send one symbol-lookup attempt"
  in
  Alcotest.(check string) "dispatches symbol lookup for picked name"
    "alpha lookup ask" (asked attempt.request);
  Alcotest.(check string) "routes to /api/v1/lsp/symbol-lookup"
    "/api/v1/lsp/symbol-lookup?keeper=alpha&symbol=ask"
    (Wire_infra.lsp_question_path attempt.request);
  Alcotest.(check bool) "reserves lsp_answer as Loading" true
    (Observed.is_loading m.infra.code.lsp_answer);
  Alcotest.(check bool) "Admin_only allows admin" true
    (Rbac_policy.can_fetch_get Rbac.admin_session (Cmd.Get_lsp_question attempt));
  Alcotest.(check bool) "Admin_only denies worker" false
    (Rbac_policy.can_fetch_get Rbac.worker_session (Cmd.Get_lsp_question attempt));
  Alcotest.(check bool) "Admin_only denies player" false
    (Rbac_policy.can_fetch_get Rbac.player_session (Cmd.Get_lsp_question attempt));
  (* Epoch change clears Loading, lsp_asked & exits Code_lsp_results so pane never hangs *)
  let m_epoch, _ = Update.step ~now:t0 m (Msg.Server_start_result (Ok ())) in
  Alcotest.(check bool) "leave_old_epoch clears loading lsp_answer" false
    (Observed.is_loading m_epoch.infra.code.lsp_answer);
  Alcotest.(check bool) "leave_old_epoch clears lsp_asked" true
    (Option.is_none m_epoch.infra.code.lsp_asked);
  Alcotest.(check bool) "leave_old_epoch exits Code_lsp_results" true
    (Infra_store.equal_code_right_mode m_epoch.infra.code.right_mode
       Infra_store.Code_file);
  Alcotest.(check bool) "leave_old_epoch invalidates old attempt" false
    (Infra_store.lsp_attempt_is_current attempt m_epoch.infra);
  let m_late, _ =
    Update.step ~now:t0 m_epoch
      (Msg.Http_reply
         { epoch = m.epoch; reply = looked_up attempt sample_lookup_result })
  in
  Alcotest.(check bool) "old-epoch symbol lookup reply is dropped" false
    (Observed.is_value m_late.infra.code.lsp_answer)

let test_symbol_lookup_rows_select_jump_and_staleness () =
  let m = file_model (Wire_infra.Ws_keeper "alpha") in
  let m, _ = step m (char_key "q") in
  let m, cmds1 = step m (char_key "l") in
  let first =
    match lsp_attempts cmds1 with
    | [ a ] -> a
    | [] | _ :: _ :: _ -> Alcotest.fail "expected first attempt"
  in
  let m, _ = step m (char_key "q") in
  let m, cmds2 = step m (char_key "l") in
  let latest =
    match lsp_attempts cmds2 with
    | [ a ] -> a
    | [] | _ :: _ :: _ -> Alcotest.fail "expected second attempt"
  in
  let m, _ = reply m (looked_up first sample_lookup_result) in
  Alcotest.(check bool) "earlier generation symbol lookup reply dropped" false
    (Observed.is_value m.infra.code.lsp_answer);
  let m, _ = reply m (looked_up latest sample_lookup_result) in
  Alcotest.(check bool) "latest generation symbol lookup lands" true
    (Observed.is_value m.infra.code.lsp_answer);
  let rows = Infra_store.lsp_symbol_lookup_rows m.infra in
  Alcotest.(check int) "flattens 1 definition + 3 other_places lines" 4
    (List.length rows);
  (* Index 0 jumps to definition path:line *)
  let m_def, cmds_def = step m (key Keymap.Input.Enter) in
  Alcotest.(check (list string)) "Enter on def row opens lib/def.ml"
    [ "lib/def.ml" ] (file_reads cmds_def);
  Alcotest.(check (option (pair string int))) "jumps to definition line 14"
    (Some ("lib/def.ml", 14)) m_def.infra.code.pending_jump_line;
  Alcotest.(check int) "cursor placed on 0-based line 13" 13
    m_def.infra.code.file_cursor_line;
  (* Down x2 selects lib/use1.ml:9 and Enter jumps directly there *)
  let m, _ = step m (key Keymap.Input.Down) in
  let m, _ = step m (key Keymap.Input.Down) in
  Alcotest.(check int) "Down x2 selects row 2" 2 m.infra.code.lsp_selected_index;
  let m_ref, cmds_ref = step m (key Keymap.Input.Enter) in
  Alcotest.(check (list string)) "Enter on other_place opens lib/use1.ml"
    [ "lib/use1.ml" ] (file_reads cmds_ref);
  Alcotest.(check (option (pair string int))) "jumps to line 9"
    (Some ("lib/use1.ml", 9)) m_ref.infra.code.pending_jump_line;
  Alcotest.(check int) "cursor placed on 0-based line 8" 8
    m_ref.infra.code.file_cursor_line

let test_symbol_lookup_503_sandbox_not_running () =
  let m = file_model (Wire_infra.Ws_keeper "alpha") in
  let m, _ = step m (char_key "q") in
  let m, cmds1 = step m (char_key "l") in
  let first =
    match lsp_attempts cmds1 with
    | [ a ] -> a
    | [] | _ :: _ :: _ -> Alcotest.fail "expected first attempt"
  in
  let m, _ = step m (char_key "q") in
  let m, cmds2 = step m (char_key "l") in
  let latest =
    match lsp_attempts cmds2 with
    | [ a ] -> a
    | [] | _ :: _ :: _ -> Alcotest.fail "expected second attempt"
  in
  (* Stale 503 ignored *)
  let m, _ = reply m (sandbox_not_running first) in
  Alcotest.(check bool) "stale 503 sandbox_not_running ignored" false
    (Observed.is_failed m.infra.code.lsp_answer);
  (* Current 503 becomes non-retryable Observed.Sandbox_not_running refusal *)
  let m, _ = reply m (sandbox_not_running latest) in
  Alcotest.(check bool) "current 503 settles as failed" true
    (Observed.is_failed m.infra.code.lsp_answer);
  match Observed.read_failure m.infra.code.lsp_answer with
  | None -> Alcotest.fail "expected failure record"
  | Some failure -> (
      Alcotest.(check bool) "503 sandbox_not_running is non-retryable" false
        failure.retryable;
      (match failure.server_refusal with
      | Some (Observed.Sandbox_not_running, _) -> ()
      | Some ((Observed.Workspace_precondition | Observed.Server_starting _), _)
      | None ->
          Alcotest.fail "expected Observed.Sandbox_not_running refusal");
      match Observed.refusal_notice failure with
      | None -> Alcotest.fail "expected localized refusal notice"
      | Some notice ->
          Alcotest.(check string) "Korean no-boot notice"
            "Keeper 샌드박스가 실행 중이 아닙니다 · 중지된 VM을 자동 부팅하지 않음"
            (Say.resolve Say.Lang_ko notice);
          Alcotest.(check string) "English no-boot notice"
            "Keeper sandbox is not running · stopped VMs are not auto-booted"
            (Say.resolve Say.Lang_en notice))

let test_q_then_l_outside_keeper_tree_asks_nothing () =
  let m = file_model Wire_infra.Ws_project in
  let m, _ = step m (char_key "q") in
  let _, cmds = step m (char_key "l") in
  Alcotest.(check int) "no symbol lookup outside keeper tree" 0
    (List.length (lsp_questions cmds))

let test_admin_switch_and_epoch_clear_completed_lsp_and_repo_activity () =
  let repo : Wire_infra.repository =
    {
      id = "repo-masc";
      name = "masc";
      url = "https://example.com/masc.git";
      resolved_local_path = "/srv/repos/masc";
      default_branch = Some "main";
      status = Wire_infra.Repo_active;
      keepers = [ "alpha" ];
      auto_sync = false;
      pulls = Wire_infra.Pulls_not_read;
    }
  in
  let m = file_model (Wire_infra.Ws_keeper "alpha") in
  let m =
    {
      m with
      infra =
        m.infra
        |> Infra_store.apply_repositories ~observed_at:t0
             {
               repositories = [ repo ];
               reader_problem = None;
               repositories_error = None;
             }
        |> Infra_store.apply_repo_activity ~repo_id:"repo-masc" ~observed_at:t0
             {
               window_hours = 24.0;
               changes = [];
               incomplete = 0;
               unattributed = 0;
             };
    }
  in
  let m, _ = step m (char_key "q") in
  let m, cmds = step m (char_key "l") in
  let attempt =
    match lsp_attempts cmds with
    | [ a ] -> a
    | [] | _ :: _ :: _ -> Alcotest.fail "expected symbol lookup attempt"
  in
  let m_done, _ = reply m (looked_up attempt sample_lookup_result) in
  Alcotest.(check bool) "completed symbol lookup is populated" true
    (Observed.is_value m_done.infra.code.lsp_answer);
  Alcotest.(check bool) "repo_activity is populated" true
    (Option.is_some m_done.infra.repo_activity);
  (* Admin A -> Admin B session switch purges both LSP results and repo_activity *)
  let other_admin =
    Rbac.Signed_in
      {
        principal = { Rbac.kind = Rbac.Human; id = "other-admin" };
        role = Rbac.Admin;
        binding = { Rbac.kind = Rbac.Session; id = "sess-other" };
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let m_other, _ =
    Update_session.apply_auth_session_transition ~now:t0
      ~next_session:other_admin m_done
  in
  Alcotest.(check bool) "Admin B does not see Admin A symbol lookup" false
    (Observed.is_value m_other.infra.code.lsp_answer);
  Alcotest.(check bool) "Admin B clears lsp_asked" true
    (Option.is_none m_other.infra.code.lsp_asked);
  Alcotest.(check bool) "Admin B exits Code_lsp_results" true
    (Infra_store.equal_code_right_mode m_other.infra.code.right_mode
       Infra_store.Code_file);
  Alcotest.(check bool) "Admin B clears repo_activity" true
    (Option.is_none m_other.infra.repo_activity);
  Alcotest.(check bool) "Admin A attempt is invalidated" false
    (Infra_store.lsp_attempt_is_current attempt m_other.infra);
  (* Epoch change also clears completed symbol lookup results cleanly *)
  let m_epoch, _ =
    Update.step ~now:t0 m_done (Msg.Server_start_result (Ok ()))
  in
  Alcotest.(check bool) "leave_old_epoch clears completed lsp_answer" false
    (Observed.is_value m_epoch.infra.code.lsp_answer);
  Alcotest.(check bool) "leave_old_epoch clears completed lsp_asked" true
    (Option.is_none m_epoch.infra.code.lsp_asked);
  Alcotest.(check bool) "leave_old_epoch exits Code_lsp_results" true
    (Infra_store.equal_code_right_mode m_epoch.infra.code.right_mode
       Infra_store.Code_file);
  Alcotest.(check bool) "leave_old_epoch invalidates completed attempt" false
    (Infra_store.lsp_attempt_is_current attempt m_epoch.infra)

let () =
  Alcotest.run "code_lsp_results"
    [
      ( "store",
        [
          Alcotest.test_case "asking shows the pane empty" `Quick
            test_asking_shows_the_pane_empty;
          Alcotest.test_case "only the last question fills the pane" `Quick
            test_only_the_last_question_fills_the_pane;
          Alcotest.test_case "repeated questions reject earlier outcomes" `Quick
            test_repeated_question_ignores_both_earlier_outcomes;
          Alcotest.test_case "demotion clears the admin result" `Quick
            test_demotion_clears_admin_result;
          Alcotest.test_case "enter opens a place in the tree" `Quick
            test_enter_opens_a_place_in_the_tree;
          Alcotest.test_case "enter only shows a place outside the tree" `Quick
            test_enter_only_shows_a_place_outside_the_tree;
        ] );
      ( "what a reading is of",
        [
          Alcotest.test_case "a reading of another tree or file is not shown" `Quick
            test_a_reading_is_shown_only_where_it_was_made;
          Alcotest.test_case "the cursor waits for the file being read" `Quick
            test_the_cursor_waits_for_the_file_being_read;
        ] );
      ( "name picker",
        [
          Alcotest.test_case "names on a line" `Quick test_names_on_a_line;
          Alcotest.test_case "q then d asks about the picked name" `Quick
            test_q_then_d_asks_about_the_picked_name;
          Alcotest.test_case "repeated picker questions reject old success and failure" `Quick
            test_picker_attempts_reject_stale_answers;
          Alcotest.test_case "q outside a Keeper tree lists nothing" `Quick
            test_q_outside_a_keeper_tree_lists_nothing;
          Alcotest.test_case "file refresh invalidates the old name picker" `Quick
            test_file_refresh_closes_a_picker_from_the_old_revision;
          Alcotest.test_case "Esc closes the list and r keeps its meaning" `Quick
            test_esc_closes_the_list_and_r_keeps_its_meaning;
        ] );
      ( "outline",
        [
          Alcotest.test_case "o asks for the open file's outline" `Quick
            test_o_asks_for_the_open_files_outline;
          Alcotest.test_case "o outside a Keeper tree asks nothing" `Quick
            test_o_outside_a_keeper_tree_asks_nothing;
          Alcotest.test_case "symbols select and Enter jumps" `Quick
            test_outline_symbols_select_and_jump;
          Alcotest.test_case "an empty outline is an answer" `Quick
            test_an_empty_outline_is_an_answer;
          Alcotest.test_case "an outline for an earlier ask is dropped" `Quick
            test_an_outline_for_an_earlier_ask_is_dropped;
        ] );
      ( "symbol lookup (rg+ctags)",
        [
          Alcotest.test_case "q then l dispatches symbol-lookup, reserves loading & honors RBAC/epoch"
            `Quick test_q_then_l_dispatches_symbol_lookup_and_reserves_loading;
          Alcotest.test_case "flattened definitions + other_places select, jump & drop stale"
            `Quick test_symbol_lookup_rows_select_jump_and_staleness;
          Alcotest.test_case "503 workspace_sandbox_not_running renders non-retryable no-boot refusal"
            `Quick test_symbol_lookup_503_sandbox_not_running;
          Alcotest.test_case "q then l outside Keeper tree asks nothing" `Quick
            test_q_then_l_outside_keeper_tree_asks_nothing;
          Alcotest.test_case
            "Admin-to-Admin switch & leave_old_epoch clear completed LSP and repo_activity"
            `Quick
            test_admin_switch_and_epoch_clear_completed_lsp_and_repo_activity;
        ] );
    ]
