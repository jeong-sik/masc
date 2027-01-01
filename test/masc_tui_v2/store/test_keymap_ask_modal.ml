open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture

let mk_many_choice_ask () : Wire_approvals.ask_row =
  {
    ask_id = "ask-many";
    keeper = "alpha";
    asked_at = 1710000020.0;
    context = None;
    questions =
      [
        {
          question_id = "q-many";
          header = "Select Region";
          prompt = "Pick one of 8 target regions:";
          mode = Wire_approvals.Ask_single;
          allow_free_text = false;
          free_text_hint = None;
          choices =
            List.init 8 (fun i ->
                mk_ask_choice
                  (Printf.sprintf "r-%d" (i + 1))
                  (Printf.sprintf "Region %d" (i + 1)));
        };
      ];
    resolution = Wire_approvals.Ask_open;
    viewer_can_answer = true;
  }

let find_ask_post cmds =
  List.find_map
    (function
      | Cmd.Http_post { req = Cmd.Post_ask_answer { keeper; ask_id; answers; _ }; _ }
        ->
          Some (keeper, ask_id, answers)
      | _ -> None)
    cmds

let m_with_asks asks =
  let base = populated_model () in
  {
    base with
    nav = { base.nav with workspace = Nav.Pulse; overlay = None; inspector = None };
    work =
      Work_store.empty
      |> Work_store.apply_asks ~observed_at:t0 asks;
  }
  |> Model.rebuild_attention

let questions generation result (m : Model.t) =
  fst (Update.step ~now:t0 m
    (Msg.Http_reply { epoch = m.epoch; reply = Msg.Reply_asks (generation, result) }))

let test_part1_ask_modal_and_honest_surfaces () =
  let single_ask = mk_single_ask () in
  let m0 = m_with_asks [ single_ask ] in

  (* 1. Y (Fast_approve_top) on Ask opens Ask_answer modal, NEVER blindly submits choice 1 *)
  let m_y, cmds_y = step m0 (char_key ~shift:true "Y") in
  Alcotest.(check bool) "Y on Ask opens Nav.Ask_answer modal" true
    (Option.equal Nav.equal_overlay m_y.nav.overlay (Some Nav.Ask_answer));
  Alcotest.(check bool) "Y on Ask emits ZERO Post_ask_answer" false
    (Option.is_some (find_ask_post cmds_y));

  (* 2. Alt+Y from focused composer opens Ask modal while preserving composer draft *)
  let m_comp =
    {
      m0 with
      drafts =
        m0.drafts
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_focus true
        |> Drafts.insert_text "keep my draft";
    }
  in
  let m_alty, cmds_alty = step m_comp (char_key ~alt:true "y") in
  Alcotest.(check bool) "Alt+Y from composer opens Nav.Ask_answer" true
    (Option.equal Nav.equal_overlay m_alty.nav.overlay (Some Nav.Ask_answer));
  Alcotest.(check bool) "Alt+Y emits ZERO Post_ask_answer" false
    (Option.is_some (find_ask_post cmds_alty));
  let m_alty_esc, _ = step m_alty (mk_key Keymap.Input.Escape) in
  Alcotest.(check string) "Esc closes Ask modal preserving composer draft"
    "keep my draft" (Drafts.current_draft m_alty_esc.drafts).text;

  (* 3. J (Teleport_blocked) on Ask jumps to Work > Inbox focused on Ask AND opens modal;
     Esc lands cleanly on that Ask in Work > Inbox *)
  let m_j, _ = step m0 (char_key ~shift:true "J") in
  Alcotest.(check bool) "J on Ask navigates to Work > Inbox" true
    (Nav.equal_workspace m_j.nav.workspace Nav.Work
     && Nav.equal_work_tab m_j.work.active_tab Nav.Work_inbox);
  Alcotest.(check bool) "J on Ask opens Nav.Ask_answer immediately" true
    (Option.equal Nav.equal_overlay m_j.nav.overlay (Some Nav.Ask_answer));
  let m_j_esc, _ = step m_j (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc after J leaves user on Work > Inbox with modal closed"
    true
    (Option.is_none m_j_esc.nav.overlay
     && Nav.equal_workspace m_j_esc.nav.workspace Nav.Work
     && Nav.equal_work_tab m_j_esc.work.active_tab Nav.Work_inbox);

  (* 4. Enter on Ask in Work > Inbox opens Ask modal; 'C' jumps to Keeper_chat *)
  let m_inb_enter, _ = step m_j_esc (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Work > Inbox Enter on Ask opens Ask_answer modal" true
    (Option.equal Nav.equal_overlay m_inb_enter.nav.overlay (Some Nav.Ask_answer));
  let m_modal_chat, _ = step m_inb_enter (char_key ~shift:true "C") in
  Alcotest.(check bool) "Ask modal 'C' jumps to Keepers > Chat" true
    (Option.is_none m_modal_chat.nav.overlay
     && Option.is_none (Model.active_inspector m_modal_chat)
     && Nav.equal_workspace m_modal_chat.nav.workspace Nav.Keepers
     && Option.equal String.equal (Model.selected_keeper_name m_modal_chat)
          (Some "alpha")
     && Nav.equal_keeper_tab m_modal_chat.fleet.keeper_dive_tab Nav.Keeper_chat
     && Option.is_some m_modal_chat.ask_modal);
  let m_inb_chat, _ = step m_j_esc (char_key ~shift:true "C") in
  Alcotest.(check bool) "Work > Inbox 'C' on Ask jumps to Keepers > Chat" true
    (Option.is_none (Model.active_inspector m_inb_chat)
     && Nav.equal_workspace m_inb_chat.nav.workspace Nav.Keepers
     && Option.equal String.equal (Model.selected_keeper_name m_inb_chat)
          (Some "alpha")
     && Nav.equal_keeper_tab m_inb_chat.fleet.keeper_dive_tab Nav.Keeper_chat);

  (* 5. Quick-pick letter + Enter inside Ask modal sets submitting=true until HTTP Ok ack *)
  let m_pick_b, cmds_b = step m_y (char_key "b") in
  Alcotest.(check bool) "Quick-pick 'b' selects without premature submit" false
    (Option.is_some (find_ask_post cmds_b));
  let m_sub1, cmds_sub1 = step m_pick_b (mk_key Keymap.Input.Enter) in
  (match find_ask_post cmds_sub1 with
  | Some (_, ask_id, answers) ->
      Alcotest.(check string) "single ask_id" "ask-single-1" ask_id;
      Alcotest.(check bool) "choice #2 (full) submitted" true
        (answers = [ ("q-deploy", Wire_approvals.Ask_chose [ "full" ]) ])
  | None -> Alcotest.fail "expected Post_ask_answer on Enter after quick-pick");
  Alcotest.(check bool) "Ask marked in-flight after modal submit" true
    (Attention.is_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-single-1") m_sub1.attention);
  Alcotest.(check bool) "Ask modal stays open with submitting=true until HTTP ack"
    true
    (Option.equal Nav.equal_overlay m_sub1.nav.overlay (Some Nav.Ask_answer)
     &&
     match m_sub1.ask_modal with
     | Some am -> am.submitting && Option.is_none am.error
     | None -> false);
  let m_sub1_ok, _ =
    Update.step ~now:t0 m_sub1
      (Msg.Http_reply
         {
           epoch = m_sub1.epoch;
           reply =
             Msg.Reply_work_mutation
               {
                 label = Say.literal "Ask answered";
                 attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-single-1");
                 decision_kind = Some Work_store.Decision_ask_answered;
                 target_id = Some "ask-single-1";
                 keeper = Some "alpha";
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool) "HTTP Ok ack closes Ask modal cleanly" true
    (Option.is_none m_sub1_ok.nav.overlay && Option.is_none m_sub1_ok.ask_modal);

  (* 6. Multi-question Ask: Work > Inbox 'a' opens modal pre-selected (no blind partial POST!) *)
  let mq_ask = mk_multi_question_ask () in
  let m_mq0 = m_with_asks [ mq_ask ] in
  let m_mq_inb =
    {
      m_mq0 with
      nav = { m_mq0.nav with workspace = Nav.Work; pane_index = 1 };
      work = Work_store.set_tab Nav.Work_inbox m_mq0.work;
    }
  in
  let m_mq_a, cmds_mq_a = step m_mq_inb (char_key "a") in
  Alcotest.(check bool) "Multi-question Inbox 'a' opens Ask modal (not partial POST)"
    true
    (Option.equal Nav.equal_overlay m_mq_a.nav.overlay (Some Nav.Ask_answer)
     && Option.is_none (find_ask_post cmds_mq_a));
  (* Ctrl+Enter when Q2 & Q3 unanswered jumps to Q2 (index 1) and emits 0 POSTs *)
  let m_mq_ce, cmds_mq_ce = step m_mq_a (mk_key ~ctrl:true Keymap.Input.Enter) in
  Alcotest.(check bool) "Incomplete Ctrl+Enter emits 0 POSTs" false
    (Option.is_some (find_ask_post cmds_mq_ce));
  Alcotest.(check int) "Incomplete Ctrl+Enter jumps to first unanswered Q2 (idx 1)" 1
    (match m_mq_ce.ask_modal with Some am -> am.question_idx | None -> -1);

  (* 7. Multi-select (Q2): Enter with 0 selected toggles first choice (never submits []),
     Space toggles multiple choices preserving canonical order *)
  let m_ms1, cmds_ms1 = step m_mq_ce (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Multi-select Enter with 0 toggled never submits empty" false
    (Option.is_some (find_ask_post cmds_ms1));
  Alcotest.(check int) "Multi-select Enter with 0 toggled stays on Q2" 1
    (match m_ms1.ask_modal with Some am -> am.question_idx | None -> -1);
  let m_ms2, _ =
    step_keys m_ms1
      [ mk_key Keymap.Input.Down; mk_key Keymap.Input.Down; char_key " " ]
  in
  (* Now 'lint' (0) and 'smoke' (2) are selected; pressing Enter advances to Q3 *)
  let m_q3, _ = step m_ms2 (mk_key Keymap.Input.Enter) in
  Alcotest.(check int) "Multi-select Enter with >=1 toggled advances to Q3 (idx 2)" 2
    (match m_q3.ask_modal with Some am -> am.question_idx | None -> -1);

  (* 8. UTF-8 Korean Free-text on Q3 + digits 7/8/9/0 never open overlays + Esc preserves draft *)
  let m_ft0, _ = step m_q3 (char_key "i") in
  Alcotest.(check bool) "'i' enters editing_free_text on Q3" true
    (match m_ft0.ask_modal with Some am -> am.editing_free_text | None -> false);
  let m_ft1, _ =
    step_keys m_ft0
      [
        char_key "한";
        char_key "글";
        char_key "7";
        char_key "8";
        char_key "9";
        char_key "0";
        mk_key Keymap.Input.Left;
        mk_key Keymap.Input.Backspace;
      ]
  in
  Alcotest.(check bool) "Digits 7/8/9/0 inside Ask free-text keep Ask_answer overlay"
    true
    (Option.equal Nav.equal_overlay m_ft1.nav.overlay (Some Nav.Ask_answer));
  (* Esc exits free-text editing while preserving typed draft *)
  let m_ft_esc, _ = step m_ft1 (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool) "Esc exits free-text editing without closing modal" true
    (Option.equal Nav.equal_overlay m_ft_esc.nav.overlay (Some Nav.Ask_answer)
     &&
     match m_ft_esc.ask_modal with
     | Some am ->
         (not am.editing_free_text)
         &&
         (match Ask_modal_draft.ask_modal_current_question am with
         | Some q ->
             String.equal
               (Ask_modal_draft.ask_question_draft_for m_ft_esc am q).free_text
               "한글780"
         | None -> false)
     | None -> false);
  (* Switch questions back and forth via '[' / ']' and Tab / Shift+Tab preserving all drafts *)
  let m_prev_q, _ = step m_ft_esc (char_key "[") in
  Alcotest.(check int) "'[' switches Q3 -> Q2" 1
    (match m_prev_q.ask_modal with Some am -> am.question_idx | None -> -1);
  let m_next_q, _ = step m_prev_q (mk_key Keymap.Input.Tab) in
  Alcotest.(check int) "Tab switches Q2 -> Q3" 2
    (match m_next_q.ask_modal with Some am -> am.question_idx | None -> -1);

  (* Ctrl+Enter now submits ALL 3 questions (Q1 choice, Q2 multi-select, Q3 UTF-8 free-text),
     keeps modal open with submitting=true, preserves ALL drafts on HTTP Error, and closes on HTTP Ok *)
  let m_all_sub, cmds_all = step m_next_q (mk_key ~ctrl:true Keymap.Input.Enter) in
  (match find_ask_post cmds_all with
  | Some (_, ask_id, answers) ->
      Alcotest.(check string) "multi-q ask_id" "ask-multi-q" ask_id;
      Alcotest.(check int) "all 3 question answers submitted" 3
        (List.length answers);
      Alcotest.(check bool) "exact answers payload" true
        (answers
         = [
             ("q1", Wire_approvals.Ask_chose [ "staging" ]);
             ("q2", Wire_approvals.Ask_chose [ "lint"; "smoke" ]);
             ("q3", Wire_approvals.Ask_wrote "한글780");
           ])
  | None -> Alcotest.fail "expected Post_ask_answer with all 3 answers");
  Alcotest.(check bool) "Multi-q submit sets submitting=true keeping modal open"
    true
    (Option.equal Nav.equal_overlay m_all_sub.nav.overlay (Some Nav.Ask_answer)
     &&
     match m_all_sub.ask_modal with Some am -> am.submitting | None -> false);
  let m_all_err, _ =
    Update.step ~now:t0 m_all_sub
      (Msg.Http_reply
         {
           epoch = m_all_sub.epoch;
           reply =
             Msg.Reply_work_mutation
               {
                 label = Say.literal "Ask answer";
                 attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-multi-q");
                 decision_kind = Some Work_store.Decision_ask_answered;
                 target_id = Some "ask-multi-q";
                 keeper = Some "alpha";
                 result = Error (Msg.Transport Health.Timeout);
               };
         })
  in
  Alcotest.(check bool)
    "HTTP POST error keeps modal open, clears submitting, surfaces error, preserves ALL 3 drafts"
    true
    (Option.equal Nav.equal_overlay m_all_err.nav.overlay (Some Nav.Ask_answer)
     && (not (Attention.is_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-multi-q") m_all_err.attention))
     &&
     match m_all_err.ask_modal with
     | Some am ->
         (not am.submitting)
         && Option.is_some am.error
         && (match Ask_modal_draft.ask_modal_build_answers m_all_err am with
            | Ok ans ->
                ans
                = [
                    ("q1", Wire_approvals.Ask_chose [ "staging" ]);
                    ("q2", Wire_approvals.Ask_chose [ "lint"; "smoke" ]);
                    ("q3", Wire_approvals.Ask_wrote "한글780");
                  ]
            | Error _ -> false)
     | None -> false);
  let retry m = step m (mk_key ~ctrl:true Keymap.Input.Enter) in
  let waiting = Ok [ mq_ask ] in
  let old = questions 0 waiting m_all_err in
  let failed = questions 1 (Error (Msg.Transport Health.Timeout)) old in
  let check_blocked label m =
    Alcotest.(check bool) label true (Option.is_none (find_ask_post (snd (retry m))))
  in
  check_blocked "no immediate retry on a timeout" m_all_err;
  check_blocked "an old list does not release the question" old;
  let noticed, _ =
    Update.step ~now:t0 old
      (Msg.Sse_event
        { epoch = old.epoch; event = Msg.Sse_observer_delivery
            { cursor = Some 1; decoded = Wire_observer.Event (Wire_observer.Approval_changed
                (Wire_observer.Keeper_asks_changed { keeper = "alpha" })) } })
  in
  check_blocked "a notice during readback keeps its response stale" (questions 1 waiting noticed);
  check_blocked "a failed list does not release the question" failed;
  check_blocked "a list without the question closes it" (questions 1 (Ok []) failed);
  let changed = { mq_ask with viewer_can_answer = false } in
  check_blocked "permission was lost in the meantime" (questions 1 (Ok [ changed ]) failed);
  let m_retry, cmds_retry = retry (questions 1 waiting failed) in
  Alcotest.(check bool) "after a fresh list retry sends the same preserved answers" true
    (Option.is_some (find_ask_post cmds_retry) && find_ask_post cmds_retry = find_ask_post cmds_all);
  let m_retry_ok, _ =
    Update.step ~now:t0 m_retry
      (Msg.Http_reply
         {
           epoch = m_retry.epoch;
           reply =
             Msg.Reply_work_mutation
               {
                 label = Say.literal "Ask answer";
                 attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-multi-q");
                 decision_kind = Some Work_store.Decision_ask_answered;
                 target_id = Some "ask-multi-q";
                 keeper = Some "alpha";
                 result = Ok ();
               };
         })
  in
  Alcotest.(check bool) "HTTP Ok after retry closes modal cleanly" true
    (Option.is_none m_retry_ok.nav.overlay && Option.is_none m_retry_ok.ask_modal);
  (* Workspace_mismatch closes ask_modal cleanly *)
  let m_wm, _ =
    Update.step ~now:t0 m_all_sub
      (Msg.Http_reply
         {
           epoch = m_all_sub.epoch;
           reply =
             Msg.Reply_work_mutation
               {
                 label = Say.literal "Ask answer";
                 attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-multi-q");
                 decision_kind = Some Work_store.Decision_ask_answered;
                 target_id = Some "ask-multi-q";
                 keeper = Some "alpha";
                 result =
                   Error
                     (Msg.Workspace_mismatch
                        {
                          expected_instance = Some "inst-a";
                          observed_instance = Some "inst-b";
                          observed_workspace_sha256 = None;
                          message = "switched workspace";
                        });
               };
         })
  in
  Alcotest.(check bool) "Workspace_mismatch closes Ask modal cleanly" true
    (Option.is_none m_wm.nav.overlay && Option.is_none m_wm.ask_modal);

  (* 9. N (Fast_deny_top) skips ALL 3 questions in a multi-question Ask *)
  let m_skip_all, cmds_skip_all = step m_mq0 (char_key ~shift:true "N") in
  (match find_ask_post cmds_skip_all with
  | Some (_, _, answers) ->
      Alcotest.(check int) "N skips all 3 questions" 3 (List.length answers);
      Alcotest.(check bool) "all answers are Ask_skipped" true
        (List.for_all
           (fun (_, r) -> r = Wire_approvals.Ask_skipped)
           answers)
  | None -> Alcotest.fail "expected Post_ask_answer skipping all questions");
  Alcotest.(check bool) "N marks ask in-flight" true
    (Attention.is_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-multi-q") m_skip_all.attention);

  (* 10. Live Status Guard: closed or in-flight Ask disables submission *)
  let m_closed =
    {
      m_pick_b with
      work = Work_store.apply_asks ~observed_at:t0 [] m_pick_b.work;
    }
    |> Model.rebuild_attention
  in
  let selected = match m_pick_b.ask_modal with
    | Some modal -> modal
    | None -> Alcotest.fail "expected the chosen question"
  in
  Alcotest.(check bool) "ask_live_status = Ask_live_closed when removed" true
    (Ask_modal_draft.equal_ask_live_status
       (Ask_modal_draft.ask_live_status m_closed selected)
       Model.Ask_live_closed);
  let _, cmds_closed = step m_closed (mk_key ~ctrl:true Keymap.Input.Enter) in
  Alcotest.(check bool) "Closed Ask refuses submission (0 POSTs)" false
    (Option.is_some (find_ask_post cmds_closed));
  let m_inflight =
    {
      m_pick_b with
      attention = Attention.mark_in_flight ~id:(Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-single-1") m_pick_b.attention;
    }
  in
  Alcotest.(check bool) "ask_live_status = Ask_live_in_flight" true
    (Ask_modal_draft.equal_ask_live_status
       (Ask_modal_draft.ask_live_status m_inflight selected)
       Model.Ask_live_in_flight);
  let _, cmds_inf = step m_inflight (mk_key ~ctrl:true Keymap.Input.Enter) in
  Alcotest.(check bool) "In-flight Ask refuses duplicate submission (0 POSTs)" false
    (Option.is_some (find_ask_post cmds_inf));

  (* 11. >4 choices (8 choices) + EVERY letter in Ask_modal_draft.ask_choice_letters selects exact index
     (zero collision with 'g' / 'i' / 'j' / 'k') *)
  Alcotest.(check bool) "'g' is NOT in Ask_modal_draft.ask_choice_letters" false
    (String.contains Ask_modal_draft.ask_choice_letters 'g');
  let n_letters = String.length Ask_modal_draft.ask_choice_letters in
  let full_alpha_ask : Wire_approvals.ask_row =
    {
      ask_id = "ask-all-letters";
      keeper = "alpha";
      asked_at = 1710000030.0;
      context = Some (String.concat "\n" (List.init 10 (fun i -> Printf.sprintf "Context line %d with detail." i)));
      questions =
        [
          {
            question_id = "q-alpha";
            header = "All Hotkeys";
            prompt = "Pick any choice by its advertised hotkey letter:";
            mode = Wire_approvals.Ask_single;
            allow_free_text = false;
            free_text_hint = None;
            choices =
              List.init n_letters (fun i ->
                  mk_ask_choice
                    (Printf.sprintf "ch-%02d" i)
                    (Printf.sprintf "Choice %02d" i));
          };
        ];
      resolution = Wire_approvals.Ask_open;
      viewer_can_answer = true;
    }
  in
  let m_alpha0 = m_with_asks [ full_alpha_ask ] in
  let m_alpha_open, _ = step m_alpha0 (char_key ~shift:true "Y") in
  for idx = 0 to n_letters - 1 do
    let ch_s = String.make 1 Ask_modal_draft.ask_choice_letters.[idx] in
    let m_sel, _ = step m_alpha_open (char_key ch_s) in
    match m_sel.ask_modal with
    | Some am ->
        Alcotest.(check int)
          (Printf.sprintf "hotkey '%s' moves cursor to choice index %d" ch_s idx)
          idx am.cursor;
        let q = List.hd full_alpha_ask.questions in
        Alcotest.(check bool)
          (Printf.sprintf "hotkey '%s' selects ch-%02d" ch_s idx)
          true
          (Ask_modal_draft.ask_question_response m_sel am q
           = Some (Wire_approvals.Ask_chose [ Printf.sprintf "ch-%02d" idx ]))
    | None -> Alcotest.fail "expected ask_modal open"
  done;
  (* Pressing 'g' moves cursor to 0 (Move Home) without colliding with any advertised choice letter *)
  let m_at_10, _ = step m_alpha_open (char_key (String.make 1 Ask_modal_draft.ask_choice_letters.[10])) in
  let m_g_home, _ = step m_at_10 (char_key "g") in
  Alcotest.(check int) "'g' in Ask modal jumps cursor to 0 (Move Home)" 0
    (match m_g_home.ask_modal with Some am -> am.cursor | None -> -1);
  (* Prompt scroll J / K works and clamps cleanly *)
  let m_pj, _ = step m_alpha_open (char_key ~shift:true "J") in
  Alcotest.(check bool) "'J' increments prompt_scroll on overflowing prompt" true
    (match m_pj.ask_modal with Some am -> am.prompt_scroll > 0 | None -> false);
  let m_pk, _ = step m_pj (char_key ~shift:true "K") in
  Alcotest.(check int) "'K' decrements prompt_scroll back to 0" 0
    (match m_pk.ask_modal with Some am -> am.prompt_scroll | None -> -1);

  let m_many = m_with_asks [ mk_many_choice_ask () ] in
  let m_many_open, _ = step m_many (char_key ~shift:true "Y") in
  let m_many_c7, _ =
    step_keys m_many_open (List.init 6 (fun _ -> mk_key Keymap.Input.Down))
  in
  let _, cmds_c7 = step m_many_c7 (mk_key Keymap.Input.Enter) in
  match find_ask_post cmds_c7 with
  | Some (_, _, answers) ->
      Alcotest.(check bool) "choice #7 (r-7) reachable and submitted" true
        (answers = [ ("q-many", Wire_approvals.Ask_chose [ "r-7" ]) ])
  | None -> Alcotest.fail "expected Post_ask_answer for choice #7"

(* From here on each case looks at the answers that [Ctrl+Enter] sends, or at the
   answers the model keeps. *)

let press m keys = fst (step_keys m keys)
let escape = mk_key Keymap.Input.Escape
let ctrl_enter = mk_key ~ctrl:true Keymap.Input.Enter

(* [Alt+Y] opens the question that waits, also where a text field has the focus. *)
let open_ask m = press m [ char_key ~alt:true "y" ]

let write text =
  (char_key "i" :: List.init (String.length text) (fun i -> char_key (String.make 1 text.[i])))
  @ [ escape ]

let answers =
  let response ppf = function
    | Wire_approvals.Ask_chose ids ->
        Format.fprintf ppf "chose %s" (String.concat "+" ids)
    | Wire_approvals.Ask_wrote text -> Format.fprintf ppf "wrote %S" text
    | Wire_approvals.Ask_skipped -> Format.pp_print_string ppf "skipped"
  in
  Alcotest.(option (list (pair string (testable response ( = )))))

let check_sent label expected m =
  let sent =
    Option.map (fun (_, _, sent) -> sent) (find_ask_post (snd (step m ctrl_enter)))
  in
  Alcotest.check answers label expected sent

(* A choice, two choices and a text. *)
let unsent_answers =
  [ ("q1", Wire_approvals.Ask_chose [ "prod" ])
  ; ("q2", Wire_approvals.Ask_chose [ "lint"; "smoke" ])
  ; ("q3", Wire_approvals.Ask_wrote "after 6")
  ]

let with_unsent_answers () =
  press
    (open_ask (m_with_asks [ mk_multi_question_ask () ]))
    ([ char_key "b"; char_key "]"; char_key "a"; char_key "c"; char_key "]" ]
     @ write "after 6")

let ask_answer_reply result (m : Model.t) =
  fst
    (Update.step ~now:t0 m
       (Msg.Http_reply
          { epoch = m.epoch
          ; reply =
              Msg.Reply_work_mutation
                { label = Say.literal "Ask answer"
                ; attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id:"ask-multi-q")
                ; decision_kind = Some Work_store.Decision_ask_answered
                ; target_id = Some "ask-multi-q"
                ; keeper = Some "alpha"
                ; result
                }
          }))

let signed_in session m =
  fst (Update_session.apply_auth_session_transition ~now:t0 ~next_session:session m)

let server_goes_away_and_comes_back m =
  let health result (m : Model.t) =
    fst
      (Update.step ~now:t0 m (Msg.Server_health_result { epoch = m.epoch; result }))
  in
  let running =
    match
      Wire_common.decode_server_health
        (`Assoc
           [ ("server", `String "masc")
           ; ("version", `String "fixture")
           ; ("account_mode", `String "multi_account")
           ; ("ready", `Bool true)
           ])
    with
    | Ok health -> health
    | Error detail -> Alcotest.fail detail
  in
  m
  |> health
       (Error (Msg.startup_probe_error (Msg.Transport Health.Connect_refused)))
  |> health (Ok running)
  |> signed_in Rbac.admin_session

let test_answers_outlive_their_window () =
  List.iter
    (fun (label, close) ->
      let closed : Model.t = close (with_unsent_answers ()) in
      Alcotest.(check bool) (label ^ " closed the window") false
        (Option.equal Nav.equal_overlay closed.nav.overlay (Some Nav.Ask_answer));
      check_sent label (Some unsent_answers) (open_ask closed))
    [ ("[Esc]", fun m -> press m [ escape ])
    ; ("the palette", fun m -> press m [ char_key ~ctrl:true "k"; escape ])
    ; ("the way to the chat", fun m -> press m [ char_key ~shift:true "C" ])
    ; ("a server that went away", server_goes_away_and_comes_back)
    ; ( "an answer that failed after its window closed"
      , fun m ->
          press m [ ctrl_enter; escape ]
          |> ask_answer_reply (Error (Msg.Transport Health.Timeout))
          |> questions 1 (Ok [ mk_multi_question_ask () ]) )
    ]

let test_answers_go_when_they_are_over () =
  let check_none label (m : Model.t) =
    Alcotest.(check bool) label true (Model.Ask_draft_map.is_empty m.ask_drafts)
  in
  check_none "the server has them"
    (press (with_unsent_answers ()) [ ctrl_enter; escape ]
     |> ask_answer_reply (Ok ()));
  let another_admin =
    Rbac.Signed_in
      { principal = { kind = Rbac.Human; id = "another-admin" }
      ; role = Rbac.Admin
      ; binding = { kind = Rbac.Session; id = "another-session" }
      ; auth_methods = Rbac.default_auth_methods
      }
  in
  check_none "another person signs in"
    (signed_in another_admin (with_unsent_answers ()))

(* An Add-on names its questions itself, so its name can be one a Keeper has. *)
let test_a_question_of_the_same_name_is_another_question () =
  let ask = mk_single_ask ~ask_id:"setup" () in
  let addon_ask : Wire_lane_addons.lane_addon_ask_row =
    { declaration_id = "decl-browser"
    ; title = "Browser"
    ; ask_id = ask.ask_id
    ; asked_at = ask.asked_at
    ; context = None
    ; study = None
    ; study_notes = []
    ; asked_for = None
    ; questions = ask.questions
    ; resolution = Wire_approvals.Ask_open
    }
  in
  let ready (m : Model.t) =
    Option.bind m.ask_modal (fun modal ->
        Result.to_option (Ask_modal_draft.ask_modal_build_answers m modal))
  in
  let answered = press (open_ask (m_with_asks [ ask ])) [ char_key "b"; escape ] in
  Alcotest.check answers "the Add-on's question has no answer" None
    (ready
       (Ask_modal_draft.ask_modal_open answered
          (Ask_modal_draft.ask_modal_for_lane_addon ~lang:answered.lang addon_ask)));
  Alcotest.check answers "the Keeper's question has its own"
    (Some [ ("q-deploy", Wire_approvals.Ask_chose [ "full" ]) ])
    (ready (open_ask answered))

let test_same_id_different_keepers () =
  let alpha = mk_multi_question_ask () in
  let beta = { alpha with keeper = "beta" } in
  let both = m_with_asks [ alpha; beta ] in
  Alcotest.(check int) "both requests are listed" 2 (List.length both.attention.items);
  let replace (m : Model.t) asks =
    { m with work = Work_store.apply_asks ~observed_at:t0 asks m.work }
    |> Model.rebuild_attention
  in
  let original = with_unsent_answers () in
  let swapped = replace original [ beta ] in
  check_sent "beta does not keep alpha open" None swapped;
  let beta_window =
    Ask_modal_draft.ask_modal_open swapped (Ask_modal_draft.ask_modal_for beta)
  in
  check_sent "alpha's draft was not copied to beta" None beta_window;
  let beta_written =
    press beta_window
      ([ char_key "b"; char_key "]"; char_key "a"; char_key "c"; char_key "]" ]
       @ write "later")
  in
  let reply = ask_answer_reply (Ok ()) beta_written in
  let submission m = find_ask_post (snd (step m ctrl_enter)) in
  (match submission reply with
   | Some (keeper, id, sent) ->
       Alcotest.(check (pair string string)) "only beta's answer remains"
         ("beta", beta.ask_id) (keeper, id);
       Alcotest.check answers "the late answer left beta's words alone"
         (Some [ "q1", Wire_approvals.Ask_chose [ "prod" ];
                 "q2", Wire_approvals.Ask_chose [ "lint"; "smoke" ];
                 "q3", Wire_approvals.Ask_wrote "later" ])
         (Some sent)
   | None -> Alcotest.fail "a reply for alpha closed beta's window");
  let back = replace reply [ alpha ] in
  check_sent "alpha's accepted draft was removed" None
    (Ask_modal_draft.ask_modal_open back (Ask_modal_draft.ask_modal_for alpha))

let test_only_what_is_marked_is_sent () =
  let several = mk_multi_question_ask () in
  let ask =
    { several with
      ask_id = "ask-gates"
    ; questions =
        List.filter
          (fun (q : Wire_approvals.ask_question) -> String.equal q.question_id "q2")
          several.questions
    }
  in
  let opened = open_ask (m_with_asks [ ask ]) in
  let a = char_key "a" and b = char_key "b" and space = char_key " " in
  let skip = [ mk_key Keymap.Input.End; space ] in
  List.iter
    (fun (label, keys, expected) ->
      check_sent label
        (Option.map (fun response -> [ ("q2", response) ]) expected)
        (press opened keys))
    [ ( "a choice after a text took the place of two"
      , [ a; b ] @ write "x" @ [ a ]
      , Some (Wire_approvals.Ask_chose [ "lint" ]) )
    ; ( "a choice after a skip took the place of two"
      , [ a; b ] @ skip @ [ a ]
      , Some (Wire_approvals.Ask_chose [ "lint" ]) )
    ; ( "two choices under a skip that is taken back"
      , [ a; b ] @ skip @ [ space ]
      , Some (Wire_approvals.Ask_chose [ "lint"; "unit" ]) )
    ; ( "a text under a skip that is taken back"
      , (a :: write "x") @ skip @ [ space ]
      , Some (Wire_approvals.Ask_wrote "x") )
    ; ( "a text under a choice that is taken back"
      , write "x" @ [ a; a ]
      , Some (Wire_approvals.Ask_wrote "x") )
    ; ( "a text that is erased after it took the place of a choice"
      , [ a; char_key "i"; char_key "x"; mk_key Keymap.Input.Backspace; escape ]
      , None )
    ]

let suites =
  [ ( "ask_modal"
    , [ Alcotest.test_case
            "Part 1: Ask Answer Modal (single/multi-select, multi-q, UTF-8 free-text, skip, live guard, entry points)"
            `Quick test_part1_ask_modal_and_honest_surfaces
      ; Alcotest.test_case "shared question IDs keep separate windows and replies"
          `Quick test_same_id_different_keepers
      ; Alcotest.test_case "answers outlive their window" `Quick
          test_answers_outlive_their_window
      ; Alcotest.test_case "answers go when they are over" `Quick
          test_answers_go_when_they_are_over
      ; Alcotest.test_case "a question of the same name is another question" `Quick
          test_a_question_of_the_same_name_is_another_question
      ; Alcotest.test_case "only what is marked is sent" `Quick
          test_only_what_is_marked_is_sent
      ] )
  ]
