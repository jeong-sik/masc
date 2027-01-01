(* The hints a caller gives with a recording: what is refused before a
   recording is sent, what survives the way to the server, and what each kind
   of service is really asked. *)

module Hints = Voice_transcription_hints
module Overlay = Voice_runtime_overlay
module Failure = Masc.Voice_transcription_failure

let made ~languages ~names =
  match Hints.make ~languages ~names with
  | Ok hints -> hints
  | Error reason -> Alcotest.fail reason

let test_a_hint_the_service_would_refuse_is_refused_first () =
  List.iter
    (fun (what, languages, names) ->
       match Hints.make ~languages ~names with
       | Error (_ : string) -> ()
       | Ok (_ : Hints.t) -> Alcotest.failf "%s was accepted" what)
    [ "a language name", [ "korean" ], []
    ; "a language with a region", [ "ko-KR" ], []
    ; "a language in capitals", [ "KO" ], []
    ; "one bad language among good ones", [ "ko"; "" ], []
    ; "a blank name", [], [ "  " ]
    ; "a name of two lines", [], [ "Kim\nLee" ]
    ; "a name with an angle bracket", [], [ "<Kim>" ]
    ]

let test_hints_reach_the_server_as_they_were_given () =
  let languages = [ "ko"; "fr" ] in
  let names = [ "홍길동"; "Zoé Müller"; "Smith, Jr."; "R&B = 100% + a?b#c" ] in
  let target =
    Uri.with_query
      (Uri.of_string "http://127.0.0.1:8935/api/v1/voice/transcribe")
      (Hints.to_query (made ~languages ~names))
    |> Uri.to_string
    |> Uri.of_string
    |> Uri.path_and_query
  in
  match Hints.of_query (Uri.query (Uri.of_string target)) with
  | Error reason -> Alcotest.fail reason
  | Ok read ->
    Alcotest.(check (list string)) "languages" languages (Hints.languages read);
    Alcotest.(check (list string)) "names" names (Hints.names read)

let endpoint ~kind ~base_url : Voice_config.endpoint =
  { id = "under-test"
  ; kind
  ; base_url = Option.bind base_url Voice_address.of_string
  ; mcp_url = None
  ; api_key_env = None
  ; quota_project = None
  ; enabled = true
  ; timeout_seconds = None
  ; default_voice = None
  ; agent_voices = []
  ; command = None
  ; model = None
  }

(* The arguments curl gets for one upload. *)
let with_recorded_curl f =
  let root = Filename.temp_dir "voice-hints" "" in
  let path name = Filename.concat root name in
  let previous = Sys.getenv_opt "PATH" in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" (Option.value previous ~default:"");
      Array.iter (fun name -> Sys.remove (path name)) (Sys.readdir root);
      Unix.rmdir root)
    (fun () ->
       Out_channel.with_open_bin (path "curl") (fun channel ->
         Printf.fprintf channel
           "#!/bin/sh\nprintf '%%s\\n' \"$@\" > %s\n/bin/cat > /dev/null\nprintf '{\"text\":\"heard\"}'\n"
           (Filename.quote (path "argv")));
       Unix.chmod (path "curl") 0o700;
       Out_channel.with_open_bin (path "clip.mp3") (fun channel -> output_string channel "ID3");
       Unix.putenv "PATH" root;
       f ~recording:(path "clip.mp3") ~argv:(fun () ->
         In_channel.with_open_bin (path "argv") In_channel.input_all
         |> String.split_on_char '\n'))

(* The value after each use of [flag]. *)
let rec values_of flag = function
  | given :: value :: rest when String.equal given flag -> value :: values_of flag rest
  | _ :: rest -> values_of flag rest
  | [] -> []

let test_only_a_service_that_takes_hints_is_sent_them () =
  (* curl's -F reads a value that starts with @ as a file to upload. This name
     has to arrive as a name. *)
  let hints = made ~languages:[ "ko" ] ~names:[ "@/etc/hosts" ] in
  let openai = endpoint ~kind:Voice_config.Openai_compat ~base_url:(Some "https://example.org/v1") in
  let elevenlabs = endpoint ~kind:Voice_config.Elevenlabs_direct ~base_url:None in
  with_recorded_curl (fun ~recording ~argv ->
    Eio_main.run (fun _env ->
      List.iter
        (fun (what, endpoint, model, used, fields) ->
           (match
              Voice_bridge_transport.transcribe_via_http_stt
                endpoint ~api_key:"" ~audio_file:recording ~model ~hints
            with
            | Ok (_ : Yojson.Safe.t) -> ()
            | Error reason -> Alcotest.failf "%s: %s" what reason);
           let argv = argv () in
           Alcotest.(check (list string)) (what ^ ": the fields") fields
             (values_of "--form-string" argv);
           Alcotest.(check (list string)) (what ^ ": only the recording is read from disk")
             [ "file=@" ^ recording ]
             (values_of "-F" argv);
           Alcotest.(check bool) (what ^ ": what the answer says of the hints") true
             (Overlay.hint_use endpoint ~model hints = used))
        [ ( "a model that takes hints", openai, "gpt-transcribe", Overlay.Sent
          , [ "model=gpt-transcribe"; "languages[]=ko"; "keywords[]=@/etc/hosts" ] )
        ; "another model", openai, "whisper-1", Overlay.Not_taken, [ "model=whisper-1" ]
        ; "another service", elevenlabs, "scribe_v2", Overlay.Not_taken, [ "model_id=scribe_v2" ]
        ]))

let test_a_failure_is_read_back_as_the_one_written () =
  List.iter
    (fun failure ->
       Alcotest.(check bool) (Failure.code failure) true
         (Failure.of_json (Failure.to_json failure) = Some failure))
    [ Failure.Empty_audio
    ; Failure.Invalid_hints "a reason"
    ; Failure.Not_set_up "a reason"
    ; Failure.Services_failed "a reason"
    ];
  Alcotest.(check bool) "an answer the route does not write" true
    (Option.is_none (Failure.of_json (`Assoc [ "error", `String "unauthorized" ])))

let () =
  Alcotest.run "voice transcription hints"
    [ ( "hints"
      , [ Alcotest.test_case "a hint the service would refuse is refused first" `Quick
            test_a_hint_the_service_would_refuse_is_refused_first
        ; Alcotest.test_case "hints reach the server as they were given" `Quick
            test_hints_reach_the_server_as_they_were_given
        ; Alcotest.test_case "only a service that takes hints is sent them" `Quick
            test_only_a_service_that_takes_hints_is_sent_them
        ; Alcotest.test_case "a failure is read back as the one written" `Quick
            test_a_failure_is_read_back_as_the_one_written
        ] )
    ]
