(* A google_tts endpoint: what its lines in runtime.toml ask Google for, and the
   clip its answer becomes. *)

let voice = "ko-KR-Chirp3-HD-Charon"

let section ?(kind = "google_tts") lines =
  Printf.sprintf
    "[voice.tts]\n\
     default_voice = %S\n\n\
     [[voice.tts.endpoints]]\n\
     id = \"speaker\"\n\
     kind = %S\n\
     %s\n"
    voice
    kind
    (String.concat "\n" lines)
;;

let tts_of_toml text =
  match Voice_config.parse_runtime_toml_text text with
  | Ok (Some { Voice_config.tts = Some tts; _ }) -> tts
  | Ok (Some { Voice_config.tts = None; _ } | None) -> Alcotest.fail "no [voice.tts] was read"
  | Error reason -> Alcotest.fail reason
;;

let only_endpoint (tts : Voice_config.tts_config) =
  match tts.endpoints with
  | [ endpoint ] -> endpoint
  | _ -> Alcotest.fail "expected one endpoint"
;;

let tuning = { Voice_config.stability = 0.5; similarity_boost = 0.75; style = 0. }

let request ?(voice = voice) endpoint =
  Voice_runtime_overlay.http_request_for_tts endpoint ~api_key:"fixture-token" ~message:"안녕하세요"
    ~voice ~model:None ~tuning
;;

let json = Alcotest.testable Yojson.Safe.pp Yojson.Safe.equal

let test_toml_becomes_the_request () =
  let tts = tts_of_toml (section [ "quota_project = \"radio-project\"" ]) in
  let endpoint = only_endpoint tts in
  match request ~voice:(Voice_config.voice_for_agent_at_endpoint tts endpoint "host") endpoint with
  | Error reason -> Alcotest.fail reason
  | Ok sent ->
    Alcotest.(check string) "address"
      "https://texttospeech.googleapis.com/v1/text:synthesize" sent.url;
    Alcotest.(check (option string)) "login" (Some "Bearer fixture-token")
      (List.assoc_opt "Authorization" sent.headers);
    Alcotest.(check (option string)) "the project that pays" (Some "radio-project")
      (List.assoc_opt "x-goog-user-project" sent.headers);
    Alcotest.check json "body"
      (`Assoc
        [ "input", `Assoc [ "text", `String "안녕하세요" ]
        ; "voice", `Assoc [ "languageCode", `String "ko-KR"; "name", `String voice ]
        ; "audioConfig", `Assoc [ "audioEncoding", `String "MP3" ]
        ])
      sent.body_json
;;

(* A service account brings its own project, so the setting may be absent. *)
let test_no_project_sends_no_project () =
  match request (only_endpoint (tts_of_toml (section []))) with
  | Error reason -> Alcotest.fail reason
  | Ok sent ->
    Alcotest.(check (option string)) "no project header" None
      (List.assoc_opt "x-goog-user-project" sent.headers)
;;

let test_a_voice_without_a_language_is_refused () =
  let endpoint = only_endpoint (tts_of_toml (section [])) in
  List.iter
    (fun voice ->
      match request ~voice endpoint with
      | Error (_ : string) -> ()
      | Ok _ -> Alcotest.failf "%S was sent to Google" voice)
    [ ""; "Charon"; "ko-KR"; "ko-KR-"; "Chirp3-HD-Charon"; "testvoiceid0123456789" ]
;;

let test_settings_nothing_reads_are_refused () =
  List.iter
    (fun (kind, lines) ->
      match Voice_config.parse_runtime_toml_text (section ~kind lines) with
      | Error (_ : string) -> ()
      | Ok _ -> Alcotest.failf "%s loaded with %s" kind (String.concat "; " lines))
    [ "google_tts", [ "base_url = \"https://speech.invalid/v1\"" ]
    ; "google_tts", [ "base_url = \"http://texttospeech.googleapis.com/v1\"" ]
    ; "google_tts", [ "api_key_env = \"SOME_KEY\"" ]
    ; "google_tts", [ "model = \"chirp\"" ]
    ; "google_tts", [ "quota_project = \"two words\"" ]
    ; "google_tts", [ "quota_project = 7" ]
    ; "macos_say", [ "quota_project = \"radio-project\"" ]
    ]
;;

(* The first frame of an MP3, then enough bytes to be a clip. *)
let clip = "\xFF\xF3\x44\xC4" ^ String.make 400 'a'
let answer_of clip = Yojson.Safe.to_string (`Assoc [ "audioContent", `String (Base64.encode_string clip) ])

(* curl writes the answer where the request says and reports the status. *)
let speak ~answer =
  let root = Filename.temp_dir "voice-google" "" in
  let path name = Filename.concat root name in
  let write name body =
    Out_channel.with_open_bin (path name) (fun channel -> output_string channel body)
  in
  let previous = Option.value (Sys.getenv_opt "PATH") ~default:"" in
  Fun.protect
    ~finally:(fun () ->
      Unix.putenv "PATH" previous;
      Array.iter (fun name -> Sys.remove (path name)) (Sys.readdir root);
      Unix.rmdir root)
    (fun () ->
      write "answer" answer;
      write "curl"
        (Printf.sprintf
           "#!/bin/sh\n\
            /bin/cat > /dev/null\n\
            while [ $# -gt 0 ]; do\n\
            if [ \"$1\" = -o ]; then /bin/cp %s \"$2\"; fi\n\
            shift\n\
            done\n\
            printf '200\\napplication/json; charset=UTF-8'\n"
           (Filename.quote (path "answer")));
      Unix.chmod (path "curl") 0o700;
      Unix.putenv "PATH" root;
      let output_file = path "clip.mp3" in
      let spoken =
        Eio_main.run (fun _ ->
          Voice_bridge_transport.speak_via_http_tts_to_file
            (only_endpoint (tts_of_toml (section [])))
            ~api_key:"fixture-token" ~tuning ~message:"hello" ~voice ~model:None ~output_file)
      in
      Result.map
        (fun size -> size, In_channel.with_open_bin output_file In_channel.input_all)
        spoken)
;;

let test_the_answer_becomes_a_clip () =
  match speak ~answer:(answer_of clip) with
  | Ok spoken ->
    Alcotest.(check (pair int string)) "the clip on disk" (String.length clip, clip) spoken
  | Error ((_ : Voice_bridge_transport.synthesis_failure), reason) -> Alcotest.fail reason
;;

let test_an_answer_without_a_clip_is_refused () =
  List.iter
    (fun answer ->
      match speak ~answer with
      | Error (Voice_bridge_transport.Provider Invalid_audio, _) -> ()
      | Error (_, reason) -> Alcotest.failf "refused for another reason: %s" reason
      | Ok _ -> Alcotest.failf "a clip was made of %s" answer)
    [ "not json"
    ; "[]"
    ; "{}"
    ; {|{"audioContent": 7}|}
    ; {|{"audioContent": "***"}|}
    ; answer_of ("RIFF" ^ String.make 400 'a')
    ]
;;

let () =
  Alcotest.run "voice_google_tts"
    [ ( "request"
      , [ Alcotest.test_case "the TOML becomes the request" `Quick test_toml_becomes_the_request
        ; Alcotest.test_case "no project, no project header" `Quick
            test_no_project_sends_no_project
        ; Alcotest.test_case "a voice without a language is refused" `Quick
            test_a_voice_without_a_language_is_refused
        ; Alcotest.test_case "settings nothing reads are refused" `Quick
            test_settings_nothing_reads_are_refused
        ] )
    ; ( "answer"
      , [ Alcotest.test_case "the answer becomes a clip" `Quick test_the_answer_becomes_a_clip
        ; Alcotest.test_case "an answer without a clip is refused" `Quick
            test_an_answer_without_a_clip_is_refused
        ] )
    ]
;;
