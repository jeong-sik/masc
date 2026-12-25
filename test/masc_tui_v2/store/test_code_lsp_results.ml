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
    (Cmd.flatten cmds)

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
    (Cmd.flatten cmds)

let lsp_questions cmds = List.map (fun (a : Wire_infra.lsp_attempt) -> a.request) (lsp_attempts cmds)

let asked = function
  | Wire_infra.Lsp_at (r : Wire_infra.lsp_request) ->
      Printf.sprintf "%s %s %s %d %s %d" r.keeper
        (Wire_infra.lsp_question_to_string r.question) r.path r.line r.symbol r.occurrence
  | Wire_infra.Lsp_outline { keeper; path } -> Printf.sprintf "%s outline %s" keeper path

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
    ]
