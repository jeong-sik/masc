(* The hold on an answer to a request that has only just come up. Each case
   asserts which answers left. Nothing here pins wording or layout. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
module G = Answer_guard

let loaded_at = Clock.Mono.of_ns 1_000_000_000L

(* [seconds] after a moment when the queue has been on the screen for long. *)
let at seconds = Clock.Mono.after_s loaded_at (60.0 +. seconds)

let key k : Keymap.Input.key_event = { key = k; mods = Keymap.Input.no_mods }
let char_key s = key (Keymap.Input.Char s)
let enter = key Keymap.Input.Enter

let tool_approval ?(asked_at = 90.0) id : Wire_approvals.held_tool_approval =
  {
    approval_id = id;
    tool_call_id = "call-" ^ id;
    keeper = "alpha";
    tool = "bash";
    args_preview = "rm -rf /tmp/scratch";
    question = "Allow bash?";
    because = None;
    asked_at;
    timeout_sec = Some 300.0;
    viewer_can_answer = true;
  }

let question ?(pages = [ "q1" ]) id : Wire_approvals.ask_row =
  {
    ask_id = id;
    keeper = "alpha";
    asked_at = 100.0;
    context = None;
    questions =
      List.map
        (fun question_id : Wire_approvals.ask_question ->
          {
            question_id;
            header = "Lane";
            prompt = "Which lane?";
            mode = Wire_approvals.Ask_single;
            allow_free_text = false;
            free_text_hint = None;
            choices =
              [
                { choice_id = "c1"; label = "Fast"; description = None };
                { choice_id = "c2"; label = "Safe"; description = None };
              ];
          })
        pages;
    resolution = Wire_approvals.Ask_open;
    viewer_can_answer = true;
  }

let gate id : Wire_gate.gate_pending =
  {
    id;
    keeper = "alpha";
    tool_name = "Bash";
    input_json = "{}";
    waiting_s = Some 4.0;
    phase = "blocked";
  }

let reply ~now (m : Model.t) response =
  fst
    (Update.step ~now m
       (Msg.Http_reply { epoch = m.epoch; reply = response }))

let first_screen () =
  Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()

(* Requests of one kind that came at the same time wait in the order of their
   ids. *)
let with_tools approvals m =
  reply ~now:loaded_at m (Msg.Reply_tool_approvals (Ok approvals))

let with_questions ids m =
  reply ~now:loaded_at m (Msg.Reply_asks (Ok (List.map question ids)))

let with_gates ids m =
  let gates : Wire_gate.gate_snapshot =
    {
      generated_at = None;
      pending = List.map gate ids;
      pending_error = None;
      retry_meta = [];
      rules = [];
      rules_error = None;
      recent_resolved = [];
      recent_resolved_error = None;
      recent_resolved_partial = false;
      hitl = None;
    }
  in
  reply ~now:loaded_at m (Msg.Reply_gate_snapshot (Ok gates))

(* Work > Inbox. Pane 0 is the queue and pane 1 the selected request. *)
let in_the_inbox ?(pane_index = 0) (m : Model.t) =
  { m with
    nav = { m.nav with workspace = Nav.Work; pane_index };
    work = Work_store.set_tab Nav.Work_inbox m.work
  }

let answers cmds =
  List.filter_map
    (function
      | Cmd.Http_post
          { req = Cmd.Post_tool_approval { approval_id; decision; _ }; _ } ->
          Some
            (match decision with
             | Wire_approvals.Tool_approve -> "approve " ^ approval_id
             | Wire_approvals.Tool_deny -> "deny " ^ approval_id)
      | Cmd.Http_post { req = Cmd.Post_gate_resolution { id; approved; _ }; _ }
        ->
          Some ((if approved then "approve " else "deny ") ^ id)
      | Cmd.Http_post { req = Cmd.Post_ask_answer { ask_id; _ }; _ } ->
          Some ("answer " ^ ask_id)
      | _ -> None)
    (Cmd.flatten cmds)

(* Presses [ev] at each moment and collects every answer that left. *)
let press_at moments ev m =
  List.fold_left
    (fun (m, sent) moment ->
      let m, cmds = Update.step ~now:(at moment) m (Msg.Key_event ev) in
      (m, sent @ answers cmds))
    (m, []) moments

(* The repeats of a key that went down at [from] and stays down for five
   seconds. *)
let repeats ?(from = 0.0) first_repeat =
  let rec go moment =
    if moment > from +. 5.0 then [] else moment :: go (moment +. 0.033)
  in
  go (from +. first_repeat)

let held first_repeat = 0.0 :: repeats first_repeat

let long_enough = G.first_pause_s *. 1.25
let too_early = G.first_pause_s /. 4.0
let check_sent = Alcotest.(check (list string))

(* ---------- A key that stays down ---------- *)

let test_a_held_key_answers_one_request () =
  let tools () =
    first_screen () |> with_tools (List.map tool_approval [ "r1"; "r2"; "r3" ])
  in
  let gates () = first_screen () |> with_gates [ "g1"; "g2"; "g3" ] in
  List.iter
    (fun first_repeat ->
      let label name =
        Printf.sprintf "%s, first repeat after %.2f s" name first_repeat
      in
      let moments = held first_repeat in
      check_sent (label "Y on tool calls") [ "approve r1" ]
        (snd (press_at moments (char_key "Y") (tools ())));
      check_sent (label "N on tool calls") [ "deny r1" ]
        (snd (press_at moments (char_key "N") (tools ())));
      check_sent (label "Y on gates") [ "approve g1" ]
        (snd (press_at moments (char_key "Y") (gates ()))))
    [ 0.25; 0.5; 0.75; 1.0 ]

let test_a_held_key_answers_one_question () =
  let waiting () = first_screen () |> with_questions [ "q1"; "q2"; "q3" ] in
  let moments = held 0.5 in
  check_sent "[N] skips one question" [ "answer q1" ]
    (snd (press_at moments (char_key "N") (waiting ())));
  check_sent "[a] picks a choice for one question" [ "answer q1" ]
    (snd (press_at moments (char_key "a") (in_the_inbox ~pane_index:1 (waiting ()))))

let test_a_held_enter_opens_a_question_and_does_not_answer_it () =
  let inbox = first_screen () |> with_questions [ "q1"; "q2" ] |> in_the_inbox in
  let opened, sent = press_at (held 0.5) enter inbox in
  check_sent "the key that opened the window answered nothing" [] sent;
  Alcotest.(check bool) "the question is still open" true
    (Option.equal Nav.equal_overlay opened.nav.overlay (Some Nav.Ask_answer));
  let sending, sent = press_at [ 10.0 ] enter opened in
  check_sent "a new press sends the choice" [ "answer q1" ] sent;
  (* The same Enter stays down while the server takes the answer. The window
     closes, the next question is selected, and Enter opens it. *)
  let taken =
    reply ~now:(at 10.1) sending
      (Msg.Reply_work_mutation
         { label = Say.literal "Ask answer"
         ; attention_id = Some "ask:q1"
         ; decision_kind = Some Work_store.Decision_ask_answered
         ; target_id = Some "q1"
         ; keeper = Some "alpha"
         ; result = Ok ()
         })
  in
  check_sent "the next question got no answer" []
    (snd (press_at (repeats ~from:10.0 0.5) enter taken))

(* The questions of the open window that have an answer, sent or not. *)
let chosen (m : Model.t) =
  match m.ask_modal with
  | None -> []
  | Some modal ->
      List.filter_map
        (fun (q : Wire_approvals.ask_question) ->
          Option.map
            (fun _ -> q.question_id)
            (Ask_modal_draft.ask_question_response modal q))
        modal.ask.questions

let test_a_held_enter_answers_one_page_of_a_question_window () =
  let inbox =
    reply ~now:loaded_at (first_screen ())
      (Msg.Reply_asks (Ok [ question ~pages:[ "p1"; "p2"; "p3" ] "q" ]))
    |> in_the_inbox
  in
  let opened, sent = press_at (held 0.5) enter inbox in
  check_sent "the key that opened the window sent nothing" [] sent;
  check_sent "and chose nothing" [] (chosen opened);
  let first, sent = press_at (10.0 :: repeats ~from:10.0 0.5) enter opened in
  check_sent "a held press sent nothing" [] sent;
  check_sent "it chose for the page that was read" [ "p1" ] (chosen first);
  let second, sent = press_at (20.0 :: repeats ~from:20.0 0.5) enter first in
  check_sent "the next held press sent nothing" [] sent;
  check_sent "it chose for the next page" [ "p1"; "p2" ] (chosen second);
  check_sent "the press on the last page sends them all" [ "answer q" ]
    (snd (press_at (30.0 :: repeats ~from:30.0 0.5) enter second))

let test_moving_between_pages_is_not_held () =
  let opened, _ =
    reply ~now:loaded_at (first_screen ())
      (Msg.Reply_asks (Ok [ question ~pages:[ "p1"; "p2"; "p3" ] "q" ]))
    |> in_the_inbox
    |> press_at [ 0.0 ] enter
  in
  let moved, _ = press_at [ 0.1; 0.2 ] (key Keymap.Input.Tab) opened in
  Alcotest.(check (option int)) "Tab twice shows the third page" (Some 2)
    (Option.map (fun (modal : Model.ask_modal) -> modal.question_idx)
       moved.ask_modal);
  check_sent "a choice there is taken at once" [ "p3" ]
    (chosen (fst (press_at [ 0.3 ] (char_key "b") moved)))

let failed = Error (Msg.Http_error { status = 500; body = ""; api_error = None })

let test_a_held_key_does_not_send_a_failed_answer_again () =
  let sending, sent =
    first_screen ()
    |> with_tools [ tool_approval "r1" ]
    |> press_at [ 0.0 ] (char_key "Y")
  in
  check_sent "the press" [ "approve r1" ] sent;
  let came_back =
    reply ~now:(at 0.2) sending
      (Msg.Reply_tool_approval
         { keeper = "alpha"
         ; approval_id = "r1"
         ; attention_id = "tool:r1"
         ; decision = Wire_approvals.Tool_approve
         ; result = failed
         })
  in
  let refused, sent = press_at (repeats 0.5) (char_key "Y") came_back in
  check_sent "the key is still down" [] sent;
  check_sent "a new press" [ "approve r1" ]
    (snd (press_at [ 10.0 ] (char_key "Y") refused));
  let opened, _ =
    first_screen ()
    |> with_questions [ "q1" ]
    |> in_the_inbox
    |> press_at [ 0.0 ] enter
  in
  let sending, sent = press_at [ 10.0 ] enter opened in
  check_sent "the press in the window" [ "answer q1" ] sent;
  let came_back =
    reply ~now:(at 10.2) sending
      (Msg.Reply_work_mutation
         { label = Say.literal "Ask answer"
         ; attention_id = Some "ask:q1"
         ; decision_kind = Some Work_store.Decision_ask_answered
         ; target_id = Some "q1"
         ; keeper = Some "alpha"
         ; result = failed
         })
  in
  let refused, sent = press_at (repeats ~from:10.0 0.5) enter came_back in
  check_sent "Enter is still down" [] sent;
  check_sent "a new press in the window" [ "answer q1" ]
    (snd (press_at [ 20.0 ] enter refused))

(* ---------- Presses of their own ---------- *)

let test_a_press_after_a_pause_answers_the_next_request () =
  let waiting =
    first_screen () |> with_tools (List.map tool_approval [ "r1"; "r2"; "r3" ])
  in
  check_sent "one press, one request"
    [ "approve r1"; "approve r2"; "approve r3" ]
    (snd
       (press_at
          [ 0.0; long_enough; 2.0 *. long_enough ]
          (char_key "Y") waiting))

let test_an_early_press_is_refused_and_a_later_one_counts () =
  let waiting =
    first_screen () |> with_tools (List.map tool_approval [ "r1"; "r2" ])
  in
  let after_one, sent = press_at [ 0.0 ] (char_key "Y") waiting in
  check_sent "the first request" [ "approve r1" ] sent;
  let refused, sent = press_at [ too_early ] (char_key "Y") after_one in
  check_sent "an early press" [] sent;
  Alcotest.(check bool) "the second request is not marked as sent" false
    (Attention.is_in_flight ~id:"tool:r2" refused.attention);
  (* The other key would decide the same unread request. *)
  check_sent "an early press of the other key" []
    (snd (press_at [ too_early ] (char_key "N") after_one));
  let shortly_before_the_end = G.first_pause_s -. (G.next_pause_s /. 2.0) in
  let refused, _ = press_at [ shortly_before_the_end ] (char_key "Y") refused in
  check_sent "a refused press asks for a pause of its own" []
    (snd (press_at [ G.first_pause_s ] (char_key "Y") refused));
  check_sent "after that pause" [ "approve r2" ]
    (snd (press_at [ long_enough ] (char_key "Y") refused))

let test_a_request_the_operator_went_to_is_answered_at_once () =
  let inbox =
    first_screen ()
    |> with_tools (List.map tool_approval [ "r1"; "r2" ])
    |> in_the_inbox
  in
  let moved, _ = press_at [ 0.0 ] (key Keymap.Input.Down) inbox in
  check_sent "the selected request" [ "approve r2" ]
    (snd (press_at [ 0.05 ] (char_key "Y") moved))

let test_another_key_in_between_shows_the_key_was_let_go () =
  let inbox = first_screen () |> with_questions [ "q1" ] |> in_the_inbox in
  let opened, _ = press_at [ 0.0 ] enter inbox in
  check_sent "Enter twice" [] (snd (press_at [ 0.2 ] enter opened));
  let chosen, _ = press_at [ 0.1 ] (char_key "b") opened in
  check_sent "Enter, a choice, Enter" [ "answer q1" ]
    (snd (press_at [ 0.2 ] enter chosen))

(* ---------- A request that comes up by itself ---------- *)

let test_a_request_that_comes_up_by_itself_is_not_answered_at_once () =
  let before = first_screen () |> with_tools [ tool_approval "r1" ] in
  let after =
    reply ~now:(at 0.0) before
      (Msg.Reply_tool_approvals
         (Ok [ tool_approval ~asked_at:10.0 "older"; tool_approval "r1" ]))
  in
  check_sent "without the arrival" [ "approve r1" ]
    (snd (press_at [ too_early ] (char_key "Y") before));
  let refused, sent = press_at [ too_early ] (char_key "Y") after in
  check_sent "just after the arrival" [] sent;
  check_sent "once it has been in front" [ "approve older" ]
    (snd (press_at [ long_enough ] (char_key "Y") refused))

(* ---------- The decisions a step cannot show ---------- *)

let holding : G.t =
  G.Holding
    { front = { request = G.Gate "one"; window_page = None }
    ; moved_with = None
    ; until = at 1.0
    }

let test_what_the_guard_leaves_alone () =
  let refuses answered hand =
    Option.is_some (G.refuse ~now:(at 0.0) ~answered ~picked:None holding hand)
  in
  Alcotest.(check bool) "a press on the held request" true
    (refuses [ G.Gate "one" ] (G.Key enter));
  Alcotest.(check bool) "a form that answers another request" false
    (refuses [ G.Gate "two" ] (G.Key enter));
  Alcotest.(check bool) "the same id of another kind" false
    (refuses [ G.Question "one" ] (G.Key enter));
  Alcotest.(check bool) "a step that answers nothing" false
    (refuses [] (G.Key enter));
  Alcotest.(check bool) "a step that is nobody's press" false
    (refuses [ G.Gate "one" ] G.Nobody)

let test_every_kind_of_request_can_be_in_front () =
  let in_front m =
    Option.map (fun (f : G.front) -> f.request) (Attention_answers.in_front m)
  in
  Alcotest.(check bool) "nothing waits" true (in_front (first_screen ()) = None);
  Alcotest.(check bool) "a tool call" true
    (in_front (first_screen () |> with_tools [ tool_approval "t" ])
     = Some (G.Tool_approval "t"));
  Alcotest.(check bool) "a gate" true
    (in_front (first_screen () |> with_gates [ "g" ]) = Some (G.Gate "g"));
  Alcotest.(check bool) "a question" true
    (in_front (first_screen () |> with_questions [ "q" ])
     = Some (G.Question "q"))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "TUI answer guard"
    [ ( "a key that stays down"
      , [ case "answers one request" test_a_held_key_answers_one_request
        ; case "answers one question" test_a_held_key_answers_one_question
        ; case "Enter opens a question and does not answer it"
            test_a_held_enter_opens_a_question_and_does_not_answer_it
        ; case "Enter answers one page of a question window"
            test_a_held_enter_answers_one_page_of_a_question_window
        ; case "a failed answer is not sent again"
            test_a_held_key_does_not_send_a_failed_answer_again
        ] )
    ; ( "presses of their own"
      , [ case "a press after a pause answers the next request"
            test_a_press_after_a_pause_answers_the_next_request
        ; case "an early press is refused and a later one counts"
            test_an_early_press_is_refused_and_a_later_one_counts
        ; case "a request the operator went to is answered at once"
            test_a_request_the_operator_went_to_is_answered_at_once
        ; case "another key in between shows the key was let go"
            test_another_key_in_between_shows_the_key_was_let_go
        ; case "moving between pages is not held"
            test_moving_between_pages_is_not_held
        ] )
    ; ( "a request that comes up by itself"
      , [ case "is not answered at once"
            test_a_request_that_comes_up_by_itself_is_not_answered_at_once
        ] )
    ; ( "decisions"
      , [ case "what the guard leaves alone" test_what_the_guard_leaves_alone
        ; case "every kind of request can be in front"
            test_every_kind_of_request_can_be_in_front
        ] )
    ]
