open Cmdliner

let voice_probe_lines attempts =
  List.map
    (fun (attempt : Masc.Voice_bridge.probe_attempt) ->
      Printf.sprintf
        "  %-22s %-18s %s"
        attempt.Masc.Voice_bridge.endpoint_id
        (Voice_config.string_of_endpoint_kind attempt.Masc.Voice_bridge.kind)
        (Masc.Voice_bridge.probe_outcome_to_string attempt.Masc.Voice_bridge.outcome))
    attempts

let voice_probe_answered attempts =
  List.exists
    (fun (attempt : Masc.Voice_bridge.probe_attempt) ->
      match attempt.Masc.Voice_bridge.outcome with
      | Masc.Voice_bridge.Answered _ -> true
      | Masc.Voice_bridge.Refused _ | Masc.Voice_bridge.Skipped _ -> false)
    attempts

let voice_verify_show heading = function
  | Ok [] ->
    print_endline heading;
    print_endline "  no endpoints are configured in this section"
  | Ok attempts ->
    print_endline heading;
    List.iter print_endline (voice_probe_lines attempts)
  | Error reason ->
    print_endline heading;
    print_endline ("  " ^ reason)

let with_voice_context run =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      Masc_http_client.with_scoped_pool ~sw ~env run))

let unreachable_failure (why : Masc_cli_runtime_config_remote.unreachable) =
  match why with
  | Server_not_running ->
    "server_not_running", "The workspace server is not running. Start it, then run this again."
  | Server_unavailable reason -> "server_unavailable", reason
  | Session_unavailable -> "session_unavailable", "No local operator session is available"

let render_failure (error : Masc_cli_runtime_config_remote.voice_error) =
  match error with
  | Render_unreachable why -> unreachable_failure why
  | Request_failed reason -> "request_failed", reason
  | Render_failed error ->
    let code = Masc.Voice_render_error.code error in
    code, "The workspace could not render voice audio (" ^ code ^ ")"
  | Http_status status ->
    Printf.sprintf "http_%d" status,
    Printf.sprintf "The workspace could not render voice audio (HTTP %d)" status
  | Invalid_audio -> "invalid_audio", "The workspace did not return audio"
  | Empty_audio -> "empty_audio", "The workspace returned an empty clip"

let with_status status_fd run =
  (* Reopen only an inherited descriptor, without creating or truncating a
     file. stdout remains exclusively the answer and stderr is for the
     terminal. *)
  match status_fd with
  | None -> run None
  | Some fd when fd <= 2 ->
    prerr_endline "Use an inherited descriptor separate from stdin, stdout and stderr.";
    2
  | Some fd ->
    let path = Printf.sprintf "/dev/fd/%d" fd in
    (match Out_channel.open_gen [ Open_wronly; Open_binary ] 0 path with
     | exception Sys_error reason -> prerr_endline reason; 2
     | channel ->
       Fun.protect ~finally:(fun () -> close_out channel) (fun () -> run (Some channel)))

let voice_render_exit base_path port agent_id status_fd =
  with_status status_fd @@ fun status ->
  let module Remote = Masc_cli_runtime_config_remote in
  let result =
    Remote.with_client (fun ~clock ->
      let open Result.Syntax in
      let* server =
        Remote.find_voice_server ~clock ~base_path ~port
        |> Result.map_error (fun why -> Remote.Render_unreachable why)
      in
      Remote.render_voice ~clock server ~agent_id ~message:(In_channel.input_all stdin))
  in
  match result with
  | Error error ->
    let code, reason = render_failure error in
    Printf.eprintf "%s\n%!" reason;
    Option.iter (fun channel -> output_string channel code) status;
    1
  | Ok bytes ->
    set_binary_mode_out stdout true;
    output_string stdout bytes;
    flush stdout;
    0

(* Made by each command, not once: Cmdliner lists a command's options in the
   order they were made. *)
let status_fd_option () =
  Arg.(value & opt (some int) None & info ["status-fd"] ~docv:"FD"
    ~doc:"Write a body-free failure code to this inherited file descriptor on error.")

let voice_render_cmd =
  let agent = Arg.(required & opt (some string) None & info ["agent"] ~docv:"KEEPER"
    ~doc:"Keeper whose configured voice to use.") in
  let status_fd = status_fd_option () in
  Cmd.v (Cmd.info "voice-render" ~doc:"Render text on stdin with the workspace TTS and write audio to stdout.")
    Term.(const voice_render_exit $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ agent $ status_fd)

type transcribe_failure =
  { code : string
  ; reason : string
  ; recording : Voice_transcription_exit.t
  }

let transcribe_failure (error : Masc_cli_runtime_config_remote.transcribe_error) =
  match error with
  | Transcribe_unreachable why ->
    let code, reason = unreachable_failure why in
    { code; reason; recording = Not_sent }
  | Transcribe_not_sent reason -> { code = "not_sent"; reason; recording = Not_sent }
  | Transcribe_refused { status; sentence } ->
    { code = Printf.sprintf "refused_%d" status; reason = sentence; recording = Not_sent }
  | Transcribe_unanswered reason ->
    { code = "request_failed"; reason; recording = May_have_been_sent }
  | Transcribe_failed failure ->
    { code = Masc.Voice_transcription_failure.code failure
    ; reason =
        "The workspace could not transcribe the recording: "
        ^ Masc.Voice_transcription_failure.message failure
    ; recording =
        (match failure with
         | Empty_audio | Invalid_hints _ | Not_set_up _ -> Not_sent
         | Services_failed _ -> May_have_been_sent)
    }
  | Transcribe_http_status status ->
    { code = Printf.sprintf "http_%d" status
    ; reason = Printf.sprintf "The workspace could not transcribe the recording (HTTP %d)" status
    ; recording = May_have_been_sent
    }
  | Transcribe_unreadable ->
    { code = "invalid_answer"
    ; reason = "The workspace did not return a transcript"
    ; recording = May_have_been_sent
    }

(* What the command is about to send. An [Error] is found before anything is. *)
let recording_to_send ~path ~languages ~names =
  let open Result.Syntax in
  let refused code reason = { code; reason; recording = Not_sent } in
  let* hints =
    Voice_transcription_hints.make ~languages ~names
    |> Result.map_error (refused "invalid_hints")
  in
  let* recording =
    match In_channel.with_open_bin path In_channel.input_all with
    | recording -> Ok recording
    | exception Sys_error reason -> Error (refused "unreadable_recording" reason)
  in
  let container = Voice_runtime_overlay.audio_container_of_leading_bytes recording in
  match Voice_runtime_overlay.audio_container_content_type container with
  | Some content_type -> Ok (hints, content_type, recording)
  | None ->
    Error
      (refused
         "unsupported_recording"
         (Printf.sprintf "%s is not a WAV, FLAC, MP3, WebM, Ogg Opus or MP4 recording" path))

let voice_transcribe_exit base_path port path languages names status_fd =
  with_status status_fd @@ fun status ->
  let module Remote = Masc_cli_runtime_config_remote in
  let result =
    let open Result.Syntax in
    let* hints, content_type, recording = recording_to_send ~path ~languages ~names in
    Remote.with_client (fun ~clock ->
      let* server =
        Remote.find_voice_server ~clock ~base_path ~port
        |> Result.map_error (fun why -> Remote.Transcribe_unreachable why)
      in
      Remote.transcribe_voice ~clock server ~hints ~content_type ~recording)
    |> Result.map_error transcribe_failure
  in
  match result with
  | Error { code; reason; recording } ->
    prerr_endline reason;
    (match recording with
     | Not_sent -> ()
     | May_have_been_sent ->
       prerr_endline "The recording may already have been sent to a transcription service.");
    Option.iter (fun channel -> output_string channel code) status;
    Voice_transcription_exit.status recording
  | Ok answer ->
    print_endline (Yojson.Safe.to_string answer);
    0

let voice_transcribe_cmd =
  let recording =
    Arg.(required & pos 0 (some string) None & info [] ~docv:"FILE"
      ~doc:"Recording to transcribe: WAV, FLAC, MP3, WebM, Ogg Opus or MP4.")
  in
  let languages =
    Arg.(value & opt_all string [] & info ["language"] ~docv:"CODE"
      ~doc:"Two-letter code of a language spoken in the recording, such as ko. Repeat it for each \
            language.")
  in
  let names =
    Arg.(value & opt_all string [] & info ["name"] ~docv:"NAME"
      ~doc:"A name that may be said in the recording, written the way the transcript should write \
            it. Repeat it for each name.")
  in
  let status_fd = status_fd_option () in
  Cmd.v
    (Cmd.info
       "voice-transcribe"
       ~doc:"Transcribe a recording with the workspace STT and write the answer to stdout as JSON."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "The running workspace server sends the recording to the enabled endpoints of \
              [voice.stt] in order, until one answers. The answer has the text, the endpoint that \
              wrote it, and, when --language or --name was given, hints: sent, or not_taken when \
              that endpoint takes no hints and was asked without them."
         ; `P
             "On failure --status-fd gets one of these codes."
         ; `P
             "With exit status 3: invalid_hints, unreadable_recording, unsupported_recording, \
              server_not_running, server_unavailable, session_unavailable, not_sent, empty_audio, \
              not_set_up and refused_ with an HTTP status. The recording was not sent to a \
              transcription service."
         ; `P
             "With exit status 1: services_failed, request_failed, invalid_answer and http_ with a \
              status. It may have been sent. The message on stderr says so too."
         ; `P
             "The server takes a request of up to transport.max_body_bytes, 20 MiB unless it is \
              changed."
         ])
    Term.(const voice_transcribe_exit $ Masc_cli_workspace.base_path $ Masc_cli_workspace.port $ recording $ languages $ names $ status_fd)

let voice_verify_cmd_exit message audio agent as_json () =
  (* The keeper whose voice is being checked, when one is named. A voice is
     resolved per keeper and per endpoint, so "does this configuration work"
     and "does this keeper have the voice I gave it" are different questions
     -- and for say only the second one can catch a wrong name, because say
     speaks in another voice rather than failing on one it does not have. The
     probe looks the name up in say's own list and refuses one that is not
     there. *)
  (* Under an event loop, because a voice_mcp endpoint is asked over the same
     MCP HTTP client a turn uses, and that client needs a switch, a clock and
     a connection pool. The HTTP and command kinds run a process and do not
     depend on it. *)
  (* A command the operator runs: it asks as the operator. A process that
     published no access, or a base path set up for accounts, still refuses
     the key of the host (plan D2-4). *)
  let account_request = Runtime_account_access.Operator_call in
  let tts, stt =
    with_voice_context (fun () ->
          let tts =
            match agent with
            | Some agent_id ->
              Masc.Voice_bridge.probe_tts ~account_request ~agent_id ~message ()
            | None -> Masc.Voice_bridge.probe_tts ~account_request ~message ()
          in
          let stt =
            Option.map
              (fun audio_file ->
                audio_file, Masc.Voice_bridge.probe_stt ~account_request ~audio_file ())
              audio
          in
          tts, stt)
  in
  let section name = function
    | Ok attempts -> name, `List (List.map Masc.Voice_bridge.probe_attempt_json attempts)
    | Error reason -> name, `Assoc [ "error", `String reason ]
  in
  if as_json
  then
    print_endline
      (Yojson.Safe.to_string
         (`Assoc
           (section "tts" tts
            :: (match stt with
                | Some (_, result) -> [ section "stt" result ]
                | None -> []))))
  else (
    voice_verify_show "tts" tts;
    match stt with
    | None ->
      print_newline ();
      print_endline "stt";
      print_endline "  not probed. Pass --audio FILE to have each endpoint transcribe one."
    | Some (audio_file, result) ->
      print_newline ();
      voice_verify_show (Printf.sprintf "stt  (%s)" audio_file) result);
  let answered = function
    | Ok attempts -> voice_probe_answered attempts
    | Error _ -> false
  in
  let anything_answered =
    answered tts
    ||
    match stt with
    | Some (_, result) -> answered result
    | None -> false
  in
  if anything_answered then 0 else 1

let voice_verify_cmd =
  (* The four options are made here, not at the top of the module, because
     Cmdliner lists a command's options in the order they were made, and
     [--base-path] is made earlier in [main_eio]. At the top of the module
     they would come before it in the completion list. *)
  let message =
    Arg.(
      value
      & opt string "음성 연결을 확인합니다"
      & info
          [ "message" ]
          ~docv:"TEXT"
          ~doc:
            "Sentence each TTS endpoint is asked to synthesize. Say it in the language \
             you actually use: an endpoint can answer for one language and not another.")
  in
  let audio =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "audio" ]
          ~docv:"FILE"
          ~doc:
            "Audio file each STT endpoint is asked to transcribe. Without it, only TTS \
             is probed.")
  in
  let agent =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "agent" ]
          ~docv:"KEEPER"
          ~doc:
            "Probe with the voice this Keeper is mapped to, rather than the section \
             default. A voice is resolved per Keeper and per endpoint, so a mapping \
             that names a voice an endpoint does not have is only visible this way.")
  in
  let as_json =
    Arg.(
      value
      & flag
      & info [ "json" ] ~doc:"Emit one JSON object instead of the readable report.")
  in
  Cmd.v
    (Cmd.info
       "voice-verify"
       ~doc:"Ask every configured voice endpoint to answer, and report each separately."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "The fallback chain stops at the first endpoint that answers, so a chain \
              that works says nothing about the endpoints behind it: a dead fallback \
              looks healthy until the one in front of it goes away. This asks every \
              endpoint and reports each."
         ; `P
             "Exit status is 0 when at least one endpoint answered, 1 when none did. A \
              configuration that does not load is reported as the loader's own sentence."
         ])
    (* [workspace_published] comes last. A repeated option, a flag given a value
       and an option missing its value are rejected when that option's term runs,
       and Cmdliner stops there, so the environment is written only for a command
       line that parses. It has still run before [voice_verify_cmd_exit] starts. *)
    Term.(const voice_verify_cmd_exit $ message $ audio $ agent $ as_json $ Masc_cli_workspace.requested_workspace_published)
(* Turning voice on without a server running.

   The setup journey runs before there is anything to talk to over HTTP, and
   the two command kinds need no server of their own, so this writes the
   section through the same writer the route uses -- same revision guard, same
   refusal to publish a section the loader would reject.

   It writes only what it was asked for: listing is a separate mode because the
   journey has to show the voices before it can ask which one. *)
let voice_local_endpoint ~id ~kind =
  { Voice_config.id
  ; kind
  ; base_url = None
  ; mcp_url = None
  ; health_url = None
  ; api_key_env = None
  ; enabled = true
  ; timeout_seconds = None
  ; default_voice = None
  ; agent_voices = []
  ; command = None
  ; model = None
  }

let local_speaker = voice_local_endpoint ~id:"macos-say" ~kind:Voice_config.Macos_say
let local_listener = voice_local_endpoint ~id:"whisper-local" ~kind:Voice_config.Whisper_cli

(** Print the voices macOS [say] has as one JSON object; returns an exit code.
    Talks to no server. *)
let voice_local_voices_exit () =
  match
    Masc.Voice_bridge.list_voices
      ~account_request:Runtime_account_access.Operator_call
      local_speaker
  with
  | Error message ->
    prerr_endline message;
    1
  | Ok voices ->
    print_endline
      (Yojson.Safe.to_string
         (`Assoc
           [ "voices", `List (List.map Masc.Voice_bridge.catalogue_voice_json voices) ]));
    0

(* [local], unless an endpoint of another kind has its id: the writer edits the
   entry with that id whatever its kind is. *)
let unless_taken ~refuse (local : Voice_config.endpoint) stored =
  if
    List.exists
      (fun (id, kind) ->
        String.equal id local.Voice_config.id && kind <> Some local.Voice_config.kind)
      stored
  then
    Error
      (refuse
         (Printf.sprintf
            "The endpoint %s already names another provider; nothing was written."
            local.Voice_config.id))
  else Ok local

(* The changes voice-local-setup makes, decided against [ground]: the
   observation of the writer they go to. [Error] carries the exit code after
   the reason has been printed. *)
let voice_local_changes ~refuse (ground : Masc_cli_runtime_config_remote.voice_ground)
    speak_voice hear_model =
  match ground.standalone with
  (* The writer refuses this too, under its lock; said here first so nothing
     below is decided against a configuration this command cannot write. *)
  | Some path ->
    Error (refuse (Voice_setup.error_message (Voice_setup.Standalone_source_active path)))
  | None ->
      let open Result.Syntax in
      let* speaking =
        match speak_voice with
        | None -> Ok []
        | Some voice ->
          let* speaker = unless_taken ~refuse local_speaker ground.speaking in
          (* Where the choice is written decides whether per-keeper voices
             still reach this endpoint. {!Voice_setup.voice_placement} carries
             the reason and the measurement. *)
          let alongside = List.map snd ground.speaking in
          let endpoint_voice, section =
            match Voice_setup.voice_placement ~alongside ~adding:Voice_config.Macos_say with
            | Voice_setup.On_the_endpoint -> Some voice, []
            | Voice_setup.On_the_section ->
              None, [ Voice_setup.Set_tts_default_voice voice ]
          in
          let endpoint = { speaker with default_voice = endpoint_voice } in
          Ok (Voice_setup.Put_endpoint (Voice_setup.Tts, endpoint) :: section)
      in
      let* hearing =
        match hear_model with
        | None -> Ok []
        | Some model ->
          let* listener = unless_taken ~refuse local_listener ground.hearing in
          (* The file goes on the whisper-cli endpoint. Written as the
             section's default_model it became the model name every provider
             endpoint in the section was asked for, which is why this used to
             refuse whenever one was there. *)
          Ok [ Voice_setup.Put_endpoint (Voice_setup.Stt, { listener with model = Some model }) ]
      in
      match speaking @ hearing with
      | [] ->
          prerr_endline
            "Nothing to set up: pass --voice to speak, --model to listen, or both.";
          Error 2
      | changes -> Ok changes

(* With no process holding the workspace lease, the command is the writer: it
   reads the file, decides, and writes it itself. Then nothing else writes it
   and no reader is waiting to be told. *)
let voice_local_setup_locally ~refuse ~base_path
    speak_voice hear_model =
  let runtime_config_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  (* Voice is a section of the configuration [masc init] writes, so a directory
     that was never initialized has nowhere to put one. Checked here, by the
     file's existence, rather than read out of the writer's error: that error
     carries the exception as text, and telling "absent" from "unreadable" in it
     would mean matching a string. A file that exists and cannot be read still
     falls through to the writer's own sentence.

     Measured 2026-09-13 on an empty directory before this: exit 1 and
     [Sys_error("<path>: No such file or directory")], with nothing created. *)
  if not (Sys.file_exists runtime_config_path) then
    refuse
      (Printf.sprintf
         "No masc workspace at %s: %s does not exist. Run masc init --base-path %s \
          first, then this again."
         base_path runtime_config_path (Filename.quote base_path))
  else
  let standalone_path = Voice_config.voice_config_file_in base_path in
  match Voice_setup.observe ~runtime_config_path ~standalone_path with
  | Error error -> refuse (Voice_setup.error_message error)
  | Ok (revision, active) ->
    let ids_and_kinds =
      List.map (fun (endpoint : Voice_config.endpoint) ->
        endpoint.Voice_config.id, Some endpoint.Voice_config.kind)
    in
    let ground =
      { Masc_cli_runtime_config_remote.revision
      ; standalone =
          (match active with
           | Some (Voice_setup.Standalone_json path, _) -> Some path
           | None | Some (Voice_setup.Runtime_toml, _) -> None)
      ; speaking =
          (match Option.bind active (fun (_, config) -> config.Voice_config.tts) with
           | None -> []
           | Some (tts : Voice_config.tts_config) -> ids_and_kinds tts.Voice_config.endpoints)
      ; hearing =
          (match Option.bind active (fun (_, config) -> config.Voice_config.stt) with
           | None -> []
           | Some (stt : Voice_config.stt_config) -> ids_and_kinds stt.Voice_config.endpoints)
      }
    in
    match voice_local_changes ~refuse ground speak_voice hear_model with
    | Error code -> code
    | Ok changes ->
      (match
         Voice_setup.apply
           ~check_command_voices:Masc.Voice_bridge.check_command_voices
           ~runtime_config_path ~standalone_path
           ~expected_revision:revision changes
       with
       | Error error -> refuse (Voice_setup.error_message error)
       | Ok _revision ->
           print_endline "voice is configured";
           0)

(* RFC-0482 §3.2: while the process that holds the workspace lease announces
   the port as its server, it is the writer. The changes are decided against
   what the server holds, read from its voice route, because the server may
   resolve a different configuration file than this process would; they go
   back to the same route with the revision they were decided on. *)
(** Writes the voice section for a local speaking voice, a local
    transcription model, or both; returns an exit code. While a server holds the workspace and announces [port], the changes
    go through its voice route with the revision they were decided on.
    Otherwise this process writes the runtime.toml of [base_path].
    Nothing is written and 1 is returned when the writer cannot be found or
    read, when the workspace has no runtime.toml to write into, when a
    standalone voice file is in use, when the endpoint a voice ([macos-say]) or
    a model ([whisper-local]) goes to already names another provider, or when
    the writer refuses the change. 1 is also returned, with no claim about what
    was stored, when the server's answer to a setup request does not arrive. The
    empty request returns 2 only after those earlier checks have passed. *)
let voice_local_setup_exit ~base_path ~port
    speak_voice hear_model =
  let base_path = Env_config.normalize_masc_base_path_input base_path in
  let refuse message = prerr_endline message; 1 in
  let writer =
    match Unix.realpath base_path with
    | exception Unix.Unix_error _ -> Ok `Local
    | real_base_path ->
      Masc_cli_runtime_config_remote.with_client (fun ~clock ->
        match
          Masc_cli_runtime_config_remote.find_to_save ~clock ~base_path:real_base_path ~port
        with
        | Error message -> Error message
        | Ok Masc_cli_runtime_config_remote.No_server -> Ok `Local
        | Ok (Masc_cli_runtime_config_remote.Running_server server) ->
          Result.map
            (fun ground -> `Through_server (server, ground))
            (Masc_cli_runtime_config_remote.fetch_voice_ground ~clock server))
  in
  match writer with
  | Error message -> refuse message
  | Ok `Local ->
    voice_local_setup_locally ~refuse ~base_path
      speak_voice hear_model
  | Ok (`Through_server (server, (ground : Masc_cli_runtime_config_remote.voice_ground))) ->
    (match voice_local_changes ~refuse ground speak_voice hear_model with
     | Error code -> code
     | Ok changes ->
       (match
          Masc_cli_runtime_config_remote.with_client (fun ~clock ->
            Masc_cli_runtime_config_remote.apply_voice_setup ~clock server
              ~revision:ground.revision changes)
        with
        | Error message -> refuse message
        | Ok () ->
            print_endline "voice is configured through the running server";
            0))

let voice_local_setup_cmd =
  let voice =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "voice" ]
          ~docv:"NAME"
          ~doc:
            "Speak with this system voice. The name is the whole label say prints, \
             parentheses included, compared without regard to case. A name say does not \
             list is refused and nothing is written: say itself would speak it in another \
             voice without failing, and a bare name that exists in several languages \
             selects one of them silently.")
  in
  let model =
    Arg.(
      value
      & opt (some string) None
      & info
          [ "model" ]
          ~docv:"FILE"
          ~doc:"Listen with whisper-cli, loading this ggml model file.")
  in
  let list_voices =
    Arg.(
      value
      & flag
      & info
          [ "list-voices" ]
          ~doc:"Print the voices this machine has as JSON, and change nothing.")
  in
  Cmd.v
    (Cmd.info
       "voice-local-setup"
       ~doc:"Turn on voice that needs no server."
       ~man:
         [ `S Manpage.s_description
         ; `P
             "say is in the base system of every mac and whisper-cli comes from one brew \
              formula. Both run once and exit, so neither needs a server -- which is why \
              this can run during setup, before there is anything to talk to over HTTP."
         ; `P
             "While a server holds this workspace and announces the port, the changes go \
              to its voice setup route, which saves them and tells its readers. With \
              nothing holding the workspace, the command writes the file itself with the \
              same writer: the same revision guard, and the same refusal to publish a \
              section the loader would reject. A workspace held by any other process \
              stops the command."
         ])
    Term.(
      const (fun base_path requested_base_path cli_port voice model list_voices ->
        if list_voices then voice_local_voices_exit ()
        else
          (* Resolved here rather than by the shared [port] term: listing
             voices talks to no server, so a port setting it cannot read
             is no reason to refuse it. *)
          match Masc_cli_workspace.resolve_connection_port requested_base_path cli_port with
          | Error error ->
              prerr_endline (Workspace_connection.error_message error);
              1
          | Ok port ->
              voice_local_setup_exit ~base_path
                ~port:(Workspace_connection.to_int port)
                voice model)
      $ Masc_cli_workspace.base_path
      $ Masc_cli_workspace.requested_base_path
      $ Masc_cli_workspace.port_argument
      $ voice
      $ model
      $ list_voices)
