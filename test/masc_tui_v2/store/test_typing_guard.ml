(* The hold on typed keys after the system closes a field the operator was
   typing in. Each case asserts a decision, a request that left, or a state
   that was kept. Nothing here pins wording or layout. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
module G = Typing_guard

let t0 = Clock.Mono.of_ns 1_000_000_000L

(* [seconds] after [t0]. *)
let later seconds =
  Clock.Mono.of_ns (Int64.add 1_000_000_000L (Int64.of_float (seconds *. 1e9)))

let key ?(ctrl = false) ?(alt = false) ?(shift = false) k :
    Keymap.Input.key_event =
  { key = k; mods = { ctrl; alt; shift } }

let char_key ?ctrl ?alt ?shift s = key ?ctrl ?alt ?shift (Keymap.Input.Char s)
let escape = key Keymap.Input.Escape

(* ---------- The pure decisions ---------- *)

let holding = G.Holding { quiet_since = t0 }

let arrival_name : G.arrival -> string = function
  | G.Escape_key -> "escape"
  | G.Command_key -> "command"
  | G.Typed -> "typed"
  | G.Pointer_press -> "pointer press"
  | G.Pointer_move -> "pointer move"
  | G.Machine -> "machine"

let every_arrival =
  [ G.Escape_key; G.Command_key; G.Typed; G.Pointer_press; G.Pointer_move
  ; G.Machine ]

let user_arrivals =
  [ G.Escape_key; G.Command_key; G.Typed; G.Pointer_press; G.Pointer_move ]

let verdict_name = function G.Pass -> "pass" | G.Hold -> "hold"

let check_admit label ~now ~typing guard arrival ~verdict ~keeps =
  let got_verdict, got_guard = G.admit ~now ~typing guard arrival in
  Alcotest.(check string) (label ^ ": verdict") (verdict_name verdict)
    (verdict_name got_verdict);
  Alcotest.(check bool) (label ^ ": guard kept") true (G.equal keeps got_guard)

let test_nothing_is_held_without_a_hold () =
  List.iter
    (fun typing ->
      List.iter
        (fun arrival ->
          check_admit (arrival_name arrival) ~now:t0 ~typing G.Released arrival
            ~verdict:G.Pass ~keeps:G.Released)
        every_arrival)
    [ false; true ]

let test_only_the_system_closing_a_typing_field_starts_a_hold () =
  Alcotest.(check bool) "the system closed a field being typed in" true
    (G.equal
       (G.Holding { quiet_since = t0 })
       (G.settle ~now:t0 ~was_typing:true ~is_typing:false G.Released
          G.Machine));
  Alcotest.(check bool) "the system closed nothing the operator typed in" true
    (G.equal G.Released
       (G.settle ~now:t0 ~was_typing:false ~is_typing:false G.Released
          G.Machine));
  List.iter
    (fun arrival ->
      Alcotest.(check bool)
        ("the operator closed it: " ^ arrival_name arrival)
        true
        (G.equal G.Released
           (G.settle ~now:t0 ~was_typing:true ~is_typing:false G.Released
              arrival)))
    user_arrivals

let test_a_step_that_leaves_a_field_open_ends_the_hold () =
  List.iter
    (fun arrival ->
      Alcotest.(check bool)
        ("a field is open after: " ^ arrival_name arrival)
        true
        (G.equal G.Released
           (G.settle ~now:t0 ~was_typing:false ~is_typing:true holding arrival)))
    every_arrival

let test_what_a_hold_does_with_each_arrival () =
  let now = later (G.quiet_window_s /. 2.) in
  check_admit "typed keys are held and renew the hold" ~now ~typing:false
    holding G.Typed ~verdict:G.Hold
    ~keeps:(G.Holding { quiet_since = now });
  check_admit "Esc is consumed and ends the hold" ~now ~typing:false holding
    G.Escape_key ~verdict:G.Hold ~keeps:G.Released;
  check_admit "a command key passes" ~now ~typing:false holding G.Command_key
    ~verdict:G.Pass ~keeps:holding;
  check_admit "a click passes and ends the hold" ~now ~typing:false holding
    G.Pointer_press ~verdict:G.Pass ~keeps:G.Released;
  check_admit "the wheel passes" ~now ~typing:false holding G.Pointer_move
    ~verdict:G.Pass ~keeps:holding;
  check_admit "a message from the system passes" ~now ~typing:false holding
    G.Machine ~verdict:G.Pass ~keeps:holding

let test_a_field_that_takes_keys_again_ends_the_hold () =
  check_admit "typing again" ~now:(later 0.) ~typing:true holding G.Typed
    ~verdict:G.Pass ~keeps:G.Released

let test_the_hold_ends_when_typing_stops () =
  check_admit "after the quiet window"
    ~now:(later (G.quiet_window_s *. 1.5))
    ~typing:false holding G.Typed ~verdict:G.Pass ~keeps:G.Released;
  (* A key inside the window moves the window with it. *)
  let step = G.quiet_window_s *. 0.8 in
  let renewed =
    match G.admit ~now:(later step) ~typing:false holding G.Typed with
    | G.Hold, guard -> guard
    | G.Pass, _ -> Alcotest.fail "a key inside the window is held"
  in
  check_admit "the window starts at the last held key"
    ~now:(later (step *. 2.))
    ~typing:false renewed G.Typed ~verdict:G.Hold
    ~keeps:(G.Holding { quiet_since = later (step *. 2.) })

let test_is_holding_reads_the_window () =
  Alcotest.(check bool) "inside" true
    (G.is_holding ~now:(later (G.quiet_window_s /. 2.)) holding);
  Alcotest.(check bool) "outside" false
    (G.is_holding ~now:(later (G.quiet_window_s *. 1.5)) holding);
  Alcotest.(check bool) "released" false (G.is_holding ~now:t0 G.Released)

let test_which_keys_are_typed () =
  let named =
    [ ("a letter", char_key "w", G.Typed)
    ; ("a capital", char_key ~shift:true "W", G.Typed)
    ; ("Enter", key Keymap.Input.Enter, G.Typed)
    ; ("an arrow", key Keymap.Input.Up, G.Typed)
    ; ("Backspace", key Keymap.Input.Backspace, G.Typed)
    ; ("Esc", escape, G.Escape_key)
    ; ("Ctrl+Q", char_key ~ctrl:true "q", G.Command_key)
    ; ("Alt+Y", char_key ~alt:true "y", G.Command_key)
    ; ("Ctrl+Esc", key ~ctrl:true Keymap.Input.Escape, G.Command_key)
    ; ("F5", key (Keymap.Input.Function 5), G.Command_key)
    ]
  in
  List.iter
    (fun (label, ev, expected) ->
      Alcotest.(check string) label (arrival_name expected)
        (arrival_name (G.arrival_of_key ev)))
    named

(* ---------- Through Update.step ---------- *)

let sample_keeper name : Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some "core";
    company = "core";
    health = Wire_keepers_roster.Keeper_paused;
    paused = true;
    keepalive_running = false;
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "rt-1";
    model_id = Some "claude-opus";
    current_task_id = None;
    context =
      Observed.known ~observed_at:t0
        (Wire_keepers_roster.Context_measured
           {
             ratio = Some 0.25;
             tokens = 50_000;
             window = Some 200_000;
             absolute_turn = Some 12;
             measured_at_unix = None;
           });
    total_turns = Observed.known ~observed_at:t0 12;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let roster_of keepers : Wire_keepers_roster.keepers_roster =
  { keepers; unreadable = []; declared = [] }

let workspace : Wire_common.workspace_identity =
  {
    instance_id = Some "inst-1";
    base_path = "/tmp/ws";
    masc_root = "/tmp/ws/.masc";
    workspace_sha256 = Some "sha-ws";
  }

let step m msg = Update.step ~now:t0 m msg
let press m ev = step m (Msg.Key_event ev)

(* The Keepers screen with one paused Keeper, where [W] resumes it. *)
let keepers_screen () =
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140
      ~rows:40 ()
  in
  let base =
    { base with
      server_identity = { base.server_identity with workspace = Some workspace }
    }
  in
  let m, _ =
    step base
      (Msg.Http_reply
         { epoch = base.epoch
         ; reply =
             Msg.Reply_keepers_roster { started_at = t0; result = Ok (roster_of [ sample_keeper "alpha" ], None, None) }
         })
  in
  fst (press m (char_key "4"))

let typing_in_the_filter (m : Model.t) =
  { m with nav = { m.nav with filter_focused = true } }

(* Too small for the filter bar and big again: the system took the field. *)
let closed_by_the_system m =
  let m, _ = step m (Msg.Resize { cols = 70; rows = 20 }) in
  fst (step m (Msg.Resize { cols = 140; rows = 40 }))

let lifecycle_requests cmds =
  List.filter_map
    (function
      | Cmd.Http_post
          { req = Cmd.Post_keeper_lifecycle { keeper; op; _ }; _ } ->
          Some (keeper, op)
      | _ -> None)
    (Cmd.flatten cmds)

let check_one_resume label cmds =
  match lifecycle_requests cmds with
  | [ ("alpha", Wire_keeper_lifecycle.Keeper_resume _) ] -> ()
  | [] | _ :: _ ->
      Alcotest.fail (label ^ ": exactly one resume of alpha was expected")

let test_the_fixture_resumes_a_keeper_when_the_operator_closes_the_field () =
  let typing = typing_in_the_filter (keepers_screen ()) in
  Alcotest.(check bool) "the filter takes typed keys" true
    (Pane_focus.is_typing_text typing);
  let closed, _ = press typing escape in
  Alcotest.(check bool) "Esc closed the filter" false
    closed.nav.filter_focused;
  Alcotest.(check bool) "the operator's close holds nothing" true
    (G.equal G.released closed.typing_guard);
  let _, cmds = press closed (char_key ~shift:true "W") in
  check_one_resume "after the operator closed the filter" cmds

let test_a_letter_after_the_system_closed_the_field_sends_no_request () =
  let typing = typing_in_the_filter (keepers_screen ()) in
  let closed = closed_by_the_system typing in
  Alcotest.(check bool) "no field takes keys" false
    (Pane_focus.is_text_capture_active closed);
  Alcotest.(check bool) "[W] would work here" true
    (Pane_focus.is_keeper_lifecycle_surface closed);
  let after_w, cmds = press closed (char_key ~shift:true "W") in
  Alcotest.(check int) "[W] sent nothing" 0 (List.length (Cmd.flatten cmds));
  Alcotest.(check bool) "the hold is kept for the next key" true
    (G.is_holding ~now:t0 after_w.typing_guard)

let test_esc_ends_the_hold_and_the_next_letter_is_a_hotkey () =
  let closed = closed_by_the_system (typing_in_the_filter (keepers_screen ())) in
  let after_esc, cmds_esc = press closed escape in
  Alcotest.(check int) "Esc sent nothing" 0
    (List.length (Cmd.flatten cmds_esc));
  Alcotest.(check bool) "the hold is gone" true
    (G.equal G.released after_esc.typing_guard);
  let _, cmds = press after_esc (char_key ~shift:true "W") in
  check_one_resume "after Esc" cmds

let test_a_paste_after_the_system_closed_the_field_goes_nowhere () =
  let closed = closed_by_the_system (typing_in_the_filter (keepers_screen ())) in
  let pasted, _ = step closed (Msg.Paste_text "pasted") in
  Alcotest.(check bool) "the composer took no focus" false
    (Drafts.is_focused pasted.drafts);
  Alcotest.(check string) "the composer took no text" ""
    (Drafts.current_draft pasted.drafts).text;
  let released, _ = press closed escape in
  let pasted, _ = step released (Msg.Paste_text "pasted") in
  Alcotest.(check string) "after Esc a paste is the composer's" "pasted"
    (Drafts.current_draft pasted.drafts).text

let test_a_key_the_app_reads_before_the_step_asks_the_same_question () =
  let closed = closed_by_the_system (typing_in_the_filter (keepers_screen ())) in
  let holds m ev = Update.holds_input ~now:t0 m (Msg.Key_event ev) in
  Alcotest.(check bool) "a letter is held" true (holds closed (char_key "m"));
  Alcotest.(check bool) "a command key is not" false
    (holds closed (char_key ~ctrl:true "q"));
  Alcotest.(check bool) "a message from the system is not" false
    (Update.holds_input ~now:t0 closed (Msg.Tick { wall_unix = 1.0 }));
  let released, _ = press closed escape in
  Alcotest.(check bool) "after Esc the letter is free" false
    (holds released (char_key "m"))

(* ---------- What counts as typing ---------- *)

let open_modal () =
  let base =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140
      ~rows:40 ()
  in
  let m, _ = Nav_forms.open_inline_modal base (Nav.Gate_reject "gate-1") in
  (match m.nav.overlay, m.inline_modal with
   | Some (Nav.Inline_action (Nav.Gate_reject _)), Some _ -> ()
   | _ -> Alcotest.fail "the Gate_reject form did not open");
  m

let submitted (m : Model.t) =
  { m with
    inline_modal =
      Option.map
        (fun (modal : Model.inline_modal_state) ->
          { modal with submitting = true })
        m.inline_modal
  }

let server_offline (m : Model.t) =
  fst
    (step m
       (Msg.Server_health_result
          { epoch = m.epoch
          ; result = Error (Msg.startup_probe_error (Msg.Transport Health.Connect_refused))
          }))

let test_a_form_waiting_for_its_reply_takes_no_typed_key () =
  let editing = open_modal () in
  Alcotest.(check bool) "an open form takes typed keys" true
    (Pane_focus.is_typing_text editing);
  Alcotest.(check bool) "a submitted form does not" false
    (Pane_focus.is_typing_text (submitted editing));
  Alcotest.(check bool) "a form with no modal behind it does not" false
    (Pane_focus.is_typing_text { editing with inline_modal = None })

let test_closing_a_submitted_form_holds_nothing () =
  let closed = server_offline (submitted (open_modal ())) in
  Alcotest.(check bool) "the form is gone" true
    (Option.is_none closed.inline_modal);
  Alcotest.(check bool) "no hold" false
    (Update.holds_input ~now:t0 closed (Msg.Key_event (char_key "x")))

let test_the_system_closing_an_open_form_holds_typed_keys () =
  let closed = server_offline (open_modal ()) in
  Alcotest.(check bool) "the form is gone" true
    (Option.is_none closed.inline_modal);
  Alcotest.(check bool) "typed keys are held" true
    (Update.holds_input ~now:t0 closed (Msg.Key_event (char_key "x")))

let test_the_operator_closing_an_open_form_holds_nothing () =
  let closed, _ = press (open_modal ()) escape in
  Alcotest.(check bool) "the form is gone" true
    (Option.is_none closed.inline_modal);
  Alcotest.(check bool) "no hold" false
    (Update.holds_input ~now:t0 closed (Msg.Key_event (char_key "x")))

let () =
  let case name f = Alcotest.test_case name `Quick f in
  Alcotest.run "TUI typing guard"
    [ ( "decisions"
      , [ case "nothing is held without a hold"
            test_nothing_is_held_without_a_hold
        ; case "only the system closing a typing field starts a hold"
            test_only_the_system_closing_a_typing_field_starts_a_hold
        ; case "a step that leaves a field open ends the hold"
            test_a_step_that_leaves_a_field_open_ends_the_hold
        ; case "what a hold does with each arrival"
            test_what_a_hold_does_with_each_arrival
        ; case "a field that takes keys again ends the hold"
            test_a_field_that_takes_keys_again_ends_the_hold
        ; case "the hold ends when typing stops"
            test_the_hold_ends_when_typing_stops
        ; case "is_holding reads the window" test_is_holding_reads_the_window
        ; case "which keys are typed" test_which_keys_are_typed
        ] )
    ; ( "through the step"
      , [ case "the operator closing the field leaves [W] a hotkey"
            test_the_fixture_resumes_a_keeper_when_the_operator_closes_the_field
        ; case "a letter after the system closed the field sends no request"
            test_a_letter_after_the_system_closed_the_field_sends_no_request
        ; case "Esc ends the hold"
            test_esc_ends_the_hold_and_the_next_letter_is_a_hotkey
        ; case "a paste after the system closed the field goes nowhere"
            test_a_paste_after_the_system_closed_the_field_goes_nowhere
        ; case "the app asks the same question before the step"
            test_a_key_the_app_reads_before_the_step_asks_the_same_question
        ] )
    ; ( "what counts as typing"
      , [ case "a form waiting for its reply takes no typed key"
            test_a_form_waiting_for_its_reply_takes_no_typed_key
        ; case "closing a submitted form holds nothing"
            test_closing_a_submitted_form_holds_nothing
        ; case "the system closing an open form holds typed keys"
            test_the_system_closing_an_open_form_holds_typed_keys
        ; case "the operator closing an open form holds nothing"
            test_the_operator_closing_an_open_form_holds_nothing
        ] )
    ]
