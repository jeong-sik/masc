open Keeper_meta_contract
open Keeper_tool_shared_runtime

(** Runtime adapter for client-intercepted voice agent tools.

    The string [name] arriving from the descriptor dispatch layer is
    parsed into a typed [voice_command] at the module boundary; every
    branch downstream operates on the variant. The OCaml type checker
    then forces every new variant to update [command_to_string] and
    the dispatch match in [handle], eliminating the silent-drift
    failure mode of an open string-classifier. *)

type voice_command =
  | Speak
  | Clip
  | Listen
  | Agent

(** Canonical enumeration. Must list every constructor of
    [voice_command]; adding a variant without appending here is the
    one remaining drift vector — guarded by
    [test_voice_command_descriptor_parity], which compares this list
    against the registered [keeper_voice_*] descriptors. *)
let all_commands : voice_command list =
  [ Speak; Clip; Listen; Agent ]

let command_to_string = function
  | Speak -> "keeper_voice_speak"
  | Clip -> "keeper_voice_clip"
  | Listen -> "keeper_voice_listen"
  | Agent -> "keeper_voice_agent"

(** Derived from [all_commands] + [command_to_string] so that adding a
    variant requires only the [command_to_string] branch + the
    [all_commands] entry — never a separate string-literal match. *)
let command_of_string (s : string) : voice_command option =
  List.find_opt (fun c -> String.equal (command_to_string c) s) all_commands

type external_effect_authorizer =
  operation:string ->
  input:Yojson.Safe.t ->
  call_summary:string option ->
  continue:(unit -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t

type exempt_starter = (unit -> Keeper_tool_execution.t) -> Keeper_tool_execution.t

(* The one argument a speak is for. Read once here for both the handler and
   the approval row: a [message] that is absent, not a string, or blank is
   not a speak, so there is nothing to play and nothing to state. *)
let speak_message_of_args (args : Yojson.Safe.t) =
  match args with
  | `Assoc fields ->
    (match List.assoc_opt "message" fields with
     | Some (`String message) ->
       (match String_util.trim_nonempty message with
        | Some message -> Ok message
        | None -> Error "message is blank")
     | Some _ -> Error "message must be a string"
     | None -> Error "message is missing")
  | _ -> Error "arguments must be an object"

(* What a speak approval is about, in one line: the first line of what would
   be said, whole. *)
let speak_call_summary ~message = String_util.first_nonblank_line message

(* Which way a speak leaves the tool. The Gate reviews it unless the keeper
   or the voice config exempts it; a config that does not load is a third
   answer, not "not exempt": no provider can be reached under it, so a review
   would approve nothing and hide why. The refusal carries the loader's own
   sentence from the one read that decided the route. A second read in the
   bridge would decide again, and a config repaired between the two reads
   would play without the review the first read denied.

   No voice config at all is the fourth answer, for the same reason as the
   third: there is no endpoint to speak through, so a review approves nothing
   and, once approved, the bridge fails the call as a runtime fault the model
   is told to report as one. The model is told instead that voice is not set
   up here, before anyone is asked to approve it.

   The config is read first, once, for every route. An exemption answers
   whether the Gate reviews a speak, not whether voice exists: an exempt
   keeper with no config used to reach the bridge and get the same runtime
   fault, one site of the two. *)
type speak_route =
  | Exempt_from_gate of Voice_bridge.prepared_speech
  | Reviewed_by_gate of Voice_bridge.prepared_speech
  | Refused_by_voice_config of string
  | Refused_voice_unavailable of string

let voice_not_configured_message =
  "voice is not configured in this workspace: no [voice] section in \
   runtime.toml and no voice_config.json, so there is no TTS endpoint to speak \
   through. Say it in text instead. An operator can enable voice by adding a \
   [voice] section whose tts.endpoints lists one."

(* The clip also goes into the attachment store as this Keeper's ephemeral
   file, so keeper_surface_post can send it to Discord as a voice message by
   the attachment_id this adds to the result. By then the utterance is spoken
   or recorded, so a store failure is reported in the result as
   attachment_error rather than failing the speak. The store reads the
   format from the bytes. *)
let with_clip_attachment ~base_dir ~keeper ~audio_file fields =
  let field, stored =
    match Fs_compat.load_file audio_file with
    | exception Sys_error detail ->
      ("attachment_error", `String ("clip read failed: " ^ detail)), []
    | bytes ->
      let store = Attachment_store.create ~base_path:base_dir in
      let filename =
        Option.map (fun (_, format) -> Voice_bridge_core.clip_attachment_filename format)
          (Voice_bridge_core.clip_of_path audio_file)
      in
      (match
         Attachment_store.put ?filename
           ~origin:Attachment_store.Model_generated ~created_by:keeper
           ~retention:(Attachment_store.Ephemeral { keeper }) store ~bytes
       with
       | Ok (stored : Attachment_store.meta) -> ("attachment_id", `String stored.id), [ stored ]
       | Error error ->
         ("attachment_error", `String (Attachment_store.put_error_to_string error)), [])
  in
  `Assoc (fields @ [ field ]), stored

let handle_speak_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(authorize_external_effect : external_effect_authorizer)
      ~(start_exempt : exempt_starter)
      ~(args : Yojson.Safe.t)
  =
  let provider =
    Safe_ops.json_string_opt "provider" args
    |> Option.map String.trim
    |> function
    | Some p when p <> "" -> Some p
    | _ -> None
  in
  let priority = max 1 (Safe_ops.json_int ~default:1 "priority" args) in
  let audio_device =
    Safe_ops.json_string_opt "audio_device" args
    |> Option.map String.trim
    |> function
    | Some d when d <> "" -> Some d
    | _ -> None
  in
  match speak_message_of_args args with
  | Error reason ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Workflow_rejection
      (error_json (reason ^ ". Good: message='Hello team.'. Bad: message=''."))
  | Ok message -> (
    match Eio_context.get_clock_opt () with
    | Some clock ->
      let run_speak prepared () =
        match
          Voice_bridge.speak_prepared prepared
            ~clock
            ~account_request:
              (Runtime_account_access.keeper_tool_request ~keeper_name:meta.name)
            ~message
            ~priority
            ?audio_device
            ()
        with
        | Ok
            { Voice_bridge.completion = Voice_bridge.Spoken | Voice_bridge.Synthesized
            ; payload = json
            } ->
          (* Record the utterance to the keeper's chat so a
             connected device can read AND hear it, not just the server's
             speakers. The audio clip carries the token of the synthesized
             file so the dashboard can fetch /api/v1/voice/audio/<token>. *)
          let base_dir = config.Workspace.base_path in
          let surface = Surface_ref.Dashboard { session_id = None } in
          let clip : Keeper_chat_store.audio_clip option =
            Option.bind (Json_util.get_string json "audio_file") (fun audio_file ->
              Keeper_chat_store.audio_clip_of_synthesized_file
                ~audio_file
                ~message_text:message
                ~device_id:audio_device)
          in
          (* The utterance is spoken or recorded by now, so a chat row that was
             not stored is told in the result rather than failing the speak. *)
          let chat_error =
            match
              Keeper_chat_store.append_assistant_message_result
                ~base_dir ~keeper_name:meta.name ~content:message ~surface ?audio:clip ()
            with
            | Ok _row_id -> []
            | Error detail -> [ "chat_error", `String detail ]
          in
          let json, stored =
            match json, Json_util.get_string json "audio_file" with
            | `Assoc fields, Some audio_file ->
              with_clip_attachment ~base_dir ~keeper:meta.name ~audio_file (fields @ chat_error)
            | `Assoc fields, None -> `Assoc (fields @ chat_error), []
            (* Not reached: a payload without a status is no speak result. *)
            | ( `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
              | `List _ ), _ -> json, []
          in
          Keeper_tool_execution.success (Yojson.Safe.to_string json)
          |> Keeper_tool_execution.with_made_attachments stored
        | Ok
            { Voice_bridge.completion = Voice_bridge.Dedup_skipped
            ; payload = json
            } ->
          Keeper_tool_execution.success (Yojson.Safe.to_string json)
        | Error err ->
          Keeper_tool_execution.failure
            ~class_:Tool_result.Runtime_failure
            (Tool_args.error_response_with
               [ "agent_id", `String meta.name
               ; "message", `String err
               ])
      in
      let route =
        match Voice_config.load_detailed () with
        | Error Voice_config.Not_configured ->
          Refused_voice_unavailable voice_not_configured_message
        | Error (Voice_config.Invalid reason) -> Refused_by_voice_config reason
        | Ok vcfg ->
          (match Voice_bridge.prepare_speech ~config:vcfg ~agent_id:meta.name ?provider () with
           | Error reason -> Refused_voice_unavailable reason
           | Ok prepared ->
             if meta.always_allow = Some true || meta.voice_always_allow = Some true
                || vcfg.gate.always_allow
             then Exempt_from_gate prepared
             else Reviewed_by_gate prepared)
      in
      (match route with
       | Exempt_from_gate prepared -> start_exempt (run_speak prepared)
       | Refused_by_voice_config reason ->
         Keeper_tool_execution.failure
           ~class_:Tool_result.Runtime_failure
           (Tool_args.error_response_with
              [ "agent_id", `String meta.name
              ; "message", `String reason
              ])
       | Refused_voice_unavailable reason ->
         Keeper_tool_execution.failure
           ~class_:Tool_result.Dependency_unavailable
           (Tool_args.error_response_with
              [ "agent_id", `String meta.name
              ; "message", `String reason
              ])
       | Reviewed_by_gate prepared ->
         (* Synchronous on purpose: the tool schema promises "blocks until
            playback finishes". The former fire-and-forget queue returned
            status="queued" immediately, so the model never saw playback
            complete and re-spoke the same content every sub-turn
            (2026-06-10 live voice-repeat incident). *)
         authorize_external_effect
           ~operation:(command_to_string Speak)
           ~input:args
           ~call_summary:(speak_call_summary ~message)
           ~continue:(run_speak prepared))
    | None ->
      Keeper_tool_execution.failure
        ~class_:Tool_result.Dependency_unavailable
        (Tool_args.error_response_with
           [ "agent_id", `String meta.name
           ; "reason", `String "speech_clock_unavailable"
           ; "message", `String "The speech clock is unavailable. No audio or text was sent."
           ]))

(* Listen opens the user's microphone window, so it never becomes a Gate
   request. An approval cycle outlives the recording window (auto_judge
   resolution is measured in tens of seconds, and a capture the model gave
   no timeout waits [Voice_capture.default_capture_timeout_seconds] for
   speech), and a post-approval replay would open the microphone after the
   user has stopped talking. Inbound speech is input collection, not an
   outbound effect; speak is the voice leaf that still goes to the Gate,
   where Auto_judge allows it as a local output and Manual parks it. *)
let handle_listen_with_outcome ~(meta : keeper_meta) ~(args : Yojson.Safe.t) ()
  =
  (* No timeout named is the bridge's default, which is the number the tool
     schema advertises; a second default here would be a second number for
     the same knob. *)
  let timeout_sec = Safe_ops.json_float_opt "timeout_seconds" args in
  let language_code = Safe_ops.json_string_opt "language_code" args in
  match
    Voice_bridge.record_and_transcribe
      ~account_request:(Runtime_account_access.keeper_tool_request ~keeper_name:meta.name)
      ~agent_id:meta.name
      ?timeout_sec
      ?language_code
      ()
  with
  | Ok json -> Keeper_tool_execution.success (Yojson.Safe.to_string json)
  | Error err ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      (Tool_args.error_response_with
         [ "error", `String err
         ; "agent_id", `String meta.name
         ])

(* Report only configured routes. This is a local read, so it cannot attest
   to a microphone, a working provider, playback, or a person hearing it. *)
let voice_agent_json ~agent_id (cap : Voice_bridge.agent_voice) =
  let configuration =
    match cap.setup with
    | No_configuration -> "not_configured"
    | Missing_tts -> "no_tts"
    | No_speaker -> "no_enabled_speaker"
    | Configured -> "configured"
  in
  let clock = Option.is_some (Eio_context.get_clock_opt ()) in
  let speak = clock && cap.assignments <> [] in
  let strings xs = `List (List.map (fun s -> `String s) xs) in
  let assignment (a : Voice_bridge.assignment) =
    `Assoc [ "endpoint_id", `String a.endpoint_id; "voice", `String a.selected_voice ]
  in
  let voices =
    List.concat_map (fun (a : Voice_bridge.assignment) -> a.voices) cap.assignments
    |> Json_util.dedupe_keep_order
  in
  let when_enabled enabled value = if enabled then [value] else [] in
  let operator_input =
    `Assoc
      [ "capture", `String "dashboard_microphone_or_audio_upload"
      ; "server_route", `String "POST /api/v1/voice/transcribe"
      ; "handoff", `String "transcribed_text_enters_normal_keeper_turn"
      ]
  in
  let keeper_output =
    `Assoc
      ([ "tool", `String (command_to_string Speak)
       ; "delivery", `String (if cap.makes_clip then "tts_audio_clip" else "voice_mcp") ]
       @ when_enabled cap.makes_clip
           ("browser_route", `String ("GET " ^ Voice_bridge_core.voice_audio_path "<token>")))
  in
  let voice_message =
    `Assoc
      [ "tool", `String (command_to_string Clip)
      ; "delivery", `String "attachment_id"
      ; "send_with", `String "keeper_surface_post as_voice_message"
      ]
  in
  `Assoc
    [ "agent_id", `String agent_id
    ; "configuration", `String configuration
    ; "provider_probed", `Bool false
    ; "speech_clock_available", `Bool clock
    ; "voice", (match cap.assignments with [] -> `Null | first :: _ -> `String first.selected_voice)
    ; "available_voices", strings voices
    ; "assignments", `List (List.map assignment cap.assignments)
    ; "input_modes", strings
        (when_enabled cap.transcribes "browser_record_transcribe"
         @ when_enabled (clock && cap.transcribes) "server_microphone_listen")
    ; "output_modes", strings
        (when_enabled (speak && cap.makes_clip) "tts_audio_clip"
         @ when_enabled (speak && cap.plays_locally) "local_playback_if_configured"
         @ when_enabled (speak && cap.speaks_via_mcp) "voice_mcp"
         @ when_enabled cap.sends_audio "attachment_id")
    ; "voice_loop", `Assoc
        (when_enabled cap.transcribes ("operator_input", operator_input)
         @ when_enabled speak ("keeper_output", keeper_output)
         @ when_enabled cap.sends_audio ("voice_message", voice_message))
    ]

let handle_agent_with_outcome ~(meta : keeper_meta) =
  match Voice_bridge.get_agent_voice ~agent_id:meta.name with
  | Ok cap ->
    Keeper_tool_execution.success
      (Yojson.Safe.to_string (voice_agent_json ~agent_id:meta.name cap))
  | Error err ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      (Tool_args.error_response_with
         [ "agent_id", `String meta.name
         ; "configuration", `String "invalid"
         ; "message", `String err
         ])

let clip_render_failure ~(meta : keeper_meta) (error : Voice_render_error.t) =
  let failure class_ message =
    Keeper_tool_execution.failure
      ~class_
      (Tool_args.error_response_with
         [ "agent_id", `String meta.name; "message", `String message ])
  in
  match error with
  | Voice_render_error.Empty_message ->
    failure Tool_result.Workflow_rejection "message is blank"
  | Voice_render_error.No_tts_configured ->
    (* The render chain is the HTTP speech endpoints only: a command endpoint
       such as macos_say speaks on this host and leaves no clip to send. *)
    failure
      Tool_result.Dependency_unavailable
      "no HTTP speech endpoint (openai_compat, elevenlabs_direct or google_tts) \
       is configured, so there is no clip to make. Send the message as text, or \
       use keeper_voice_speak if the operator is at this host."
  | Voice_render_error.Invalid_configuration ->
    failure Tool_result.Runtime_failure "the voice config does not load"
  | (Voice_render_error.Clip_unavailable | Voice_render_error.Provider _) as error ->
    failure
      Tool_result.Runtime_failure
      ("TTS made no clip: " ^ Voice_render_error.code error)

(* A clip is made to be sent, not heard here: no host playback and no line in
   the Keeper's chat. The attachment is the whole result, so a clip the store
   cannot keep fails the call. The rendered file is the caller's to remove
   once its bytes are in the store. *)
let handle_clip_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(args : Yojson.Safe.t)
  =
  match speak_message_of_args args with
  | Error reason ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Workflow_rejection
      (error_json (reason ^ ". Good: message='Good morning.'. Bad: message=''."))
  | Ok message ->
    (match
       Voice_bridge.render_audio
         ~account_request:
           (Runtime_account_access.keeper_tool_request ~keeper_name:meta.name)
         ~agent_id:meta.name
         ~message
     with
     | Error error -> clip_render_failure ~meta error
     | Ok audio_file ->
       let json, stored =
         Fun.protect
           ~finally:(fun () -> try Sys.remove audio_file with Sys_error _ -> ())
           (fun () ->
             with_clip_attachment
               ~base_dir:config.Workspace.base_path
               ~keeper:meta.name
               ~audio_file
               [ "status", `String "synthesized"; "agent_id", `String meta.name ])
       in
       (match stored with
        | [] ->
          (* Not "synthesized": the model reads that word as "a clip exists". *)
          let reason =
            Option.value
              (Json_util.get_string json "attachment_error")
              ~default:"the attachment store kept no clip"
          in
          Keeper_tool_execution.failure
            ~class_:Tool_result.Runtime_failure
            (Tool_args.error_response_with
               [ "agent_id", `String meta.name
               ; "message", `String ("the clip was made but not kept: " ^ reason)
               ])
        | _ :: _ ->
          Keeper_tool_execution.success (Yojson.Safe.to_string json)
          |> Keeper_tool_execution.with_made_attachments stored))

let handle_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(authorize_external_effect : external_effect_authorizer)
      ~(start_exempt : exempt_starter)
      ~(command : voice_command)
      ~(args : Yojson.Safe.t)
      ()
  =
  (* The sentence goes to a speech service outside, and no mask reaches a secret
     that a clip says aloud. So it is redacted before the Gate input is built, as
     for post content: what is reviewed is what is spoken. *)
  let args =
    Keeper_secret_redaction.redact_json
      (Keeper_secret_redaction.snapshot
         ~base_path:config.Workspace.base_path
         ~keeper_name:meta.name)
      args
  in
  match command with
  | Speak ->
    handle_speak_with_outcome ~config ~meta ~authorize_external_effect ~start_exempt ~args
  | Clip -> handle_clip_with_outcome ~config ~meta ~args
  | Listen -> handle_listen_with_outcome ~meta ~args ()
  | Agent -> handle_agent_with_outcome ~meta

let handle_voice_tool_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(authorize_external_effect : external_effect_authorizer)
      ~(start_exempt : exempt_starter)
      ~(name : string)
      ~(args : Yojson.Safe.t)
      ()
  =
  match command_of_string name with
  | Some command ->
    handle_with_outcome
      ~config
      ~meta
      ~authorize_external_effect
      ~start_exempt
      ~command
      ~args
      ()
  | None ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Runtime_failure
      (error_json ~fields:[ "tool", `String name ] "unknown_voice_tool")

let handle_voice_tool ~config ~meta ~authorize_external_effect ~start_exempt ~name ~args () =
  (handle_voice_tool_with_outcome
     ~config
     ~meta
     ~authorize_external_effect
     ~start_exempt
     ~name
     ~args
     ())
    .raw_output

module For_testing = struct
  let with_clip_attachment ~base_dir ~keeper ~audio_file fields =
    fst (with_clip_attachment ~base_dir ~keeper ~audio_file fields)
end
