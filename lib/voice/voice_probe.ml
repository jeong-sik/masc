(* Voice_probe — diagnostics that ask every configured endpoint and report
   each one's answer, and the STT transcription chain the probes share with
   the media-reading path. Extracted from Voice_bridge (E09 Phase 2a,
   task-2526): probe_outcome/probe_attempt keep their closed result contract;
   callers keep the old names through Voice_bridge's re-exports. *)

include Voice_bridge_core

open Result.Syntax

let transcribe_via_http_stt endpoint ~account_request ~audio_file ~model ~hints =
  let* api_key = Voice_endpoint_key.resolve ~account_request endpoint in
  Voice_bridge_transport.transcribe_via_http_stt endpoint ~api_key ~audio_file ~model ~hints
;;
let transcribe_via_command = Voice_bridge_transport.transcribe_via_command
let list_voices_via_http ~account_request endpoint =
  let* api_key = Voice_endpoint_key.resolve ~account_request endpoint in
  Voice_bridge_transport.list_voices_via_http endpoint ~api_key
;;
let list_voices_via_command = Voice_bridge_transport.list_voices_via_command

(* Catalogue aliases: [transcriber_of_kind] and the transcript reader are pure
   catalogue logic and live in {!Voice_catalogue}; the command voice lister is
   transport-side and aliased here so this module does not depend on
   {!Voice_bridge} (which re-exports this module). *)
let transcriber_of_kind = Voice_catalogue.transcriber_of_kind
let transcript_of_stt_json = Voice_catalogue.transcript_of_stt_json

(* The catalogue row type lives in {!Voice_catalogue}; aliasing it here keeps
   the record literals below in scope and the public surface unchanged. *)
type catalogue_voice = Voice_catalogue.catalogue_voice = {
  voice_id : string;
  voice_name : string option;
  voice_language : string option;
  voice_aliases : string list;
}

let list_voices_via_command_endpoint endpoint =
  let* output = list_voices_via_command endpoint in
  match (Voice_runtime_overlay.adapter_for_endpoint endpoint).transport with
  | Voice_runtime_overlay.Macos_say ->
    Ok (Voice_catalogue.say_catalogue_of_output output)
  | Voice_runtime_overlay.Espeak_ng ->
    Ok (Voice_catalogue.espeak_catalogue_of_output output)
  | Voice_runtime_overlay.Elevenlabs_direct
  | Voice_runtime_overlay.Google_tts
  | Voice_runtime_overlay.Openai_compat
  | Voice_runtime_overlay.Voice_mcp
  | Voice_runtime_overlay.Whisper_cli ->
    Error
      (Printf.sprintf
         "endpoint %s does not list voices through a command, so no command \
          output holds a catalogue"
         endpoint.Voice_config.id)

let check_command_voice endpoint ~voice =
  Voice_catalogue.check_command_voice
    ~lister:list_voices_via_command_endpoint endpoint ~voice

(* The [status] field of every capture result this module returns. One closed
   set, spelled here and read back by {!capture_outcome_of_json}, so a reader
   cannot fall through a string it does not know into "nothing was heard". *)
type capture_status =
  | Transcribed
  | No_audio
  | Discarded
[@@deriving enumerate]

let capture_status_to_string = function
  | Transcribed -> "transcribed"
  | No_audio -> "no_audio"
  | Discarded -> "discarded"
;;

let capture_status_of_string s = List.find_opt (fun v -> String.equal (capture_status_to_string v) s) all_of_capture_status
;;

let available_stt_endpoints (stt : Voice_config.stt_config) =
  stt.Voice_config.endpoints |> List.filter (fun (ep : Voice_config.endpoint) -> ep.enabled)
;;

type prepared_stt_endpoint =
  { endpoint : Voice_config.endpoint
  ; model : string option
  }

type prepared_transcription =
  { endpoints : prepared_stt_endpoint list
  ; identity : string
  }

type transcription =
  { text : string
  ; endpoint_id : string
  ; language_code : string option
  ; hints : Voice_runtime_overlay.hint_use
  }

type transcription_error =
  | Configuration_invalid of string
  | Not_configured
  | Stt_not_configured
  | No_enabled_endpoints
  | Endpoints_failed of (string * string) list

let transcription_error_to_string = function
  | Configuration_invalid message -> "voice config load failed: " ^ message
  | Not_configured | No_enabled_endpoints -> "no enabled STT endpoints configured"
  | Stt_not_configured -> "voice config has no [stt] section, so STT is not set up"
  | Endpoints_failed attempts ->
    "all enabled STT endpoints failed: "
    ^ String.concat " | " (List.map (fun (id, error) -> id ^ ": " ^ error) attempts)
;;

let stt_configuration_identity endpoints =
  let optional_string = function None -> `Null | Some value -> `String value in
  (* Added only when the endpoint names a limit, so that a transcript stored
     for one that names none stays its own. *)
  let own_time_limit = function
    | None -> []
    | Some seconds -> [ "timeout_seconds", `Float seconds ]
  in
  let endpoint_json { endpoint; model } =
    `Assoc
      ([ "id", `String endpoint.Voice_config.id
       ; "kind", `String (Voice_config.string_of_endpoint_kind endpoint.kind)
       ; "address", optional_string (Voice_runtime_overlay.endpoint_address endpoint)
       ; "credential_reference", optional_string (Voice_runtime_overlay.endpoint_auth_env_name endpoint)
       ; "command", optional_string (Option.map String.trim endpoint.command)
       ; "model", optional_string model
       ]
       @ own_time_limit endpoint.timeout_seconds)
  in
  let json =
    `Assoc
      [ "semantics", `String "voice-stt-v1"
      ; "process_timeout_sec", `Float (Env_config_runtime.Voice.http_request_timeout_sec ())
      ; "endpoints", `List (List.map endpoint_json endpoints)
      ]
  in
  Agent_core_sha256.hex (Yojson.Safe.to_string json)
;;

let prepare_transcription () =
  match Voice_config.load_detailed () with
  | Error (Voice_config.Invalid message) -> Error (Configuration_invalid message)
  | Error Voice_config.Not_configured -> Error Not_configured
  | Ok { Voice_config.stt = None; _ } -> Error Stt_not_configured
  | Ok { Voice_config.stt = Some stt; _ } ->
    let endpoints = List.map (fun endpoint ->
      { endpoint
      ; model = Voice_config.model_at_endpoint ~default_model:stt.default_model endpoint
      }) (available_stt_endpoints stt) in
    (match endpoints with
     | [] -> Error No_enabled_endpoints
     | _ :: _ -> Ok { endpoints; identity = stt_configuration_identity endpoints })
;;

let transcription_identity prepared = prepared.identity
;;

let transcribe_prepared
      prepared
      ~account_request
      ~audio_file
      ?language_code
      ?(hints = Voice_transcription_hints.none)
      ()
  =
    let rec try_endpoints attempted = function
      | [] -> Error (Endpoints_failed (List.rev attempted))
      | { endpoint; model } :: rest ->
        (* Asked the way this endpoint answers. The command kinds were wired
           into the probe and not into this loop, so a configured whisper_cli
           endpoint -- the only kind that transcribes without a server -- was
           sent an HTTP request it has no address for and reported as failed,
           while [voice-verify --audio] on the same configuration worked.
           [transcriber_of_kind] is the same closed answer the probe reads, so
           a kind added later stops this compiling until it has one. *)
        (* The model is this endpoint's: a whisper-cli file and a provider's
           model name are different vocabularies, so the section's fallback
           only applies to an endpoint that names none. The loader refuses a
           section that leaves a transcriber without one; [None] here is said,
           not sent as a blank. *)
        let with_model f =
          match model with
          | Some model -> f model
          | None -> Error "this endpoint has no model and [voice.stt] names none"
        in
        let heard =
          match transcriber_of_kind endpoint.Voice_config.kind with
          | Does_not_transcribe ->
            (* Named rather than attempted. An endpoint that speaks, listed
               under [voice.stt], is a configuration to correct; an HTTP
               attempt reported it as a network failure instead. *)
            Error "this endpoint kind speaks and does not transcribe"
          | By_command ->
            (* The command answers with its own output and knows no language
               field; [language_code] is then the caller's or unknown. *)
            with_model (fun model ->
              Result.map
                (fun transcript ->
                  transcript, None, Voice_runtime_overlay.hint_use endpoint ~model hints)
                (transcribe_via_command endpoint ~audio_file ~model))
          | Over_http ->
            with_model (fun model ->
              match
                transcribe_via_http_stt endpoint ~account_request ~audio_file ~model ~hints
              with
              | Ok json ->
                Result.map
                  (fun text ->
                    ( text
                    , Json_util.get_string json "language_code"
                    , Voice_runtime_overlay.hint_use endpoint ~model hints ))
                  (transcript_of_stt_json json)
              | Error error -> Error error)
        in
        (match heard with
         | Ok (text, reported_language, hints) ->
           let language_code =
             match language_code with
             | Some _ as supplied -> supplied
             | None -> reported_language
           in
           Ok { text; endpoint_id = endpoint.id; language_code; hints }
         | Error error ->
           let attempt = endpoint.id, error in
           (if rest <> []
            then
              log_error
                (Printf.sprintf
                   "STT endpoint %s failed; trying next endpoint: %s"
                   endpoint.id
                   error));
           try_endpoints (attempt :: attempted) rest)
    in
    try_endpoints [] prepared.endpoints
;;

let transcription_json transcript =
  let hints =
    match transcript.hints with
    | Voice_runtime_overlay.Not_given -> []
    | Voice_runtime_overlay.Sent -> [ "hints", `String "sent" ]
    | Voice_runtime_overlay.Not_taken -> [ "hints", `String "not_taken" ]
  in
  `Assoc
    ([ "status", `String (capture_status_to_string Transcribed)
     ; "text", `String transcript.text
     ; "language_code", `String (Option.value ~default:"unknown" transcript.language_code)
     ; "endpoint_id", `String transcript.endpoint_id
     ]
     @ hints)
;;

let transcribe_audio ~account_request ~audio_file ?language_code () =
  let result =
    let* prepared = prepare_transcription () in
    let* transcript =
      transcribe_prepared prepared ~account_request ~audio_file ?language_code ()
    in
    Ok (transcription_json transcript)
  in
  Result.map_error transcription_error_to_string result
;;

(* ── endpoint probes ───────────────────────────────────────────────────── *)

(* What one endpoint did when it was asked, in its own words.

   The fallback chains stop at the first endpoint that answers, which is right
   for serving a request and wrong for answering "is this configuration
   working". A chain that succeeds says nothing about the endpoints after the
   one that answered: a dead fallback looks exactly like a healthy one until
   the first endpoint goes away. A probe asks every endpoint and reports each.

   [try_http_tts_for_dashboard] above is the shape this replaces for
   diagnostics: it walks the same endpoints, drops every failure reason, and
   answers Some/None without naming which endpoint answered. Voice was down for
   six days behind exactly that kind of silence. *)
type probe_outcome =
  | Answered of string
  | Refused of string
  | Skipped of string

type probe_attempt =
  { endpoint_id : string
  ; kind : Voice_config.endpoint_kind
  ; outcome : probe_outcome
  }

let probe_outcome_to_string = function
  | Answered detail -> "answered: " ^ detail
  | Refused reason -> "refused: " ^ reason
  | Skipped reason -> "not asked: " ^ reason

let probe_attempt_json attempt =
  let state, detail =
    match attempt.outcome with
    | Answered detail -> "answered", detail
    | Refused reason -> "refused", reason
    | Skipped reason -> "skipped", reason
  in
  `Assoc
    [ "endpoint_id", `String attempt.endpoint_id
    ; "kind", `String (Voice_config.string_of_endpoint_kind attempt.kind)
    ; "state", `String state
    ; "detail", `String detail
    ]

let string_member key = function
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String value) when String.trim value <> "" -> Some (String.trim value)
     | Some _ | None -> None)
  | _ -> None
;;

(* The shape ElevenLabs answers with, measured 2026-09-12 against
   /v2/voices: an object carrying [voices], each with [voice_id], [name] and a
   [labels] object whose [language] is the only field worth showing beside the
   name. A row without an id is dropped rather than shown: it cannot be chosen,
   and a list that offers unchoosable rows is worse than a shorter one. *)
let catalogue_voices_of_json json =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "voices" fields with
     | Some (`List items) ->
       Ok
         (List.filter_map
            (fun item ->
              match string_member "voice_id" item with
              | None -> None
              | Some id ->
                let language =
                  match item with
                  | `Assoc entry ->
                    (match List.assoc_opt "labels" entry with
                     | Some labels -> string_member "language" labels
                     | None -> None)
                  | _ -> None
                in
                Some
                  { voice_id = id
                  ; voice_name = string_member "name" item
                  ; voice_language = language
                  ; voice_aliases = []
                  })
            items)
     | Some _ | None -> Error "the endpoint answered without a voices list")
  | _ -> Error "the endpoint answered with something other than an object"
;;

let list_voices_via_http_endpoint ~account_request endpoint =
  match list_voices_via_http ~account_request endpoint with
  | Error message -> Error message
  | Ok json -> catalogue_voices_of_json json
;;

(* Which voices an endpoint has. Two kinds publish a catalogue and they publish
   it differently -- ElevenLabs answers a URL, say answers a command -- so the
   resolved endpoint adapter picks which is asked rather than trying the other
   when one fails. A kind with no catalogue says so in words, because the
   reader is about to type the name instead.

   Saying it matters most for say, which does not fail on a voice it does not
   have: it speaks in the system voice instead, so a name typed from memory is
   wrong silently. *)
let list_voices ~account_request (endpoint : Voice_config.endpoint) =
  let adapter = Voice_runtime_overlay.adapter_for_endpoint endpoint in
  match adapter.transport with
  | Voice_runtime_overlay.Elevenlabs_direct ->
    list_voices_via_http_endpoint ~account_request endpoint
  | Voice_runtime_overlay.Macos_say | Voice_runtime_overlay.Espeak_ng ->
    list_voices_via_command_endpoint endpoint
  | Voice_runtime_overlay.Openai_compat ->
    Error
      (Printf.sprintf
         "voice config endpoint %s speaks the OpenAI shape, which has no voice list to \
          ask for: type the voice name the server expects"
         endpoint.Voice_config.id)
  | Voice_runtime_overlay.Google_tts ->
    Error
      (Printf.sprintf
         "voice config endpoint %s lists no voices here: type %s"
         endpoint.Voice_config.id
         Voice_google_tts.expected_voice)
  | Voice_runtime_overlay.Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s is reached through a tool, which is asked to speak \
          rather than asked what it can speak with"
         endpoint.Voice_config.id)
  | Voice_runtime_overlay.Whisper_cli ->
    Error
      (Printf.sprintf "voice config endpoint %s transcribes and has no voices"
         endpoint.Voice_config.id)
;;

type settings_source =
  | Operator_workspace
  | Unnamed_folder

(* The key is looked up the way the request looks it up, so a kind that reads
   one without [api_key_env] is covered too. *)
let admit_endpoint settings (endpoint : Voice_config.endpoint) =
  match settings with
  | Operator_workspace -> Ok ()
  | Unnamed_folder ->
    let command =
      match endpoint.Voice_config.command with
      | Some _ -> [ "command" ]
      | None -> []
    in
    let kind = Voice_config.string_of_endpoint_kind endpoint.Voice_config.kind in
    let key =
      match
        endpoint.Voice_config.api_key_env, Voice_runtime_overlay.endpoint_auth_mode endpoint
      with
      | Some _, _ -> [ "api_key_env" ]
      | None, Api_key env_name ->
        [ Printf.sprintf "%s, the key %s reads without api_key_env" env_name kind ]
      | None, Google_login -> [ Printf.sprintf "the Google login %s sends" kind ]
      | None, No_auth -> []
    in
    (match command @ key with
     | [] -> Ok ()
     | refused ->
       Error
         (Printf.sprintf
            "not accepted from the current directory: %s. Select the workspace with --base-path \
             or record it as the default workspace. Put the settings in that workspace's \
             runtime.toml [voice] if needed"
            (String.concat "; " refused)))
;;

let probe_stt ~account_request ~settings ~audio_file () =
  match Voice_config.load_detailed () with
  | Error error -> Error (Voice_config.load_error_to_string error)
  | Ok config ->
    (match config.Voice_config.stt with
     | None -> Error "no [voice.stt] section is configured, so nothing transcribes"
     | Some stt ->
       Ok
         (List.map
            (fun (endpoint : Voice_config.endpoint) ->
              let outcome =
                if not endpoint.Voice_config.enabled
                then Skipped "disabled in the configuration"
                else (
                  match admit_endpoint settings endpoint with
                  | Error reason -> Refused reason
                  | Ok () ->
                  (* A transcript is read by a person deciding whether the
                     endpoint heard them. %S escapes UTF-8 into byte numbers,
                     which for any language but English is unreadable --
                     measured on a Korean utterance. A transcript also arrives
                     with its own line breaks, which would break the
                     one-line-per-endpoint report.

                     An empty transcript is an answer, not a failure: the
                     endpoint was reached and heard nothing. Saying which it was
                     keeps a silent microphone apart from a dead endpoint. *)
                  let heard transcript =
                    let spoken =
                      String.trim
                        (String.map
                           (function
                             | '\n' | '\r' | '\t' -> ' '
                             | character -> character)
                           transcript)
                    in
                    Answered
                      (if String.equal spoken ""
                       then "reached, and heard nothing in the audio"
                       else Printf.sprintf "heard %s" spoken)
                  in
                  (* Asked with the model the transcription path would use. *)
                  let model =
                    Voice_config.model_at_endpoint ~default_model:stt.Voice_config.default_model
                      endpoint
                  in
                  match transcriber_of_kind endpoint.Voice_config.kind, model with
                  | Does_not_transcribe, (Some _ | None) ->
                    Skipped "this endpoint kind does not transcribe"
                  | (Over_http | By_command), None ->
                    Refused "this endpoint has no model and [voice.stt] names none"
                  | Over_http, Some model ->
                    (match
                       transcribe_via_http_stt endpoint ~account_request ~audio_file ~model
                         ~hints:Voice_transcription_hints.none
                     with
                     | Ok json ->
                       (match transcript_of_stt_json json with
                        | Ok transcript -> heard transcript
                        | Error reason -> Refused reason)
                     | Error reason -> Refused reason)
                  | By_command, Some model ->
                    (match transcribe_via_command endpoint ~audio_file ~model with
                     | Ok transcript -> heard transcript
                     | Error reason -> Refused reason))
              in
              { endpoint_id = endpoint.Voice_config.id
              ; kind = endpoint.Voice_config.kind
              ; outcome
              })
            stt.Voice_config.endpoints))

let public_config_json () =
  match Voice_config.load_detailed () with
  | Ok config -> Ok (Voice_config.public_json config)
  | Error Voice_config.Not_configured -> Ok Voice_config.unconfigured_public_json
  | Error (Voice_config.Invalid _ as error) ->
    Error
      (Tool_args.error_assoc
         [ "message", `String (Voice_config.load_error_to_string error)
         ; "config_path", `String (Voice_config.config_path ())
         ])
;;

