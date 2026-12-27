(* Hearing an episode, the programs that do it, and answering meanwhile. *)

module Exit = Voice_transcription_exit
module Hints = Voice_transcription_hints
module Laws = Radio_heard_laws
module Listen = Radio_heard.Listen
module Programmes = Radio_heard.Programmes
module Records = Radio_heard.Records
module Service = Radio_heard.Service
module Sound = Radio_heard.Sound

let ok = function Ok value -> value | Error reason -> Alcotest.fail reason

let in_folder act () =
  let folder = Filename.temp_dir "radio-heard" "" in
  Fun.protect
    ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat folder name)) (Sys.readdir folder);
      Unix.rmdir folder)
    (fun () -> act folder)

let every _ = true

let with_records folder act =
  let records = ok (Records.open_ ~state:folder ~now:100 ~chosen:every) in
  Fun.protect ~finally:(fun () -> Records.close records) (fun () -> act records)

let morning : Programmes.programme =
  { id = "morning-news"; title = "Morning News"; publisher = "Example Radio"; page = "https://example.org/news";
    feed = "https://example.org/feed.xml"; hints = Hints.none; minutes = 10 }

let key = { Records.programme = morning.id; episode = "guid-1" }
let fine (_ : Hints.t) (_ : string) = Ok "It rains."

let tools transcribe =
  { Listen.now = (fun () -> 200);
    newest =
      (fun (_ : string) ->
        let sound = "https://example.org/a.mp3" in
        Ok { Radio_heard.Podcast.guid = key.episode; title = None; aired_at = None; sound });
    sound = (fun ~minutes:_ (_ : string) -> Ok "sound"); transcribe }

let hear ?(tools = tools fine) ?(chosen = every) records =
  Listen.podcast tools records ~chosen:(fun () -> chosen) ~keep_hours:1 morning

let words ?(now = 201) records = ok (Records.words records ~now ~chosen:every key)
let is_new expected = Alcotest.(check bool) "it is heard" expected

let test_once folder =
  with_records folder (fun records ->
    let sent = ref 0 in
    let transcribe hints sound =
      incr sent;
      Alcotest.(check bool) "written down before it is sent" true
        (ok (Records.known records key) = Some Laws.Handed_over);
      fine hints sound in
    let hear () = Option.is_some (ok (hear ~tools:(tools transcribe) records)) in
    is_new true (hear ());
    is_new false (hear ());
    Alcotest.(check int) "sent" 1 !sent;
    Alcotest.(check (option string)) "for an hour" (Some "It rains.") (words records ~now:3_799);
    Alcotest.(check (option string)) "and no longer" None (words records ~now:3_800))

let test_what_did_not_go_well folder =
  with_records folder (fun records ->
    let failed what went = Alcotest.(check bool) what true (Result.is_error went) in
    failed "no sound" (hear records ~tools:{ (tools fine) with sound = (fun ~minutes:_ _ -> Error "HTTP 503") });
    failed "not sent" (hear records ~tools:(tools (fun _ _ -> Error (Exit.Not_sent, "server_not_running"))));
    failed "perhaps sent" (hear records ~tools:(tools (fun _ _ -> Error (Exit.May_have_been_sent, "request_failed"))));
    is_new false (Option.is_some (ok (hear records))))

let test_a_programme_that_left folder =
  with_records folder (fun records ->
    ignore (ok (hear records ~chosen:(fun _ -> false)) : Records.key option);
    Alcotest.(check (option string)) "no words" None (words records))

(* -- The programs. The shell takes the place of masc. -- *)

let script folder text =
  let path = Filename.concat folder "masc" in
  Out_channel.with_open_gen [ Open_wronly; Open_creat; Open_trunc ] 0o700 path (fun out ->
    output_string out ("#!/bin/sh\n" ^ text));
  path

let transcribe env folder program =
  Sound.transcribe env ~folder ~masc:{ Sound.program; base_path = "/base"; port = Some 8935 }
    (ok (Hints.make ~languages:[ "ko" ] ~names:[ "Kim Example" ])) "sound"

let test_the_program_that_transcribes folder =
  Eio_main.run (fun env ->
    let ends expected text = match transcribe env folder (script folder text) with
      | Error (went, _) -> Alcotest.(check bool) text true (went = expected)
      | Ok _ -> Alcotest.failf "%s gives a transcript" text in
    let echo = {|for last; do :; done; printf '{"text":"%s of %s"}' "$(cat "$last")" "$5"|} in
    Alcotest.(check string) "the transcript" "sound of --name=Kim Example"
      (Result.fold ~ok:Fun.id ~error:snd (transcribe env folder (script folder echo)));
    ends Exit.Not_sent (Printf.sprintf "printf server_not_running >&3; exit %d" (Exit.status Exit.Not_sent));
    ends Exit.May_have_been_sent
      (Printf.sprintf "printf request_failed >&3; exit %d" (Exit.status Exit.May_have_been_sent));
    ends Exit.May_have_been_sent "kill -9 $$";
    ends Exit.May_have_been_sent "echo nothing";
    let not_sent what heard = Alcotest.(check bool) what true (Result.map_error fst heard = Error Exit.Not_sent) in
    not_sent "without masc" (transcribe env folder "no-such-masc");
    not_sent "without a place for the recording" (transcribe env (Filename.concat folder "gone") "masc");
    let no_interpreter = script folder "echo" in
    Out_channel.with_open_bin no_interpreter (fun out -> output_string out "#!/no/such/shell\n");
    not_sent "with a masc whose interpreter is gone" (transcribe env folder no_interpreter);
    let locked = script folder "echo" in
    Unix.chmod locked 0o600;
    not_sent "with a masc that nobody may run" (transcribe env folder locked);
    Alcotest.(check bool) "nor an ffmpeg" true
      (Result.is_error (Sound.cut env ~folder ~ffmpeg:locked ~minutes:1 "sound"));
    Alcotest.(check (array string)) "no recording is left" [| "masc" |] (Sys.readdir folder))

(* -- Answering. -- *)

let test_answers_while_it_listens folder =
  Eio_main.run (fun env ->
    with_records folder (fun records ->
      Eio.Switch.run (fun sw ->
        let questions, asking = Eio_unix.pipe sw and answers, answering = Eio_unix.pipe sw in
        let written, finish = Eio.Promise.create () in
        let tools = tools (fun _ _ -> Eio.Promise.await written; Ok "It rains.") in
        let settings () = Ok { Programmes.keep_hours = 1; programmes = [ morning ] } in
        Eio.Fiber.fork ~sw (fun () ->
          Service.serve ~clock:(Eio.Stdenv.clock env) ~tools ~settings ~records ~input:questions
            ~output:answering;
          Eio.Resource.close answering);
        let answers = Eio.Buf_read.of_flow ~max_size:10_000 answers in
        let ask question = Eio.Flow.copy_string (question ^ "\n") asking in
        let answered expected = Alcotest.(check string) "the answer" expected (Eio.Buf_read.line answers) in
        let words = {|{"id":2,"op":"words","programme":"morning-news","episode":"guid-1"}|} in
        ask {|{"id":1,"op":"listen"}|};
        ask words;
        answered {|{"id":2,"words":null}|};
        ask {|{"id":3,"op":"listen"}|};
        answered {|{"id":3,"error":"it is listening already"}|};
        Eio.Promise.resolve finish ();
        answered {|{"id":1,"heard":[{"programme":"morning-news","episode":"guid-1"}],"not_heard":[]}|};
        ask words;
        answered {|{"id":2,"words":"It rains."}|};
        ask
          ({|{"id":4,"op":"write","programme":"morning-news","episode":"guid-1",|}
           ^ {|"by":"editor","piece":"Rain.","passage":"It snows."}|});
        answered {|{"id":4,"decided":false,"because":"not_in_the_transcript"}|};
        ask {|{"id":5,"op":"words","programme":"morning-news"}|};
        Alcotest.(check bool) "a question that lacks something" true
          (Yojson.Safe.Util.member "error" (Yojson.Safe.from_string (Eio.Buf_read.line answers)) <> `Null);
        Eio.Resource.close asking)))

let test_the_end_of_the_input folder =
  Eio_main.run (fun env ->
    with_records folder (fun records ->
      let tools = tools (fun _ _ -> Eio.Fiber.await_cancel ()) in
      let settings () = Ok { Programmes.keep_hours = 1; programmes = [ morning ] } in
      Service.serve ~clock:(Eio.Stdenv.clock env) ~tools ~settings ~records
        ~input:(Eio.Flow.string_source "{\"id\":1,\"op\":\"listen\"}\n")
        ~output:(Eio.Flow.buffer_sink (Buffer.create 1))))

let () =
  let case name act = Alcotest.test_case name `Quick (in_folder act) in
  Alcotest.run "radio heard listens"
    [ ( "an episode",
        [ case "is sent once" test_once;
          case "is tried again unless it may have been sent" test_what_did_not_go_well;
          case "of a programme that left the settings" test_a_programme_that_left ] );
      ("programs", [ case "masc voice-transcribe" test_the_program_that_transcribes ]);
      ( "answers",
        [ case "while it listens" test_answers_while_it_listens;
          case "until the input ends" test_the_end_of_the_input ] ) ]
