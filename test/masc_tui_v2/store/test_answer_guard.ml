(* One press answers one request. Each case asserts which answers left or which
   state stayed. Nothing here pins wording or layout. *)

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

(* [Y] where a text field may have the focus. *)
let alt_y : Keymap.Input.key_event =
  { key = Keymap.Input.Char "y"; mods = { Keymap.Input.no_mods with alt = true } }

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

let question ?(pages = [ "q1" ]) ?(mode = Wire_approvals.Ask_single) id :
    Wire_approvals.ask_row =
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
            mode;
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
    decision_route = Some Dashboard_gate;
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
let with_tools approvals (m : Model.t) =
  reply ~now:loaded_at m (Msg.Reply_tool_approvals (m.attention.tool_reads.generation, Ok approvals))

let with_asks asks (m : Model.t) =
  reply ~now:loaded_at m (Msg.Reply_asks (m.attention.ask_reads.generation, Ok asks))
let with_questions ids = with_asks (List.map question ids)

let with_gates ?(via = Some Wire_gate.Dashboard_gate) ids m =
  let gates : Wire_gate.gate_snapshot =
    {
      generated_at = None;
      pending = List.map (fun id -> { (gate id) with decision_route = via }) ids;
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

let verification id : Wire_verification.verification_request =
  {
    request_id = id;
    task_id = "task-" ^ id;
    task_title = "Patch " ^ id;
    submitted_by = "alpha";
    created_at_unix = None;
    completion_contract = [];
    required_artifacts = Ok [];
    submitted_evidence = Wire_verification.Submitted [];
    evidence_projection_error = None;
    review_observation = None;
  }

let read_verifications ~now ids (m : Model.t) =
  reply ~now m
    (Msg.Reply_verifications
       { view = `Pending
       ; generation = m.work.verification_generation
       ; result =
           Ok
             { requests = List.map verification ids
             ; coverage =
                 { backlog_issue = None
                 ; awaiting_unresolved_total = Some (List.length ids)
                 ; unreadable_total = None
                 ; truncated = false
                 }
             }
       })

(* Work > Pipeline with the keys on the card of the waiting verifications. *)
let on_the_verification_card ids (m : Model.t) =
  let workspace : Wire_common.workspace_identity =
    { instance_id = None; base_path = "/repo"; masc_root = "/repo/.masc"; workspace_sha256 = None }
  in
  { m with
    server_identity = { m.server_identity with workspace = Some workspace };
    nav = { m.nav with workspace = Nav.Work; pane_index = 1 };
    work =
      m.work
      |> Work_store.toggle_verification_view
      |> Work_store.set_tab Nav.Work_pipeline
  }
  |> read_verifications ~now:loaded_at ids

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
      | Cmd.Http_post
          { req = Cmd.Post_verification_verdict { verification_id; _ }; _ } ->
          Some ("verdict " ^ verification_id)
      | _ -> None)
    cmds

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

let in_front ?verification fast : G.in_front = { fast; verification }

let check_in_front what expected m =
  Alcotest.(check bool) what true (Attention_answers.in_front m = expected)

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

let test_gate_uses_the_viewers_route () =
  let screen auth_session via =
    Model.initial ~auth_session ~cols:140 ~rows:40 ()
    |> with_gates ~via [ "question" ]
    |> in_the_inbox
  in
  let press m event = Update.step ~now:(at 0.) m (Msg.Key_event event) in
  let writes cmds =
    List.filter_map (function
      | Cmd.Http_post { req = (Cmd.Post_gate_resolution { approved; _ } as req); _ } ->
          Some (Cmd.post_request_path req, approved)
      | _ -> None) cmds
  in
  let check_decisions = Alcotest.(check (list (pair string bool))) in
  let owner = screen Rbac.worker_session (Some Wire_gate.Keeper_review) in
  let path = Wire_gate.decision_path Wire_gate.Keeper_review in
  check_decisions "an owner can answer this Keeper"
    [path, true] (writes (snd (press owner (char_key "Y"))));
  let reason, _ = press owner (char_key "N") in
  let typed, _ = Update.step ~now:(at 1.) reason (Msg.Key_event (char_key "x")) in
  let send m = Update.step ~now:(at 2.) m (Msg.Key_event enter) |> snd |> writes in
  check_decisions "rejection uses the same route" [path, false] (send typed);
  check_decisions "a vanished request is not rejected" [] (send (with_gates [] typed));
  List.iter (fun m ->
    check_decisions "no approval" [] (writes (snd (press m (char_key "Y"))));
    let after, _ = press m (char_key "N") in
    Alcotest.(check bool) "no rejection form" true (Option.is_none after.inline_modal))
    [ screen Rbac.worker_session (Some Wire_gate.Dashboard_gate)
    ; screen Rbac.admin_session None ]

let test_a_held_key_answers_one_question () =
  let waiting () = first_screen () |> with_questions [ "q1"; "q2"; "q3" ] in
  let moments = held 0.5 in
  check_sent "[N] skips one question" [ "answer q1" ]
    (snd (press_at moments (char_key "N") (waiting ())));
  check_sent "[a] picks a choice for one question" [ "answer q1" ]
    (snd (press_at moments (char_key "a") (in_the_inbox ~pane_index:1 (waiting ()))))

(* The questions of the open window that have an answer, sent or not. *)
let chosen (m : Model.t) =
  match m.ask_modal with
  | None -> []
  | Some modal ->
      List.filter_map
        (fun (q : Wire_approvals.ask_question) ->
          Option.map
            (fun _ -> q.question_id)
            (Ask_modal_draft.ask_question_response m modal q))
        modal.ask.questions

let ask_answer_taken ~now ask_id m =
  reply ~now m
    (Msg.Reply_work_mutation
       { label = Say.literal "Ask answer"
       ; attention_id = Some (Attention.ask_id ~keeper:"alpha" ~ask_id)
       ; decision_kind = Some Work_store.Decision_ask_answered
       ; target_id = Some ask_id
       ; keeper = Some "alpha"
       ; result = Ok ()
       })

let test_a_held_enter_opens_a_question_and_does_not_answer_it () =
  let inbox = first_screen () |> with_questions [ "one"; "two" ] |> in_the_inbox in
  let opened, sent = press_at (held 0.5) enter inbox in
  check_sent "the key that opened the window sent nothing" [] sent;
  check_sent "and chose nothing" [] (chosen opened);
  let sending, sent = press_at [ 10.0 ] enter opened in
  check_sent "a new press sends the choice" [ "answer one" ] sent;
  (* The same Enter stays down while the server takes the answer. The window
     closes, the next question is selected, and Enter opens it. *)
  let next, sent =
    ask_answer_taken ~now:(at 10.1) "one" sending
    |> press_at (repeats ~from:10.0 0.5) enter
  in
  check_sent "the next question got no answer" [] sent;
  check_sent "and no choice" [] (chosen next)

let window_of ask =
  first_screen () |> with_asks [ ask ] |> in_the_inbox |> press_at [ 0.0 ] enter
  |> fst

let test_a_held_enter_answers_one_page_of_a_question_window () =
  let opened = window_of (question ~pages:[ "p1"; "p2"; "p3" ] "q") in
  let first, sent = press_at (10.0 :: repeats ~from:10.0 0.5) enter opened in
  check_sent "a held press sent nothing" [] sent;
  check_sent "it chose for the page that was read" [ "p1" ] (chosen first);
  let second, sent = press_at (20.0 :: repeats ~from:20.0 0.5) enter first in
  check_sent "the next held press sent nothing" [] sent;
  check_sent "it chose for the next page" [ "p1"; "p2" ] (chosen second);
  check_sent "the press on the last page sends them all" [ "answer q" ]
    (snd (press_at (30.0 :: repeats ~from:30.0 0.5) enter second))

let test_a_held_enter_takes_a_choice_and_does_not_send_it () =
  let opened = window_of (question ~mode:Wire_approvals.Ask_multi "q") in
  (* Enter takes the first choice when none is taken, and sends when one is. *)
  let taken, sent = press_at (10.0 :: repeats ~from:10.0 0.5) enter opened in
  check_sent "the press took a choice" [ "q1" ] (chosen taken);
  check_sent "and sent nothing" [] sent;
  check_sent "a new press sends it" [ "answer q" ]
    (snd (press_at [ 20.0 ] enter taken))

let test_a_held_key_decides_one_verification () =
  let card = first_screen () |> on_the_verification_card [ "v1"; "v2"; "v3" ] in
  let sending, sent = press_at [ 0.0 ] (char_key "a") card in
  check_sent "the press" [ "verdict v1" ] sent;
  let next = read_verifications ~now:(at 0.2) [ "v2"; "v3" ] sending in
  let next, sent = press_at (repeats 0.5) (char_key "a") next in
  check_sent "the key is still down" [] sent;
  check_sent "a new press" [ "verdict v2" ]
    (snd (press_at [ 10.0 ] (char_key "a") next))

let test_a_held_key_does_not_answer_a_request_that_comes_back () =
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
         ; attention_id = (Attention.tool_id ~keeper:"alpha" ~tool_call_id:"call-r1" ~approval_id:"r1")
         ; decision = Wire_approvals.Tool_approve
         ; result =
             Error (Msg.Http_error { status = 500; body = ""; api_error = None })
         })
  in
  let refused, sent = press_at (repeats 0.5) (char_key "Y") came_back in
  check_sent "the key is still down" [] sent;
  Alcotest.(check bool) "the screen still says why it failed" true
    (match refused.toast with
     | Some { level = Model.Toast_error; _ } -> true
     | Some { level = Model.Toast_info | Model.Toast_success | Model.Toast_warning; _ }
     | None -> false);
  let listed = reply ~now:(at 0.3) came_back
      (Msg.Reply_tool_approvals (1, Ok [ tool_approval "r1" ])) in
  check_sent "even after a fresh list the held key cannot decide again" []
    (snd (press_at (repeats 0.5) (char_key "Y") listed));
  let old = reply ~now:(at 6.0) refused (Msg.Reply_tool_approvals (0, Ok [ tool_approval "r1" ])) in
  let failed = reply ~now:(at 7.0) old
      (Msg.Reply_tool_approvals (1, Error (Msg.Transport Health.Timeout))) in
  check_sent "a new press after a late list cannot repeat a write" []
    (snd (press_at [ 10.0 ] (char_key "Y") old));
  check_sent "a failed read cannot rearm the call" []
    (snd (press_at [ 10.0 ] (char_key "Y") failed));
  let again = reply ~now:(at 11.0) failed
      (Msg.Reply_tool_approvals (1, Ok [ tool_approval "r1" ])) in
  check_sent "a fresh list and a new press" [ "approve r1" ]
    (snd (press_at [ 20.0 ] (char_key "Y") again))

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
    (Attention.is_in_flight ~id:(Attention.tool_id ~keeper:"alpha" ~tool_call_id:"call-r2" ~approval_id:"r2") refused.attention);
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

let test_moving_between_pages_is_not_held () =
  let opened = window_of (question ~pages:[ "p1"; "p2"; "p3" ] "q") in
  let moved, _ = press_at [ 0.1; 0.2 ] (key Keymap.Input.Tab) opened in
  Alcotest.(check (option int)) "Tab twice shows the third page" (Some 2)
    (Option.map (fun (modal : Model.ask_modal) -> modal.question_idx)
       moved.ask_modal);
  check_sent "a choice there is taken at once" [ "p3" ]
    (chosen (fst (press_at [ 0.3 ] (char_key "b") moved)))

let test_a_refused_press_takes_a_confirmation_back () =
  let waiting =
    first_screen () |> with_tools (List.map tool_approval [ "r1"; "r2" ])
  in
  let after_one, _ = press_at [ 0.0 ] (char_key "Y") waiting in
  let armed =
    { after_one with keeper_stop_armed = Some ("alpha", at 60.0) }
  in
  let refused, sent = press_at [ too_early ] (char_key "Y") armed in
  check_sent "the press is refused" [] sent;
  Alcotest.(check bool) "stopping a Keeper has to be asked again" true
    (Option.is_none refused.keeper_stop_armed)

(* ---------- A request that comes up by itself ---------- *)

let test_a_request_that_comes_up_by_itself_is_not_answered_at_once () =
  let before = first_screen () |> with_tools [ tool_approval "r1" ] in
  let after =
    reply ~now:(at 0.0) before
      (Msg.Reply_tool_approvals
         (0, Ok [ tool_approval ~asked_at:10.0 "older"; tool_approval "r1" ]))
  in
  check_sent "without the arrival" [ "approve r1" ]
    (snd (press_at [ too_early ] (char_key "Y") before));
  let refused, sent = press_at [ too_early ] (char_key "Y") after in
  check_sent "just after the arrival" [] sent;
  check_sent "once it has been in front" [ "approve older" ]
    (snd (press_at [ long_enough ] (char_key "Y") refused))

let test_the_strip_of_another_screen_was_not_selected () =
  let inbox =
    first_screen ()
    |> with_tools (List.map tool_approval [ "r1"; "r2" ])
    |> in_the_inbox
  in
  let selected, _ = press_at [ 0.0 ] (key Keymap.Input.Down) inbox in
  (* Enter goes to the Keeper of [r2]. The strip there picks [r1]. *)
  let chat, _ = press_at [ 5.0 ] enter selected in
  let refused, sent = press_at [ 5.0 +. too_early ] alt_y chat in
  check_sent "right after the screen changed" [] sent;
  check_sent "once it has been in front" [ "approve r1" ]
    (snd (press_at [ 5.0 +. long_enough ] alt_y refused))

let test_an_open_form_is_not_held_by_what_passes_under_it () =
  let form, _ =
    first_screen () |> with_gates [ "g1" ] |> press_at [ 0.0 ] (char_key "N")
  in
  let written, _ = press_at [ 2.0 ] (char_key "x") form in
  let covered =
    reply ~now:(at 3.0) written
      (Msg.Reply_tool_approvals (0, Ok [ tool_approval "r9" ]))
  in
  check_in_front "another request came up under the form"
    (in_front (Row (Some (G.Tool_approval { keeper = "alpha"; tool_call_id = "call-r9"; approval_id = "r9" }))))
    covered;
  let passed = reply ~now:(at 3.4) covered (Msg.Reply_tool_approvals (0, Ok [])) in
  check_sent "the form names its request" [ "deny g1" ]
    (snd (press_at [ 3.5 ] enter passed))

(* ---------- The decisions a step cannot show ---------- *)

let test_only_a_key_or_a_click_goes_to_a_request () =
  let one = G.Gate "one" and two = G.Gate "two" in
  let refuses hand =
    let guard =
      G.taken ~now:(at 0.0) hand ~did_something:true []
        ~before:(in_front (Row (Some one)))
        ~after:(in_front (Row (Some two)))
        G.start
    in
    G.refuses ~now:(at too_early) (G.Key (char_key "Y"))
      [ { request = two; question = None; opened = false } ]
      guard
  in
  Alcotest.(check bool) "a key that moves the selection" false
    (refuses (G.Key (char_key "j")));
  Alcotest.(check bool) "a click on the row" false (refuses G.Click);
  Alcotest.(check bool) "the wheel, which runs on after the finger" true
    (refuses G.Other)

let test_a_reply_is_never_refused () =
  let one = G.Gate "one" in
  let guard =
    G.taken ~now:(at 0.0) G.Other ~did_something:true []
      ~before:(in_front (Strip None))
      ~after:(in_front (Strip (Some one)))
      G.start
  in
  let answer : G.answer = { request = one; question = None; opened = false } in
  Alcotest.(check bool) "a press" true
    (G.refuses ~now:(at too_early) (G.Key enter) [ answer ] guard);
  Alcotest.(check bool) "a reply" false
    (G.refuses ~now:(at too_early) G.Other [ answer ] guard);
  Alcotest.(check bool) "a request the operator opened" false
    (G.refuses ~now:(at too_early) (G.Key enter)
       [ { answer with opened = true } ]
       guard)

let test_an_add_on_has_its_own_question_ids () =
  Alcotest.(check bool) "the same id of a Keeper and of an Add-on" false
    (G.equal_request
       (G.Question { ask_id = "q"; owner = G.Keeper "alpha" })
       (G.Question { ask_id = "q"; owner = G.Installation "alpha" }));
  let keeper name = G.Question { ask_id = "q"; owner = G.Keeper name } in
  Alcotest.(check bool) "different Keepers" false
    (G.equal_request (keeper "a") (keeper "b"));
  let tool keeper tool_call_id = G.Tool_approval { keeper; tool_call_id; approval_id = "same" } in
  Alcotest.(check bool) "different calls" false
    (G.equal_request (tool "a" "call") (tool "a" "other"));
  Alcotest.(check bool) "same tool call and approval at different Keepers" false
    (G.equal_request (tool "a" "call") (tool "b" "call"))

let test_what_is_in_front () =
  let away (m : Model.t) =
    { m with nav = { m.nav with workspace = Nav.Keepers } }
  in
  check_in_front "nothing" (in_front (Strip None)) (first_screen ());
  check_in_front "the first screen has the waiting list"
    (in_front (Row (Some (G.Tool_approval { keeper = "alpha"; tool_call_id = "call-t"; approval_id = "t" }))))
    (first_screen () |> with_tools [ tool_approval "t" ]);
  check_in_front "a tool call on another screen"
    (in_front (Strip (Some (G.Tool_approval { keeper = "alpha"; tool_call_id = "call-t"; approval_id = "t" }))))
    (first_screen () |> with_tools [ tool_approval "t" ] |> away);
  check_in_front "a gate on another screen"
    (in_front (Strip (Some (G.Gate "g"))))
    (first_screen () |> with_gates [ "g" ] |> away);
  let question = G.Question { ask_id = "q"; owner = G.Keeper "alpha" } in
  let inbox = first_screen () |> with_questions [ "q" ] |> in_the_inbox in
  check_in_front "a selected question" (in_front (Row (Some question))) inbox;
  check_in_front "the same one under the palette"
    (in_front (Row (Some question)))
    { inbox with nav = { inbox.nav with overlay = Some Nav.Palette } };
  check_in_front "a verification next to the strip"
    (in_front ~verification:(G.Verification "v")
       (Strip (Some (G.Tool_approval { keeper = "alpha"; tool_call_id = "call-t"; approval_id = "t" }))))
    (first_screen ()
     |> with_tools [ tool_approval "t" ]
     |> on_the_verification_card [ "v" ])

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "TUI answer guard"
    [ ( "a key that stays down"
      , [ case "answers one request" test_a_held_key_answers_one_request
        ; case "Gate actions stay with the viewer and the request" test_gate_uses_the_viewers_route
        ; case "answers one question" test_a_held_key_answers_one_question
        ; case "Enter opens a question and does not answer it"
            test_a_held_enter_opens_a_question_and_does_not_answer_it
        ; case "Enter answers one page of a question window"
            test_a_held_enter_answers_one_page_of_a_question_window
        ; case "Enter takes a choice and does not send it"
            test_a_held_enter_takes_a_choice_and_does_not_send_it
        ; case "decides one verification" test_a_held_key_decides_one_verification
        ; case "a request that comes back is not answered again"
            test_a_held_key_does_not_answer_a_request_that_comes_back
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
        ; case "a refused press takes a confirmation back"
            test_a_refused_press_takes_a_confirmation_back
        ] )
    ; ( "a request that comes up by itself"
      , [ case "is not answered at once"
            test_a_request_that_comes_up_by_itself_is_not_answered_at_once
        ; case "the strip of another screen was not selected"
            test_the_strip_of_another_screen_was_not_selected
        ; case "an open form is not held by what passes under it"
            test_an_open_form_is_not_held_by_what_passes_under_it
        ] )
    ; ( "decisions"
      , [ case "only a key or a click goes to a request"
            test_only_a_key_or_a_click_goes_to_a_request
        ; case "a reply is never refused" test_a_reply_is_never_refused
        ; case "an Add-on has its own question ids"
            test_an_add_on_has_its_own_question_ids
        ; case "what is in front" test_what_is_in_front
        ] )
    ]
