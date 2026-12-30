open Masc_tui_core
open Masc_tui_net
open Masc_tui_store
open Masc_tui_app

type dictation_step =
  | Voice_key
  | Answer of string  (* the transcriber answers, and the runner reports it *)
  | Drain  (* the app applies what the runner has reported so far *)
  | Screen of (Model.t -> Model.t)  (* anything else the operator does *)

let open_chat keeper =
  Screen
    (fun m ->
      fst
        (Update.execute_slash ~now:Clock.Mono.zero m
           (Masc_tui_keymap.Slash.Keeper (Some keeper))))

let type_text text =
  Screen
    (fun (m : Model.t) -> { m with drafts = Drafts.insert_text text m.drafts })

let draft_text ~keeper (m : Model.t) = (Drafts.draft_for ~keeper m.drafts).text

(* The voice key goes through the reducer to a real [Voice_runner], and what
   the runner reports waits in a queue, as on the app's bus, so a step can come
   between an event and its [Drain]. The app applies the rest after the last
   step, and no recording may be open then. Returns the model and the chat
   messages sent, as (Keeper, text). *)
let dictate ~send_on_stop steps =
  let now = Clock.Mono.zero in
  let preferences : Masc_tui_protocol.Wire_config.tui_preferences =
    {
      theme = None;
      language = None;
      board_sort = None;
      reduce_motion = None;
      hints_visible = None;
      coalesce_queued_input = None;
      send_on_stop;
      audio_input_device = None;
      pele_timeout_s = None;
    }
  in
  let initial = Model.initial ~auth_session:Rbac.admin_session () in
  let model =
    ref
      (fst
         (Update.step ~now initial
            (Msg.Http_reply
               {
                 epoch = initial.epoch;
                 reply = Msg.Reply_tui_preferences { generation = 0; result = Ok preferences };
               })))
  in
  let sent = ref [] in
  let apply (next, cmds) =
    model := next;
    sent :=
      !sent
      @ List.filter_map
          (function
            | Cmd.Http_post_stream
                { req = Cmd.Stream_keeper_chat { request; is_btw = false }; _ }
              ->
                Some (request.keeper_name, request.message)
            | _ -> None)
          cmds
  in
  let reported = Queue.create () in
  let drain () =
    while not (Queue.is_empty reported) do
      let event = Executor_voice.msg_of_voice_event (Queue.take reported) in
      apply (Update.step ~now !model (Msg.Voice_event event))
    done
  in
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn env#clock 5. @@ fun () ->
  let asked = Eio.Stream.create 1 in
  let backend : Voice_runner.backend =
    {
      probe = (fun () -> Error "no case asks for it");
      record_until_stopped =
        (fun ~device:_ ~stop_signal ~on_level:_ ->
          Eio.Promise.await stop_signal;
          Ok "speech.wav");
      transcribe =
        (fun ~audio_path:_ ->
          let heard, answer = Eio.Promise.create () in
          Eio.Stream.add asked answer;
          Ok (Eio.Promise.await heard));
      cleanup_audio = (fun ~audio_path:_ -> ());
    }
  in
  (* The switch closes when the recordings' fibers have ended, so the last
     drain sees everything they reported. *)
  Eio.Switch.run (fun sw ->
      let runner =
        Voice_runner.create ~sw ~backend ~on_event:(fun event ->
            Queue.add event reported)
      in
      let answer = ref None in
      let rec until_reported () =
        match Voice_runner.phase runner with
        | Voice_runner.Voice_transcribing ->
            Eio.Fiber.yield ();
            until_reported ()
        | Voice_runner.Voice_idle | Voice_runner.Voice_recording _
        | Voice_runner.Voice_failed _ ->
            ()
      in
      let press_voice_key () =
        let next, cmds =
          Update.execute_action ~now !model
            Masc_tui_keymap.Keymap.Voice_ptt_toggle
        in
        apply (next, cmds);
        List.iter
          (function
            | Cmd.Voice_cmd cmd -> (
                Voice_runner.dispatch runner
                  (Executor_voice.voice_cmd_of_store cmd);
                match cmd with
                | Cmd.Stop_ptt -> answer := Some (Eio.Stream.take asked)
                | Cmd.Start_ptt _ | Cmd.Cancel_ptt | Cmd.Probe_capabilities ->
                    ())
            | _ -> ())
          cmds
      in
      List.iter
        (function
          | Voice_key -> press_voice_key ()
          | Answer heard ->
              Eio.Promise.resolve (Option.get !answer) heard;
              until_reported ()
          | Drain -> drain ()
          | Screen act -> model := act !model)
        steps);
  drain ();
  Alcotest.(check bool) "the recording is over" false
    (Drafts.is_voice_active !model.drafts);
  (!model, !sent)

let record_on_alpha = [ open_chat "alpha"; Voice_key; Drain; Voice_key; Drain ]

let test_a_transcript_stays_with_its_keeper () =
  List.iter
    (fun send_on_stop ->
      let model, sent =
        dictate ~send_on_stop
          (record_on_alpha
          @ [ open_chat "beta"; type_text "mine"; Answer "hello" ])
      in
      Alcotest.(check (list (pair string string))) "nothing is sent" [] sent;
      Alcotest.(check string) "alpha's draft has the words" "hello"
        (draft_text ~keeper:"alpha" model);
      Alcotest.(check string) "beta's draft has its own" "mine"
        (draft_text ~keeper:"beta" model);
      Alcotest.(check bool) "beta's composer takes no focus" false
        (Drafts.is_focused model.drafts))
    [ None; Some false ];
  let model, _ =
    dictate ~send_on_stop:None (record_on_alpha @ [ Answer "hello" ])
  in
  Alcotest.(check bool) "alpha's composer takes the focus for its own words"
    true
    (Drafts.is_focused model.drafts);
  (* The chat changes before the app hears that the recording started. In the
     second case the one before it was cancelled in the same moment. *)
  List.iter
    (fun before ->
      let model, _ =
        dictate ~send_on_stop:None
          (before
          @ [
              open_chat "alpha"; Voice_key; open_chat "beta"; Drain; Voice_key;
              Drain; Answer "hello";
            ])
      in
      Alcotest.(check string) "a late event does not move the recording"
        "hello"
        (draft_text ~keeper:"alpha" model);
      Alcotest.(check string) "beta's draft stays empty" ""
        (draft_text ~keeper:"beta" model))
    [ []; record_on_alpha @ [ Voice_key ] ]

let test_send_on_stop_sends_the_recorded_draft () =
  let dictate = dictate ~send_on_stop:(Some true) in
  let check_sent = Alcotest.(check (list (pair string string))) in
  (* The operator types in another chat by now, scrolled back, with its menu
     dismissed or an item chosen in it. *)
  List.iter
    (fun with_menu ->
      let model, sent =
        dictate
          (record_on_alpha
          @ [
              open_chat "beta";
              type_text "mine";
              Screen
                (fun (m : Model.t) ->
                  {
                    m with
                    drafts = with_menu (Drafts.set_focus true m.drafts);
                    fleet = { m.fleet with chat_scroll_offset = 7 };
                  });
              Answer "hello";
            ])
      in
      check_sent "alpha gets the words" [ ("alpha", "hello") ] sent;
      Alcotest.(check string) "alpha's draft is gone" ""
        (draft_text ~keeper:"alpha" model);
      Alcotest.(check (option string)) "beta's chat stays open" (Some "beta")
        model.drafts.active_keeper;
      Alcotest.(check string) "beta's draft stays" "mine"
        (draft_text ~keeper:"beta" model);
      Alcotest.(check int) "beta's chat keeps its place" 7
        model.fleet.chat_scroll_offset;
      let menu (d : Drafts.t) = (d.popup_choice, d.popup_dismissed) in
      Alcotest.(check bool) "beta's menu stays as it was" true
        (menu model.drafts = menu (with_menu Drafts.empty)))
    [
      Drafts.dismiss_popup;
      Drafts.choose_popup
        ~context:(Drafts.Mention { start = 0; query = "" })
        ~trigger:"@gamma";
    ];
  let typed_first = [ open_chat "alpha"; type_text "see" ] @ record_on_alpha in
  let _, sent = dictate (typed_first @ [ Answer "hello" ]) in
  check_sent "what was typed goes with the words" [ ("alpha", "see hello") ] sent;
  let model, sent = dictate (typed_first @ [ Answer "  " ]) in
  check_sent "a recording without words sends nothing" [] sent;
  Alcotest.(check string) "what was typed waits" "see"
    (draft_text ~keeper:"alpha" model)

let test_a_cancelled_recording_leaves_nothing () =
  (* The transcriber can answer before the key that cancels, and the app applies
     the key first. *)
  let answered = record_on_alpha @ [ Answer "one"; open_chat "beta" ] in
  List.iter
    (fun (order, steps, wanted) ->
      let model, sent = dictate ~send_on_stop:(Some true) steps in
      Alcotest.(check (list (pair string string))) order wanted sent;
      List.iter
        (fun keeper ->
          Alcotest.(check string) (order ^ ": nothing in the draft of " ^ keeper)
            ""
            (draft_text ~keeper model))
        [ "alpha"; "beta" ])
    [
      ( "cancelled before the answer"
      , record_on_alpha @ [ Voice_key; Answer "one" ]
      , [] );
      ("cancelled after the answer", answered @ [ Voice_key ], []);
      ( "cancelled before the app heard that the recorder had stopped"
      , [
          open_chat "alpha"; Voice_key; Drain; Voice_key; Answer "one"; Voice_key;
        ]
      , [] );
      ( "cancelled and started again"
      , answered
        @ [ Voice_key; Voice_key; Drain; Voice_key; Drain; Answer "two" ]
      , [ ("beta", "two") ] );
      ( "cancelled, started again and stopped"
      , answered @ [ Voice_key; Voice_key; Voice_key; Drain; Answer "two" ]
      , [ ("beta", "two") ] );
    ]

let suites =
  [ ( "dictation"
    , [ Alcotest.test_case "a transcript stays with the Keeper it was recorded for"
            `Quick test_a_transcript_stays_with_its_keeper
      ; Alcotest.test_case "send_on_stop sends the draft the recording was for"
            `Quick test_send_on_stop_sends_the_recorded_draft
      ; Alcotest.test_case "a cancelled recording leaves nothing"
            `Quick test_a_cancelled_recording_leaves_nothing
      ] )
  ]
