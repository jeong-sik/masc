(* Feature tests for Keeper_ask: a Keeper asks a human a structured question,
   a human answers it from some surface, and the log folds to one row. *)

open Masc
open Keeper_ask

let fail_with prefix message = Alcotest.fail (prefix ^ ": " ^ message)

let ok_choice ~id ~label =
  match choice ~choice_id:id ~label () with
  | Ok c -> c
  | Error e -> fail_with "choice" (invalid_choice_to_string e)

let ok_question ~id ~choices ~mode ~free_text =
  match
    question ~question_id:id ~header:"Route" ~prompt:"Which way should I go?" ~choices ~mode
      ~free_text
  with
  | Ok q -> q
  | Error e -> fail_with "question" (invalid_question_to_string e)

let dashboard_channel thread_id =
  match Keeper_continuation_channel.dashboard ~thread_id with
  | Ok c -> c
  | Error e -> fail_with "continuation" e

let ok_ask ~questions =
  match
    ask ~ask_id:"ask-1" ~keeper_name:"asker" ~questions ~context:"picking a migration order"
      ~continuation:(dashboard_channel "thread-1") ~asked_at:1000.0 ()
  with
  | Ok a -> a
  | Error e -> fail_with "ask" (invalid_ask_to_string e)

let two_choice_question ~mode ~free_text =
  ok_question ~id:"q1"
    ~choices:[ ok_choice ~id:"a" ~label:"Cut over now"; ok_choice ~id:"b" ~label:"Stage it" ]
    ~mode ~free_text

let responder_on surface =
  { surface; actor_id = Some "vincent"; display_name = Some "Vincent" }

let dashboard_responder = responder_on (Surface_ref.Dashboard { session_id = Some "s1" })
let agent_responder = responder_on Surface_ref.Agent

let error_names errors = List.map invalid_answer_to_string errors

(* The author must supply choices or a writing prompt when creating a question. *)
let question_with_no_answer_path_is_rejected () =
  match
    question ~question_id:"q1" ~header:"Route" ~prompt:"Which way?" ~choices:[] ~mode:Single
      ~free_text:Choices_only
  with
  | Error No_way_to_answer -> ()
  | Error other -> fail_with "expected No_way_to_answer" (invalid_question_to_string other)
  | Ok _ -> Alcotest.fail "a question with no choices and no free text was accepted"

let open_question_needs_no_choices () =
  match
    question ~question_id:"q1" ~header:"Note" ~prompt:"Anything I should know?" ~choices:[]
      ~mode:Single ~free_text:(Free_text_allowed { hint = Some "optional" })
  with
  | Ok _ -> ()
  | Error e -> fail_with "free-text-only question rejected" (invalid_question_to_string e)

let duplicate_choice_ids_are_rejected () =
  match
    question ~question_id:"q1" ~header:"Route" ~prompt:"Which way?"
      ~choices:[ ok_choice ~id:"a" ~label:"One"; ok_choice ~id:"a" ~label:"Two" ]
      ~mode:Single ~free_text:Choices_only
  with
  | Error (Duplicate_choice_ids [ "a" ]) -> ()
  | Error other -> fail_with "expected Duplicate_choice_ids" (invalid_question_to_string other)
  | Ok _ -> Alcotest.fail "duplicate choice_id was accepted"

(* The ordinary round: the Keeper asks, a human picks one of the offered
   choices, and the submission parses. *)
let a_human_picks_an_offered_choice () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ "b" ] }) ] with
  | Ok [ { question_id = "q1"; response = Chose { choice_ids = [ "b" ] } } ] -> ()
  | Ok _ -> Alcotest.fail "parsed answer did not carry the submitted choice"
  | Error errors -> fail_with "valid answer rejected" (String.concat "; " (error_names errors))

let skipping_is_a_valid_answer () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  match parse_answers ~ask:a ~submissions:[ ("q1", Skipped) ] with
  | Ok [ { response = Skipped; _ } ] -> ()
  | Ok _ -> Alcotest.fail "skip did not survive parsing"
  | Error errors -> fail_with "skip rejected" (String.concat "; " (error_names errors))

let choice_the_question_never_offered_is_rejected () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ "zzz" ] }) ] with
  | Error [ Unknown_choice { question_id = "q1"; choice_id = "zzz" } ] -> ()
  | Error errors -> fail_with "expected Unknown_choice" (String.concat "; " (error_names errors))
  | Ok _ -> Alcotest.fail "an unoffered choice was accepted"

let single_choice_question_refuses_two_picks () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ "a"; "b" ] }) ] with
  | Error [ Multiple_choices_for_single { question_id = "q1"; count = 2 } ] -> ()
  | Error errors ->
      fail_with "expected Multiple_choices_for_single" (String.concat "; " (error_names errors))
  | Ok _ -> Alcotest.fail "a single-choice question accepted two picks"

let multi_choice_question_accepts_two_picks () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Multi ~free_text:Choices_only ] in
  match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ "a"; "b" ] }) ] with
  | Ok [ { response = Chose { choice_ids = [ "a"; "b" ] }; _ } ] -> ()
  | Ok _ -> Alcotest.fail "multi-select lost a pick"
  | Error errors -> fail_with "multi-select rejected" (String.concat "; " (error_names errors))

let free_text_alternative_is_always_accepted () =
  List.iter (fun mode ->
    let a = ok_ask ~questions:[ two_choice_question ~mode ~free_text:Choices_only ] in
    let text = "  다른 방법으로 진행해주세요.\n조건을 먼저 확인합니다.  " in
    (match parse_answers ~ask:a ~submissions:[ ("q1", Wrote text) ] with
     | Ok [ { question_id = "q1"; response = Wrote actual } ] ->
         Alcotest.(check string) "operator's exact text" text actual
     | Ok _ -> Alcotest.fail "alternative answer changed shape"
     | Error errors -> fail_with "alternative refused" (String.concat "; " (error_names errors)));
    match parse_answers ~ask:a ~submissions:[ ("q1", Wrote " \n\t ") ] with
    | Error [ Free_text_blank { question_id = "q1" } ] -> ()
    | _ -> Alcotest.fail "a blank alternative must remain unanswered"
  ) [Single; Multi]

let a_question_left_out_is_reported () =
  let a =
    ok_ask
      ~questions:
        [
          two_choice_question ~mode:Single ~free_text:Choices_only;
          ok_question ~id:"q2"
            ~choices:[ ok_choice ~id:"y" ~label:"Yes" ]
            ~mode:Single ~free_text:Choices_only;
        ]
  in
  match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ "a" ] }) ] with
  | Error [ Unanswered { question_id = "q2" } ] -> ()
  | Error errors -> fail_with "expected Unanswered" (String.concat "; " (error_names errors))
  | Ok _ -> Alcotest.fail "a missing submission was accepted"

(* The .mli promises every violation is reported, so a surface can show all of
   them at once instead of making the human pay a round trip per mistake. *)
let every_violation_is_reported_at_once () =
  let a =
    ok_ask
      ~questions:
        [
          two_choice_question ~mode:Single ~free_text:Choices_only;
          ok_question ~id:"q2"
            ~choices:[ ok_choice ~id:"y" ~label:"Yes" ]
            ~mode:Single ~free_text:Choices_only;
        ]
  in
  match
    parse_answers ~ask:a
      ~submissions:[ ("q1", Chose { choice_ids = [ "a"; "nope" ] }); ("q3", Skipped) ]
  with
  | Ok _ -> Alcotest.fail "a submission with several violations was accepted"
  | Error errors ->
      let has p = List.exists p errors in
      let missing =
        List.filter_map
          (fun (name, present) -> if present then None else Some name)
          [
            ( "Multiple_choices_for_single",
              has (function Multiple_choices_for_single _ -> true | _ -> false) );
            ("Unknown_choice", has (function Unknown_choice _ -> true | _ -> false));
            ("Unknown_question", has (function Unknown_question _ -> true | _ -> false));
            ("Unanswered", has (function Unanswered _ -> true | _ -> false));
          ]
      in
      if missing <> [] then
        Alcotest.failf "these violations were not reported: %s" (String.concat ", " missing)

(* Two surfaces answering the same question is a race the log has to settle
   without asking anyone which one counted. *)
let first_answer_wins_when_two_surfaces_race () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  let answers_for choice_id =
    match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ choice_id ] }) ] with
    | Ok answers -> answers
    | Error errors -> fail_with "setup answer rejected" (String.concat "; " (error_names errors))
  in
  let events =
    [
      Asked a;
      Answered
        {
          ask_id = "ask-1";
          answers = answers_for "a";
          responder = dashboard_responder;
          answered_at = 1100.0;
        };
      Answered
        {
          ask_id = "ask-1";
          answers = answers_for "b";
          responder = agent_responder;
          answered_at = 1200.0;
        };
    ]
  in
  match fold_events events with
  | [ ("ask-1", (_, Answered_by { answers = [ { response = Chose { choice_ids = [ id ] }; _ } ]; answered_at; _ })) ]
    ->
      Alcotest.(check string) "first write won" "a" id;
      Alcotest.(check (float 0.001)) "first timestamp kept" 1100.0 answered_at
  | rows -> Alcotest.failf "expected one answered row, got %d" (List.length rows)

(* Another asker reuses the questions, the answer check and the fold with a
   record of its own; only the asked record's type differs. *)
type installation_ask = { id : string; title : string }

let another_askers_log_folds_the_same_way () =
  let questions = [ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  let asked = { id = "quiz-1"; title = "Operator quiz" } in
  let answers_for choice_id =
    match parse_question_answers ~questions ~submissions:[ ("q1", Chose { choice_ids = [ choice_id ] }) ] with
    | Ok answers -> answers
    | Error errors -> fail_with "setup answer rejected" (String.concat "; " (error_names errors))
  in
  let events : installation_ask lifecycle_event list =
    [ Asked asked
    ; Answered { ask_id = "quiz-1"; answers = answers_for "b"; responder = dashboard_responder; answered_at = 2.0 }
    ; Withdrawn { ask_id = "quiz-1"; reason = "too late"; withdrawn_at = 3.0 }
    ; Answered { ask_id = "unknown"; answers = answers_for "a"; responder = agent_responder; answered_at = 4.0 } ]
  in
  (match fold_lifecycle ~ask_id:(fun asked -> asked.id) events with
   | [ ("quiz-1", (row, Answered_by { answers = [ { response = Chose { choice_ids = [ id ] }; _ } ]; _ })) ] ->
     Alcotest.(check string) "the installation's record" "Operator quiz" row.title;
     Alcotest.(check string) "the first terminal event wins" "b" id
   | rows -> Alcotest.failf "expected one answered row, got %d" (List.length rows));
  match parse_question_answers ~questions ~submissions:[] with
  | Error [ Unanswered { question_id = "q1" } ] -> ()
  | Ok _ | Error _ -> Alcotest.fail "a question left out is reported for any asker"

let a_withdrawn_question_is_no_longer_open () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  let events =
    [ Asked a; Withdrawn { ask_id = "ask-1"; reason = "found it myself"; withdrawn_at = 1300.0 } ]
  in
  Alcotest.(check int) "no open asks" 0 (List.length (open_asks events));
  match fold_events events with
  | [ ("ask-1", (_, Withdrawn_because { reason; _ })) ] ->
      Alcotest.(check string) "reason kept" "found it myself" reason
  | rows -> Alcotest.failf "expected one withdrawn row, got %d" (List.length rows)

let an_unanswered_question_stays_open () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  match open_asks [ Asked a ] with
  | [ { ask_id = "ask-1"; _ } ] -> ()
  | asks -> Alcotest.failf "expected one open ask, got %d" (List.length asks)

let an_answer_for_an_unknown_ask_is_dropped () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  let events =
    [
      Asked a;
      Answered
        { ask_id = "ask-missing"; answers = []; responder = dashboard_responder; answered_at = 1.0 };
    ]
  in
  Alcotest.(check int) "one open ask survives" 1 (List.length (open_asks events))

(* A question that survives a write and a read is the same question, including
   the choice ids answers reference. *)
let an_event_survives_the_log_round_trip () =
  let a =
    ok_ask
      ~questions:
        [
          two_choice_question ~mode:Multi
            ~free_text:(Free_text_allowed { hint = Some "or say something else" });
        ]
  in
  let encoded = event_to_json (Asked a) in
  match event_of_json encoded with
  | Error e -> fail_with "round trip failed" e
  | Ok (Asked restored) ->
      Alcotest.(check string) "ask_id" a.ask_id restored.ask_id;
      Alcotest.(check string) "context kept" "picking a migration order"
        (Option.value restored.context ~default:"");
      Alcotest.(check (list string))
        "choice ids"
        (List.concat_map (fun q -> List.map (fun c -> c.choice_id) q.choices) a.questions)
        (List.concat_map (fun q -> List.map (fun c -> c.choice_id) q.choices) restored.questions);
      Alcotest.(check string) "json is stable"
        (Yojson.Safe.to_string encoded)
        (Yojson.Safe.to_string (event_to_json (Asked restored)))
  | Ok _ -> Alcotest.fail "round trip changed the event kind"

let an_answered_event_survives_the_log_round_trip () =
  let a = ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ] in
  let answers =
    match parse_answers ~ask:a ~submissions:[ ("q1", Chose { choice_ids = [ "a" ] }) ] with
    | Ok answers -> answers
    | Error errors -> fail_with "setup answer rejected" (String.concat "; " (error_names errors))
  in
  let event =
    Answered
      { ask_id = "ask-1"; answers; responder = dashboard_responder; answered_at = 1100.0 }
  in
  match event_of_json (event_to_json event) with
  | Ok restored ->
      Alcotest.(check string) "json is stable"
        (Yojson.Safe.to_string (event_to_json event))
        (Yojson.Safe.to_string (event_to_json restored))
  | Error e -> fail_with "answered round trip failed" e

(* A truncated or hand-edited line must fail to parse rather than load as
   something weaker. *)
let an_unknown_event_kind_is_an_error () =
  match event_of_json (`Assoc [ ("event", `String "expired") ]) with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an unknown event kind was accepted"

let an_unknown_response_kind_is_an_error () =
  let json =
    `Assoc
      [
        ("event", `String "answered");
        ("ask_id", `String "ask-1");
        ( "answers",
          `List
            [
              `Assoc
                [
                  ("question_id", `String "q1");
                  ("response", `Assoc [ ("kind", `String "maybe") ]);
                ];
            ] );
        ("responder", `Assoc [ ("surface", `Assoc [ ("kind", `String "agent") ]) ]);
        ("answered_at", `Float 1.0);
      ]
  in
  match event_of_json json with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an unknown response kind was accepted"

(* A question asked in Discord records who may answer there (RFC
   a-keeper-asks-in-discord-and-edits-its-own-post D3); no other question
   carries that. *)
let discord_channel () =
  match
    Keeper_continuation_channel.discord ~guild_id:(Some "guild-1") ~channel_id:"discord-channel-1"
      ~parent_channel_id:None ~thread_id:None ~reply_to_message_id:"400000000000000001"
      ~user_id:"100001" ()
  with
  | Ok c -> c
  | Error e -> fail_with "continuation" e

let ask_from continuation ?discord_origin () =
  ask ~ask_id:"ask-discord" ~keeper_name:"asker"
    ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ]
    ~continuation ?discord_origin ~asked_at:1000.0 ()

(* Only a Discord conversation gives a turn a Discord origin. A question asked
   from any other conversation carries none, whichever way its turn started:
   [Keeper_ask.ask] refuses a Discord origin outside Discord, so an origin read
   off another conversation would make every such question fail. *)
let only_a_discord_turn_has_a_discord_origin () =
  let ok label = function Ok c -> c | Error e -> fail_with label e in
  let others =
    [ ("dashboard", dashboard_channel "thread-1");
      ("slack",
       ok "slack"
         (Keeper_continuation_channel.slack ~sender_team_id:(Some "T1") ~team_id:(Some "T1")
            ~channel_id:"C1" ~thread_ts:None ~user_id:"U1"));
      ("slack dm",
       ok "slack dm"
         (Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some "T1")
            ~direct_messages_team_id:"T1" ~team_id:(Some "T1") ~channel_id:"D1"
            ~thread_ts:None ~user_id:"U1"));
      ("telegram",
       ok "telegram"
         (Keeper_continuation_channel.telegram ~bot_user_id:1L ~chat_id:2L
            ~message_thread_id:None ~direct_messages_topic_id:None
            ~reply_to_message_id:None ~user_id:3L));
      ("imessage",
       ok "imessage"
         (Keeper_continuation_channel.imessage ~chat_identifier:"chat-1" ~chat_guid:None
            ~user_id:"u1"));
      ("gate",
       ok "gate"
         (Keeper_continuation_channel.gate ~channel:"webhook" ~workspace_id:None
            ~conversation_id:None ~user_id:"u1"));
      ("keeper", ok "keeper" (Keeper_continuation_channel.keeper ~keeper_name:"other"));
      ("unrouted", Keeper_continuation_channel.unrouted "no origin") ]
  in
  List.iter
    (fun turn_kind ->
      Alcotest.(check bool) "a turn with no conversation has none" true
        (Option.is_none (Discord_ask_origin.of_turn ~turn_kind None));
      List.iter
        (fun (label, channel) ->
          Alcotest.(check bool) (label ^ " has none") true
            (Option.is_none (Discord_ask_origin.of_turn ~turn_kind (Some channel))))
        others)
    [ Turn_record.Direct; Turn_record.Autonomous ];
  let origin turn_kind = Discord_ask_origin.of_turn ~turn_kind (Some (discord_channel ())) in
  let named = function
    | Some (Discord_ask_origin.Triggered_by user_id) -> "triggered_by " ^ user_id
    | Some Discord_ask_origin.Not_triggered -> "not_triggered"
    | None -> "none"
  in
  Alcotest.(check string) "a chat turn names who called the Keeper" "triggered_by 100001"
    (named (origin Turn_record.Direct));
  Alcotest.(check string) "a woken turn names no one" "not_triggered"
    (named (origin Turn_record.Autonomous))

let a_discord_question_names_who_may_answer () =
  (match ask_from (discord_channel ()) () with
   | Error Discord_origin_missing -> ()
   | Error other -> fail_with "expected Discord_origin_missing" (invalid_ask_to_string other)
   | Ok _ -> Alcotest.fail "a Discord question without its origin was accepted");
  (match ask_from (dashboard_channel "thread-1") ~discord_origin:Discord_ask_origin.Not_triggered () with
   | Error Discord_origin_outside_discord -> ()
   | Error other ->
       fail_with "expected Discord_origin_outside_discord" (invalid_ask_to_string other)
   | Ok _ -> Alcotest.fail "a dashboard question with a Discord origin was accepted");
  List.iter
    (fun origin ->
      match ask_from (discord_channel ()) ~discord_origin:origin () with
      | Error e -> fail_with "ask" (invalid_ask_to_string e)
      | Ok a -> (
          match event_of_json (event_to_json (Asked a)) with
          | Error e -> fail_with "round trip failed" e
          | Ok (Asked restored) ->
              Alcotest.(check bool) "the origin survives the log" true
                (Option.equal Discord_ask_origin.equal (Some origin) restored.discord_origin)
          | Ok _ -> Alcotest.fail "round trip changed the event kind"))
    [ Discord_ask_origin.Triggered_by "100001"; Discord_ask_origin.Not_triggered ];
  List.iter
    (fun (label, json) ->
      Alcotest.(check bool) label true (Result.is_error (Discord_ask_origin.of_yojson json)))
    [ ("an extra field is refused",
       `Assoc [ ("kind", `String "not_triggered"); ("user_id", `String "100001") ]);
      ("a repeated field is refused",
       `Assoc [ ("kind", `String "not_triggered"); ("kind", `String "not_triggered") ]);
      ("a blank caller is refused",
       `Assoc [ ("kind", `String "triggered_by"); ("user_id", `String " ") ]) ];
  match event_of_json (event_to_json (Asked (ok_ask ~questions:[ two_choice_question ~mode:Single ~free_text:Choices_only ]))) with
  | Ok (Asked restored) ->
      Alcotest.(check bool) "a dashboard question has none" true (Option.is_none restored.discord_origin)
  | Ok _ -> Alcotest.fail "round trip changed the event kind"
  | Error e -> fail_with "round trip failed" e

let () =
  Alcotest.run "keeper_ask"
    [
      ( "a question must be answerable",
        [
          Alcotest.test_case "no choices and no free text is rejected" `Quick
            question_with_no_answer_path_is_rejected;
          Alcotest.test_case "free text alone is enough" `Quick open_question_needs_no_choices;
          Alcotest.test_case "duplicate choice ids are rejected" `Quick
            duplicate_choice_ids_are_rejected;
        ] );
      ( "answering",
        [
          Alcotest.test_case "a human picks an offered choice" `Quick
            a_human_picks_an_offered_choice;
          Alcotest.test_case "skipping is an answer" `Quick skipping_is_a_valid_answer;
          Alcotest.test_case "an unoffered choice is rejected" `Quick
            choice_the_question_never_offered_is_rejected;
          Alcotest.test_case "single refuses two picks" `Quick
            single_choice_question_refuses_two_picks;
          Alcotest.test_case "multi accepts two picks" `Quick multi_choice_question_accepts_two_picks;
          Alcotest.test_case "operator can always write an alternative" `Quick
            free_text_alternative_is_always_accepted;
          Alcotest.test_case "a question left out is reported" `Quick a_question_left_out_is_reported;
          Alcotest.test_case "every violation is reported at once" `Quick
            every_violation_is_reported_at_once;
        ] );
      ( "folding the log",
        [
          Alcotest.test_case "another asker's log folds the same way" `Quick
            another_askers_log_folds_the_same_way;
          Alcotest.test_case "first answer wins a race" `Quick
            first_answer_wins_when_two_surfaces_race;
          Alcotest.test_case "withdrawn is no longer open" `Quick
            a_withdrawn_question_is_no_longer_open;
          Alcotest.test_case "unanswered stays open" `Quick an_unanswered_question_stays_open;
          Alcotest.test_case "answer for unknown ask is dropped" `Quick
            an_answer_for_an_unknown_ask_is_dropped;
        ] );
      ( "the log round trip",
        [
          Alcotest.test_case "asked survives" `Quick an_event_survives_the_log_round_trip;
          Alcotest.test_case "answered survives" `Quick
            an_answered_event_survives_the_log_round_trip;
          Alcotest.test_case "unknown event kind is an error" `Quick
            an_unknown_event_kind_is_an_error;
          Alcotest.test_case "unknown response kind is an error" `Quick
            an_unknown_response_kind_is_an_error;
          Alcotest.test_case "only a Discord turn has a Discord origin" `Quick
            only_a_discord_turn_has_a_discord_origin;
          Alcotest.test_case "a Discord question names who may answer" `Quick
            a_discord_question_names_who_may_answer;
        ] );
    ]
