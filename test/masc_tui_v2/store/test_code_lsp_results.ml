(** Infra › Code › language-server results: only the question last asked
    fills the pane, Up and Down select a place, and Enter opens a place in
    the Keeper's tree but only shows one outside it. *)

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

let request ?(symbol = "run") () : Wire_infra.lsp_request =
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
    ]
