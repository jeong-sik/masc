(* How masc voice-transcribe ends when it has no transcript. The radio asks
   again after 3 and never after anything else, so a wrong 3 sends a recording
   twice and a wrong 1 loses it. *)

module Transcription = Masc_cli_transcription
module Exit = Voice_transcription_exit
module Failure = Masc.Voice_transcription_failure

let not_sent = 3
let perhaps_sent = 1

let ends expected what error =
  Alcotest.(check int) what expected (Exit.status (Transcription.ending error).recording)

let answered status body =
  match Transcription.of_answer ~refusal:(fun ~status:_ (_ : string) -> "refused") ~status body with
  | Error error -> error
  | Ok (_ : Yojson.Safe.t) -> Alcotest.failf "HTTP %d gives a transcript" status

let failed failure = answered 400 (Yojson.Safe.to_string (Failure.to_json failure))

let test_no_service_got_it () =
  ends not_sent "another server" (Transcription.Not_sent "a reason");
  List.iter (fun status -> ends not_sent (Printf.sprintf "HTTP %d" status) (answered status "{}")) [ 401; 403; 413 ];
  ends not_sent "no sound" (failed Failure.Empty_audio);
  ends not_sent "hints" (failed (Failure.Invalid_hints "a reason"));
  ends not_sent "no service" (failed (Failure.Not_set_up "a reason"))

let test_a_service_may_have_got_it () =
  ends perhaps_sent "no answer" (Transcription.Unanswered "a reason");
  ends perhaps_sent "every service failed" (failed (Failure.Services_failed "a reason"));
  List.iter
    (fun status ->
       ends perhaps_sent (Printf.sprintf "HTTP %d" status) (answered status "{}");
       ends perhaps_sent (Printf.sprintf "HTTP %d in HTML" status) (answered status "<html>"))
    [ 200; 400; 404; 500; 502; 504 ]

(* 124 and 125 are Cmdliner's, 2 is an unusable --status-fd. *)
let test_what_a_status_says () =
  let says expected status =
    Alcotest.(check bool) (string_of_int status) true (Exit.of_status status = expected) in
  says Exit.Not_sent not_sent;
  List.iter (says Exit.May_have_been_sent) [ perhaps_sent; 2; 124; 125; 137 ]

let () =
  let case name act = Alcotest.test_case name `Quick act in
  Alcotest.run "voice transcription ending"
    [ ( "without a transcript"
      , [ case "no service got the recording" test_no_service_got_it
        ; case "a service may have got it" test_a_service_may_have_got_it
        ; case "what a status says" test_what_a_status_says
        ] )
    ]
