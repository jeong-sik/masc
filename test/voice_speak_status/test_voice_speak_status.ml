(* What keeper_voice_speak tells the model about whether anyone heard it.

   A keeper reads [status] to decide what to tell the operator. When nothing on
   this host played the clip -- no [voice.local_playback], so the clip is only
   attached to the chat -- the result says "synthesized", and the keeper has no
   word in it meaning the sentence was heard.

   say is a script that copies a WAV into place, and afplay is a script that
   exits 0. PATH holds only their directory and /bin, so no real player on the
   machine running the test is reachable. *)

module Voice_bridge = Masc.Voice_bridge

let base =
  let path = Filename.temp_file "masc-voice-speak-status-" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path

let bin = Filename.concat base "bin"
let config_dir = Filename.concat base ".masc/config"
let runtime_toml = Filename.concat config_dir "runtime.toml"

let write ?(perm = 0o644) path contents =
  let channel = open_out_gen [ Open_wronly; Open_creat; Open_trunc; Open_binary ] perm path in
  output_string channel contents;
  close_out channel

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)

(* A mono 16-bit WAV of silence, one second at 16 kHz. *)
let wav_bytes =
  let samples = 16_000 in
  let data = samples * 2 in
  let buffer = Buffer.create (44 + data) in
  let u32 n =
    Buffer.add_char buffer (Char.chr (n land 0xff));
    Buffer.add_char buffer (Char.chr ((n lsr 8) land 0xff));
    Buffer.add_char buffer (Char.chr ((n lsr 16) land 0xff));
    Buffer.add_char buffer (Char.chr ((n lsr 24) land 0xff))
  in
  let u16 n =
    Buffer.add_char buffer (Char.chr (n land 0xff));
    Buffer.add_char buffer (Char.chr ((n lsr 8) land 0xff))
  in
  Buffer.add_string buffer "RIFF";
  u32 (36 + data);
  Buffer.add_string buffer "WAVEfmt ";
  u32 16;
  u16 1;
  u16 1;
  u32 16_000;
  u32 32_000;
  u16 2;
  u16 16;
  Buffer.add_string buffer "data";
  u32 data;
  Buffer.add_string buffer (String.make data '\000');
  Buffer.contents buffer

let command_endpoint =
  Printf.sprintf
    {|[[voice.tts.endpoints]]
id = "macos-say"
kind = "macos_say"
enabled = true
command = "%s"
|}
    (Filename.concat bin "say")

let voice_section ~local_playback =
  "[voice.tts]\ndefault_voice = \"Yuna\"\n\n" ^ command_endpoint
  ^ if local_playback then "\n[voice.local_playback]\nenabled = true\n" else ""

let () =
  mkdir_p bin;
  mkdir_p config_dir;
  let template = Filename.concat base "template.wav" in
  write template wav_bytes;
  write ~perm:0o755 (Filename.concat bin "say")
    (Printf.sprintf
       "#!/bin/sh\n\
        while [ $# -gt 0 ]; do if [ \"$1\" = \"-o\" ]; then out=\"$2\"; fi; shift; done\n\
        cp '%s' \"$out\"\n"
       template);
  write ~perm:0o755 (Filename.concat bin "afplay") "#!/bin/sh\nexit 0\n";
  Masc_test_deps.adopt_workspace base;
  Unix.putenv "PATH" (bin ^ ":/bin");
  at_exit (fun () -> Fs_compat.remove_tree base)

let allow_external_effect ~operation:_ ~input:_ ~call_summary:_ ~continue = continue ()

let meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String "speaker"; "trace_id", `String "voice-speak-status" ])
  with
  | Ok meta -> meta
  | Error err -> failwith ("meta fixture: " ^ err)

let speak ~local_playback ~message =
  write runtime_toml (voice_section ~local_playback);
  Config_dir_resolver.reset ();
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
      Masc.Keeper_tool_voice_runtime.handle_voice_tool
        ~config:(Masc.Workspace.default_config base)
        ~meta
        ~authorize_external_effect:allow_external_effect
        ~start_exempt:(fun continue -> continue ())
        ~name:"keeper_voice_speak"
        ~args:(`Assoc [ "message", `String message ])
        ()
      |> Yojson.Safe.from_string)

let field json name =
  match Yojson.Safe.Util.member name json with
  | `String value -> Some value
  | `Null -> None
  | other -> Some (Yojson.Safe.to_string other)

let test_a_clip_nobody_played_is_synthesized () =
  let json = speak ~local_playback:false ~message:"아무도 틀지 않은 문장입니다." in
  Alcotest.(check (option string))
    (Printf.sprintf "status (%s)" (Yojson.Safe.to_string json))
    (Some "synthesized") (field json "status");
  Alcotest.(check (option string)) "playback" (Some "skipped")
    (field json "local_playback_status");
  Alcotest.(check (option string)) "and why" (Some "local playback disabled for agent")
    (field json "local_playback_reason");
  Alcotest.(check bool) "the clip is still offered to a browser" true
    (Option.is_some (field json "audio_url"))

let test_a_clip_this_host_played_is_spoken () =
  let json = speak ~local_playback:true ~message:"이 컴퓨터에서 재생된 문장입니다." in
  Alcotest.(check (option string))
    (Printf.sprintf "status (%s)" (Yojson.Safe.to_string json))
    (Some "spoken") (field json "status");
  Alcotest.(check (option string)) "playback" (Some "played")
    (field json "local_playback_status");
  Alcotest.(check bool) "with how long it played" true
    (Option.is_some (field json "played_seconds"))

let test_the_status_words_read_back () =
  List.iter
    (fun completion ->
      let word = Voice_bridge.agent_speak_completion_to_string completion in
      Alcotest.(check bool) word true
        (Voice_bridge.agent_speak_completion_of_string word = Some completion))
    [ Voice_bridge.Spoken; Voice_bridge.Synthesized; Voice_bridge.Dedup_skipped ];
  Alcotest.(check bool) "a word nobody writes is not read" true
    (Voice_bridge.agent_speak_completion_of_string "played" = None)

(* keeper_voice_clip makes the clip to send and keeps it as an attachment.
   Nothing on this host plays it, even with local playback on: every player
   the host could reach is a script that writes its name to [played]. *)
let test_a_clip_is_kept_and_not_played () =
  let players = Filename.concat base "clip-bin" in
  mkdir_p players;
  let played = Filename.concat base "clip-played" in
  let mp3 = Filename.concat base "clip.mp3" in
  (* Three silent MPEG-1 Layer III frames at 128 kbps, 44.1 kHz stereo. *)
  let frame = "\xff\xfb\x90\x00" ^ String.make 413 '\000' in
  write mp3 (frame ^ frame ^ frame);
  write ~perm:0o755 (Filename.concat players "curl")
    (Printf.sprintf
       "#!/bin/sh\n\
        while [ \"$#\" -gt 0 ]; do\n\
        \  if [ \"$1\" = \"-o\" ]; then output=\"$2\"; fi\n\
        \  shift\n\
        done\n\
        cat > /dev/null\n\
        cp %s \"$output\"\n\
        printf '200\\naudio/mpeg'\n"
       (Filename.quote mp3));
  List.iter
    (fun player ->
      write ~perm:0o755 (Filename.concat players player)
        (Printf.sprintf "#!/bin/sh\necho %s >> %s\n" player (Filename.quote played)))
    [ "afplay"; "ffplay"; "mpg123"; "play"; "open"; "say" ];
  write runtime_toml
    {|[voice.tts]
default_voice = "speaker"
[[voice.tts.endpoints]]
id = "clip-fixture"
kind = "openai_compat"
model = "speech"
base_url = "https://voice.invalid"
api_key_env = "MASC_TEST_CLIP_KEY"
enabled = true

[voice.local_playback]
enabled = true
|};
  Unix.putenv "MASC_TEST_CLIP_KEY" "fixture-clip-key";
  Config_dir_resolver.reset ();
  let path = Sys.getenv "PATH" in
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" path) @@ fun () ->
  Unix.putenv "PATH" (players ^ ":/bin");
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
      let json =
        Masc.Keeper_tool_voice_runtime.handle_voice_tool
          ~config:(Masc.Workspace.default_config base)
          ~meta
          ~authorize_external_effect:allow_external_effect
          ~start_exempt:(fun continue -> continue ())
          ~name:"keeper_voice_clip"
          ~args:(`Assoc [ "message", `String "보내기만 하는 음성입니다." ])
          ()
        |> Yojson.Safe.from_string
      in
      Alcotest.(check (option string))
        (Printf.sprintf "status (%s)" (Yojson.Safe.to_string json))
        (Some "synthesized") (field json "status");
      Alcotest.(check (option string)) "no playback was tried" None
        (field json "local_playback_status");
      Alcotest.(check bool) "no player ran" false (Sys.file_exists played);
      match field json "attachment_id" with
      | None -> Alcotest.fail "the clip has no attachment_id"
      | Some id ->
        let store = Attachment_store.create ~base_path:base in
        (match
           Attachment_store.get_meta_by_sha256 store
             ~sha256:(Result.get_ok (Attachment_store.parse_id id))
         with
         | Ok (Some (stored : Attachment_store.meta)) ->
           Alcotest.(check string) "an MP3, read from the bytes" "audio/mpeg"
             (Attachment_store.mime_type_of_content stored.content);
           Alcotest.(check bool) "the Keeper's ephemeral file" true
             (stored.retention = Attachment_store.Ephemeral { keeper = "speaker" })
         | Ok None -> Alcotest.fail "the clip is not in the attachment store"
         | Error error -> Alcotest.fail (Attachment_store.get_error_to_string error)))

(* The sentence goes to a speech service, and its clip says it aloud wherever it
   is posted. The service gets the Keeper's secret masked, and what is reviewed
   before a speak is that same sentence. *)
let test_a_secret_is_not_sent_to_be_spoken () =
  let value = "Zq81mmTPfk22" in
  let masked = "비밀번호는 [REDACTED] 입니다." in
  (match
     Masc.Keeper_secret_projection.set_env_entry ~base_path:base ~keeper_name:"speaker"
       ~scope:Masc.Keeper_secret_projection.Keeper_secret ~name:"TEST_PASSWORD" ~value
   with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  let service = Filename.concat base "speech-service" in
  mkdir_p service;
  let mp3 = Filename.concat service "clip.mp3" in
  let request = Filename.concat service "request.json" in
  (* Three silent MPEG-1 Layer III frames at 128 kbps, 44.1 kHz stereo. *)
  let frame = "\xff\xfb\x90\x00" ^ String.make 413 '\000' in
  write mp3 (frame ^ frame ^ frame);
  write ~perm:0o755 (Filename.concat service "curl")
    (Printf.sprintf
       "#!/bin/sh\n\
        while [ \"$#\" -gt 0 ]; do\n\
        \  case \"$1\" in\n\
        \    -o) output=\"$2\" ;;\n\
        \    --data-binary) cp \"${2#@}\" %s ;;\n\
        \  esac\n\
        \  shift\n\
        done\n\
        cat > /dev/null\n\
        cp %s \"$output\"\n\
        printf '200\\naudio/mpeg'\n"
       (Filename.quote request) (Filename.quote mp3));
  write runtime_toml
    {|[voice.tts]
default_voice = "speaker"
[[voice.tts.endpoints]]
id = "speech-fixture"
kind = "openai_compat"
model = "speech"
base_url = "https://voice.invalid"
api_key_env = "MASC_TEST_SPEECH_KEY"
enabled = true
|};
  Unix.putenv "MASC_TEST_SPEECH_KEY" "fixture-speech-key";
  Config_dir_resolver.reset ();
  let path = Sys.getenv "PATH" in
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" path) @@ fun () ->
  Unix.putenv "PATH" (service ^ ":/bin");
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Process_eio.init
    ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
      let reviewed = ref None in
      let review ~operation:_ ~input ~call_summary ~continue =
        reviewed := Some (field input "message", call_summary);
        continue ()
      in
      List.iter
        (fun name ->
          let json =
            Masc.Keeper_tool_voice_runtime.handle_voice_tool
              ~config:(Masc.Workspace.default_config base)
              ~meta
              ~authorize_external_effect:review
              ~start_exempt:(fun continue -> continue ())
              ~name
              ~args:(`Assoc [ "message", `String ("비밀번호는 " ^ value ^ " 입니다.") ])
              ()
            |> Yojson.Safe.from_string
          in
          Alcotest.(check (option string))
            (Printf.sprintf "%s made its clip (%s)" name (Yojson.Safe.to_string json))
            (Some "synthesized") (field json "status");
          let sent = Yojson.Safe.from_file request in
          Sys.remove request;
          Alcotest.(check (option string)) (name ^ " sends the masked sentence")
            (Some masked) (field sent "input"))
        [ "keeper_voice_speak"; "keeper_voice_clip" ];
      Alcotest.(check (option (pair (option string) (option string))))
        "the review reads what is spoken" (Some (Some masked, Some masked)) !reviewed)

let check_mcp_browser_audio ~reply ~check_calls ~mp3 =
  let module Speak = Masc.Voice_speak in
  let tts =
    match Voice_config.load_detailed () with
    | Ok { tts = Some tts; _ } -> tts
    | Ok { tts = None; _ } | Error _ -> Alcotest.fail "missing fixture TTS"
  in
  let mcp text =
    reply "audio";
    let envelope =
      `Assoc ["result", `Assoc ["content", `List [`Assoc ["text", `String text]]]]
    in
    let open Result.Syntax in
    let* result = Speak.extract_mcp_result envelope in
    Speak.with_mcp_browser_audio ~account_request:Runtime_account_access.Operator_call
      ~tts ~agent_id:"speaker" ~message:"browser audio" ~audio_device:None result
  in
  List.iter (fun text ->
    Alcotest.(check bool) "malformed completion refused" true (Result.is_error (mcp text));
    check_calls "") ["bad JSON"; "{}"; {|{"status":"unexpected"}|}];
  List.iter (fun text ->
    Alcotest.(check bool) "existing result unchanged" true
      (mcp text = Ok (Yojson.Safe.from_string text));
    check_calls "")
    [ {|{"status":"dedup_skipped"}|}; {|{"status":"spoken","audio_file":"existing.mp3"}|} ];
  List.iter (fun text ->
    let response = mcp text |> Result.get_ok in
    let path = field response "audio_file" |> Option.get in
    Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
      check_calls "first\n";
      Alcotest.(check string) "one playable browser clip" mp3
        (In_channel.with_open_bin path In_channel.input_all)))
    [ {|{"status":"spoken"}|}; {|{"status":"synthesized"}|} ]

let test_opened_clip_survives_an_exception () =
  let players = Filename.concat base "only-open" in
  mkdir_p players;
  let opened = Filename.concat base "opened" in
  write ~perm:0o755 (Filename.concat players "open")
    (Printf.sprintf "#!/bin/sh\nprintf '%%s' \"$1\" > %s\n" (Filename.quote opened));
  let audio_file = Filename.concat base "handoff.wav" in
  write audio_file wav_bytes;
  write runtime_toml (voice_section ~local_playback:true);
  Config_dir_resolver.reset ();
  let path = Sys.getenv "PATH" in
  Fun.protect ~finally:(fun () -> Unix.putenv "PATH" path) @@ fun () ->
  Unix.putenv "PATH" players;
  Eio_main.run @@ fun env ->
  Process_eio.init ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  let handoff ~on_opened =
    match Voice_bridge_core.run_local_playback ~on_opened ~agent_id:"speaker"
            ~message:"handed off" ~audio_file () with
    | `Opened _ -> raise Exit
    | _ -> Alcotest.fail "expected the test opener to accept the clip"
  in
  (match Masc.Voice_speak.with_pending_clip audio_file handoff with
   | exception Exit -> ()
   | _ -> Alcotest.fail "the exception following the handoff was swallowed");
  let read path = In_channel.with_open_bin path In_channel.input_all in
  Alcotest.(check string) "the opener received the audio path" audio_file (read opened);
  Alcotest.(check string) "the application can still read the clip" wav_bytes (read audio_file)

let test_runtime_voice_failures () =
  let module Failure = Masc.Voice_render_error in
  let render message =
    Voice_bridge.render_audio ~account_request:Runtime_account_access.Operator_call
      ~agent_id:"speaker" ~message
  in
  let expect ~status expected message =
    match render message with
    | Ok path -> Sys.remove path; Alcotest.fail "a refused clip reached playback"
    | Error reason ->
      let json = Failure.to_json reason in
      Alcotest.(check (option string)) "diagnosis received by the CLI"
        (Some expected) (Option.map Failure.code (Failure.of_json ~status json));
      Alcotest.(check bool) "provider text is private" false
        (String.contains (Yojson.Safe.to_string json) '#')
  in
  write runtime_toml (voice_section ~local_playback:false);
  Config_dir_resolver.reset ();
  expect ~status:400 "empty_message" " ";
  expect ~status:503 "no_tts_configured" "hello";
  let first = {|[voice.tts]
default_voice = "speaker"
[[voice.tts.endpoints]]
id = "fixture"
kind = "openai_compat"
model = "speech"
base_url = "https://voice.invalid"
api_key_env = "MASC_TEST_RENDER_KEY"
enabled = true
|} in
  let second = {|[[voice.tts.endpoints]]
id = "fallback"
kind = "openai_compat"
model = "other-speech"
base_url = "https://fallback.invalid"
api_key_env = "MASC_TEST_RENDER_KEY"
enabled = true
|} in
  (* Three silent MPEG-1 Layer III frames at 128 kbps, 44.1 kHz stereo. *)
  let frame = "\xff\xfb\x90\x00" ^ String.make 413 '\000' in
  let mp3 = frame ^ frame ^ frame in
  let template = Filename.concat base "template.mp3" in
  let calls = Filename.concat base "render-calls" in
  write template mp3;
  Unix.putenv "MASC_TEST_RENDER_MP3" template;
  Unix.putenv "MASC_TEST_RENDER_KEY" "fixture-private-key";
  Unix.putenv "MASC_TEST_RENDER_CALLS" calls;
  write ~perm:0o755 (Filename.concat bin "curl")
    {|#!/bin/sh
mode="$MASC_TEST_RENDER_MODE"
endpoint=first
while [ "$#" -gt 0 ]; do
  case "$1" in
    *fixture-private-key*) exit 91 ;;
    --header) shift; [ "$1" = "@-" ] || exit 92; from_stdin=1 ;;
    --data-binary) shift; body="${1#@}" ;;
    https://fallback.invalid/*) mode=audio; endpoint=second ;;
    -o) shift; output="$1" ;;
  esac
  shift
done
[ "$from_stdin" = 1 ] || exit 93
case "$(cat)" in *"Authorization: Bearer fixture-private-key"*) ;; *) exit 94 ;; esac
echo "$endpoint" >> "$MASC_TEST_RENDER_CALLS"
case "$mode" in
  cancel)
    echo incomplete > "$output"
    printf '%s\n%s\n' "$output" "$body" > "$MASC_TEST_RENDER_CALLS.files"
    : > "$MASC_TEST_RENDER_CALLS.ready"
    exec /bin/sleep 15 ;;
  write) echo incomplete > "$output"; exit 23 ;;
  timeout) exit 28 ;;
  deadline) exit 124 ;;
  refused) echo '#private' > "$output"; printf '429\napplication/json'; exit 0 ;;
  non_audio) cp "$MASC_TEST_RENDER_MP3" "$output"; printf '200\napplication/json'; exit 0 ;;
  bad_mp3) printf '%0256d' 0 > "$output" ;;
  missing) ;;
  audio) cp "$MASC_TEST_RENDER_MP3" "$output" ;;
  *) exit 95 ;;
esac
printf '200\naudio/mpeg'
|};
  let reply mode =
    write calls "";
    Unix.putenv "MASC_TEST_RENDER_MODE" mode
  in
  write runtime_toml first;
  Config_dir_resolver.reset ();
  Eio_main.run @@ fun env ->
  Process_eio.init ~cwd_default:(Eio.Stdenv.cwd env)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  List.iter (fun (mode, code) -> reply mode; expect ~status:503 code "hello")
    [ "refused", "provider_http_429"; "non_audio", "invalid_audio"; "bad_mp3", "invalid_audio"
    ; "timeout", "provider_timeout"; "deadline", "provider_timeout" ];
  write runtime_toml (first ^ second);
  Config_dir_resolver.reset ();
  let check_calls expected =
    Alcotest.(check string) "provider attempts" expected
      (In_channel.with_open_bin calls In_channel.input_all)
  in
  List.iter (fun mode ->
    reply mode;
    expect ~status:503 "clip_unavailable" "hello";
    check_calls "first\n") ["write"; "missing"];
  let clock = Eio.Stdenv.clock env in
  let cancel_partial ?(playing = false) label run =
    reply (if playing then "audio" else "cancel");
    let ready = calls ^ ".ready" in
    let cancelled = ref false in
    let files = ref [] in
    let rec wait_for_write () =
      if Sys.file_exists ready then (
        Sys.remove ready;
        files := In_channel.with_open_bin (calls ^ ".files") In_channel.input_lines;
        Alcotest.(check int) "files owned by this stage"
          (if playing then 1 else 2) (List.length !files);
        List.iter (fun path -> Alcotest.(check bool) "written" true (Sys.file_exists path)) !files)
      else (Eio.Time.sleep clock 0.005; wait_for_write ())
    in
    Eio.Time.with_timeout_exn clock 5. (fun () ->
      Eio.Fiber.first
        (fun () ->
          try run (); Alcotest.fail (label ^ " returned after cancellation") with
          | Eio.Cancel.Cancelled _ as exn -> cancelled := true; raise exn)
        wait_for_write);
    Alcotest.(check bool) (label ^ " propagated cancellation") true !cancelled;
    check_calls "first\n";
    List.iter (fun path ->
      Alcotest.(check bool) (label ^ " removed temporary file") false (Sys.file_exists path)) !files
  in
  check_mcp_browser_audio ~reply ~check_calls ~mp3;
  reply "refused";
  match render "hello" with
  | Error reason -> Alcotest.fail (Failure.code reason)
  | Ok path ->
    Fun.protect ~finally:(fun () -> Sys.remove path) (fun () ->
      check_calls "first\nsecond\n";
      let account_request = Runtime_account_access.Operator_call in
      cancel_partial "render" (fun () -> ignore (render "cancel render"));
      cancel_partial "probe" (fun () ->
        ignore
          (Voice_bridge.probe_tts ~account_request ~settings:Voice_bridge.Operator_workspace
             ~message:"cancel probe" ()));
      let say message =
        Voice_bridge.agent_speak ~clock ~account_request
          ~agent_id:"speaker" ~message ()
      in
      cancel_partial "speak" (fun () -> ignore (say "cancel speak"));
      (* The request directory is unusable, but the audio directory still works.
         The configured command can synthesize without a temporary JSON file. *)
      reply "audio";
      write runtime_toml (first ^ command_endpoint);
      Config_dir_resolver.reset ();
      let previous = Filename.get_temp_dir_name () in
      let fallback =
        Fun.protect ~finally:(fun () -> Filename.set_temp_dir_name previous) (fun () ->
          Filename.set_temp_dir_name template;
          expect ~status:503 "clip_unavailable" "no writable request directory";
          say "before the HTTP request")
      in
      check_calls "";
      let fallback = match fallback with Ok value -> value | Error detail -> Alcotest.fail detail in
      let wav = field fallback.payload "audio_file" |> Option.get in
      Alcotest.(check string) "the configured fallback synthesized the clip" wav_bytes
        (In_channel.with_open_bin wav In_channel.input_all);
      let player = Filename.concat bin "afplay" in
      let original = In_channel.with_open_bin player In_channel.input_all in
      write runtime_toml (first ^ second ^ "\n[voice.local_playback]\nenabled = true\n");
      Config_dir_resolver.reset ();
      Fun.protect ~finally:(fun () -> write player original) (fun () ->
        write player {|#!/bin/sh
printf '%s\n' "$1" > "$MASC_TEST_RENDER_CALLS.files"
: > "$MASC_TEST_RENDER_CALLS.ready"
exec /bin/sleep 15
|};
        cancel_partial ~playing:true "playback" (fun () -> ignore (say "playing"));
        let repeated = say "playing" |> Result.get_ok in
        Alcotest.(check bool) "interrupted playback is not restarted" true
          (repeated.completion = Voice_bridge.Dedup_skipped);
        check_calls "first\n");
      Alcotest.(check string) "only successful audio is returned" mp3
        (In_channel.with_open_bin path In_channel.input_all))

let () =
  Alcotest.run
    "voice speak status"
    [ ( "what the model is told"
      , [ Alcotest.test_case "a clip nobody played is synthesized" `Quick
            test_a_clip_nobody_played_is_synthesized
        ; Alcotest.test_case "a clip this host played is spoken" `Quick
            test_a_clip_this_host_played_is_spoken
        ; Alcotest.test_case "a clip to send is kept and not played" `Quick
            test_a_clip_is_kept_and_not_played
        ; Alcotest.test_case "a secret is not sent to be spoken" `Quick
            test_a_secret_is_not_sent_to_be_spoken
        ; Alcotest.test_case "the status words read back" `Quick
            test_the_status_words_read_back
        ; Alcotest.test_case "runtime voice distinguishes private provider failures" `Quick
            test_runtime_voice_failures
        ; Alcotest.test_case "a successful open transfers ownership immediately" `Quick
            test_opened_clip_survives_an_exception
        ] )
    ]
