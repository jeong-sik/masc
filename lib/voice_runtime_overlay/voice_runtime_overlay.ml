(** Voice runtime overlay.

    This module owns voice-only runtime resolution so the LLM
    the removed provider-adapter boundary no longer needs to export TTS/STT/session
    helpers. *)

open Result.Syntax

type transport = Voice_config.endpoint_kind =
  | Openai_compat
  | Elevenlabs_direct
  | Google_tts
  | Voice_mcp
  | Macos_say
  | Espeak_ng
  | Whisper_cli

type auth_mode =
  | No_auth
  | Api_key of string
  | Google_login

type adapter =
  { canonical_name : string
  ; transport : transport
  ; auth_mode : auth_mode
  ; aliases : string list
  }

type clip_answer =
  | Body_is_clip
  | Google_audio_content

type http_request =
  { url : string
  ; headers : (string * string) list
  ; body_json : Yojson.Safe.t
  ; clip_answer : clip_answer
  }

type voice_listing_request =
  { listing_url : string
  ; listing_headers : (string * string) list
  }

(* A command to run, argv already split. No shell: a message to speak is
   arbitrary text, and handing it to a shell would make quoting the thing that
   decides what runs. *)
type command_request = { argv : string list }

type stt_request =
  { url : string
  ; headers : (string * string) list
  ; form_fields : (string * string) list
  ; file_field : string * string
  }

let normalize_label label = String.trim label |> String.lowercase_ascii

let openai_compat_adapter =
  { canonical_name = "voice-openai-compat"
  ; transport = Openai_compat
  ; auth_mode = No_auth
  ; aliases =
      [ "voice-openai-compat"; "openai_compat"; "openai"; "railway-elevenlabs-proxy" ]
  }
;;

let elevenlabs_direct_adapter =
  { canonical_name = "elevenlabs-direct"
  ; transport = Elevenlabs_direct
  ; auth_mode = Api_key "ELEVENLABS_API_KEY"
  ; aliases = [ "elevenlabs-direct"; "elevenlabs"; "tts-elevenlabs" ]
  }
;;

let google_tts_adapter =
  { canonical_name = "google-tts"
  ; transport = Google_tts
  ; auth_mode = Google_login
  ; aliases = [ "google-tts"; "google_tts"; "google" ]
  }
;;

let voice_mcp_adapter =
  { canonical_name = "voice-mcp"
  ; transport = Voice_mcp
  ; auth_mode = No_auth
  ; aliases = [ "voice-mcp"; "voice_mcp"; "mcp"; "local-voice-mcp" ]
  }
;;

(* The two that run a command rather than reach an address.

   They are separate kinds rather than one "local command" because the argv
   each takes is different -- say wants -v and -o, espeak-ng wants -v and -w,
   whisper-cli wants -m, -l and -f -- and picking between them by looking at
   the command name would be a string classifier deciding how to call a
   program. A kind names a calling convention here the same way it names a
   wire protocol for the other three.

   None takes a credential: nothing leaves the machine. *)
let macos_say_adapter =
  { canonical_name = "macos-say"
  ; transport = Macos_say
  ; auth_mode = No_auth
  ; aliases = [ "macos-say"; "macos_say"; "say" ]
  }
;;

let espeak_ng_adapter =
  { canonical_name = "espeak-ng"
  ; transport = Espeak_ng
  ; auth_mode = No_auth
  ; aliases = [ "espeak-ng"; "espeak_ng" ]
  }
;;

let whisper_cli_adapter =
  { canonical_name = "whisper-cli"
  ; transport = Whisper_cli
  ; auth_mode = No_auth
  ; aliases = [ "whisper-cli"; "whisper_cli"; "whisper-cpp"; "whisper" ]
  }
;;

let adapter_labels (adapter : adapter) =
  adapter.canonical_name :: Voice_config.string_of_endpoint_kind adapter.transport :: adapter.aliases
;;

let adapter_for_endpoint_kind = function
  | Voice_config.Openai_compat -> openai_compat_adapter
  | Voice_config.Elevenlabs_direct -> elevenlabs_direct_adapter
  | Voice_config.Google_tts -> google_tts_adapter
  | Voice_config.Voice_mcp -> voice_mcp_adapter
  | Voice_config.Macos_say -> macos_say_adapter
  | Voice_config.Espeak_ng -> espeak_ng_adapter
  | Voice_config.Whisper_cli -> whisper_cli_adapter
;;

let adapter_for_endpoint (endpoint : Voice_config.endpoint) =
  (* IDs name entries; only the declared kind chooses their transport.
     Provider selection still accepts the aliases of the adapter. *)
  adapter_for_endpoint_kind endpoint.kind
;;

let endpoint_matches_provider_label label (endpoint : Voice_config.endpoint) =
  let normalized = normalize_label label in
  let adapter = adapter_for_endpoint endpoint in
  let candidates =
    endpoint.id
    :: Voice_config.string_of_endpoint_kind endpoint.kind
    :: adapter_labels adapter
  in
  List.exists
    (fun candidate -> String.equal (normalize_label candidate) normalized)
    candidates
;;

let select_endpoints ?provider (endpoints : Voice_config.endpoint list) =
  let endpoints =
    List.filter (fun (endpoint : Voice_config.endpoint) -> endpoint.enabled) endpoints
  in
  match provider with
  | Some label when String.trim label <> "" ->
    List.filter (endpoint_matches_provider_label label) endpoints
  | _ -> endpoints
;;

let auth_mode ?(endpoint_api_key_env = "") (adapter : adapter) =
  match String.trim endpoint_api_key_env with
  | "" -> adapter.auth_mode
  | env_name -> Api_key env_name
;;

let auth_env_name ?endpoint_api_key_env adapter =
  match auth_mode ?endpoint_api_key_env adapter with
  | Api_key env_name -> Some env_name
  | No_auth | Google_login -> None
;;

let endpoint_auth_mode (endpoint : Voice_config.endpoint) =
  auth_mode ?endpoint_api_key_env:endpoint.api_key_env (adapter_for_endpoint endpoint)
;;

let endpoint_auth_env_name (endpoint : Voice_config.endpoint) =
  auth_env_name ?endpoint_api_key_env:endpoint.api_key_env (adapter_for_endpoint endpoint)
;;

(* How a transport speaks, if it does. A type rather than a predicate, the way
   [Voice_bridge.transcriber] already is (#35558). The boolean this replaces
   answered false for three unrelated reasons: macos_say speaks by running a
   command, voice_mcp speaks through a tool call, and whisper_cli does not speak
   at all. A transport added to {!transport} joined the false side without a
   word and its endpoints were reported as not asked; now it cannot be added
   until it says which of the four it is. *)
type speaker =
  | Over_http
  | By_command
  | By_mcp_tool
  | Does_not_speak

let speaker_of_transport = function
  | Openai_compat | Elevenlabs_direct | Google_tts -> Over_http
  | Macos_say | Espeak_ng -> By_command
  | Voice_mcp -> By_mcp_tool
  | Whisper_cli -> Does_not_speak
;;

let speaker_of_endpoint endpoint =
  (adapter_for_endpoint endpoint).transport |> speaker_of_transport
;;

(* The address with another path. [path_of] is given the path it has, without
   the slashes at the end. *)
let url_at address path_of =
  let uri = Voice_address.uri address in
  Uri.with_path uri (path_of (Host_address.trim_trailing_slashes (Uri.path uri)))
  |> Uri.to_string
;;

let url_below address path = url_at address (fun base -> base ^ path)

let default_session_url ~path = Env_config_runtime.Transport.local_base_url () ^ path

let session_mcp_url_of_endpoint (endpoint : Voice_config.endpoint) =
  let adapter = adapter_for_endpoint endpoint in
  if adapter.transport <> Voice_mcp
  then
    Error (Printf.sprintf "session endpoint %s must use voice_mcp transport" endpoint.id)
  else (
    match endpoint.mcp_url with
    | Some url -> Ok (url :> string)
    | None ->
      (match endpoint.base_url with
       | Some base_url ->
         Ok
           (url_at base_url (fun base ->
              if String.ends_with ~suffix:"/mcp" base then base else base ^ "/mcp"))
       | None -> Ok (default_session_url ~path:"/mcp")))
;;

let endpoint_base_url (endpoint : Voice_config.endpoint) =
  match adapter_for_endpoint endpoint with
  | { transport = Elevenlabs_direct; _ } ->
    Some (Option.value endpoint.base_url ~default:Voice_address.elevenlabs)
  | { transport = Google_tts; _ } ->
    Some (Option.value endpoint.base_url ~default:Voice_address.google_tts)
  | { transport = Openai_compat | Voice_mcp | Macos_say | Espeak_ng | Whisper_cli; _ } ->
    endpoint.base_url
;;

(* The address a request to this endpoint is sent to, resolved the way the
   transport resolves it. A surface that picked between [base_url] and
   [mcp_url] itself showed [base_url] for a voice_mcp endpoint carrying both,
   while the call went to [mcp_url]. A command kind is not contacted at an
   address, so it has none. *)
let endpoint_address (endpoint : Voice_config.endpoint) =
  match (adapter_for_endpoint endpoint).transport with
  | Voice_mcp ->
    (match session_mcp_url_of_endpoint endpoint with
     | Ok url -> Some url
     | Error _ -> None)
  | Openai_compat | Elevenlabs_direct | Google_tts ->
    (endpoint_base_url endpoint :> string option)
  | Macos_say | Espeak_ng | Whisper_cli -> None
;;

let is_elevenlabs_voice_id value =
  let len = String.length value in
  len >= 20
  && len <= 64
  && String.for_all
       (function
         | '0' .. '9' | 'A' .. 'Z' | 'a' .. 'z' -> true
         | _ -> false)
       value
;;

let elevenlabs_voice_id_result voice =
  match String.trim voice with
  | "" ->
    Error
      "ElevenLabs direct TTS requires a configured voice_id; set tts.default_voice \
       or an agent-specific voice in voice config."
  | value ->
    if is_elevenlabs_voice_id value
    then Ok value
    else
      Error
        (Printf.sprintf
           "ElevenLabs direct TTS requires a configured voice_id (got %S). Add \
            shared/library voices to the account first, then store the resulting \
            voice_id in voice config."
           value)
;;

let http_request_for_tts
      (endpoint : Voice_config.endpoint)
      ~api_key
      ~message
      ~voice
      ~model
      ~(tuning : Voice_config.voice_tuning)
  =
  let adapter = adapter_for_endpoint endpoint in
  (* The loader refuses a section that leaves such an endpoint without a model,
     so a missing one is said here rather than sent as a blank name. *)
  let asked_model () =
    Option.to_result
      model
      ~none:
        (Printf.sprintf
           "voice config endpoint %s is asked for a model by name and neither it nor \
            [voice.tts] names one"
           endpoint.id)
  in
  match endpoint_base_url endpoint, adapter.transport with
  | None, _ ->
    Error (Printf.sprintf "voice config endpoint %s missing base_url" endpoint.id)
  | Some _, Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s uses voice_mcp and cannot build HTTP TTS request"
         endpoint.id)
  | Some _, (Macos_say | Espeak_ng | Whisper_cli) ->
    Error
      (Printf.sprintf
         "voice config endpoint %s runs a command and has no HTTP TTS request"
         endpoint.id)
  | Some base_url, Openai_compat ->
    let* model = asked_model () in
    let headers =
      [ "Content-Type", "application/json"; "Accept", "audio/mpeg" ]
      @ if api_key = "" then [] else [ "Authorization", "Bearer " ^ api_key ]
    in
    (* [voice_tuning] is stability / similarity_boost / style — the ElevenLabs
       voice_settings object. OpenAI's /v1/audio/speech takes model, input,
       voice, response_format and speed, so those three were spec-external
       fields sent to a server that never asked for them (#24068). There is no
       OpenAI-side tuning in the config to send instead: the record carries
       only the ElevenLabs three. Declaring a per-transport tuning type is the
       fuller fix and a config-schema change; this stops the leak. *)
    let body_json =
      `Assoc
        [ "input", `String message
        ; "voice", `String voice
        ; "model", `String model
        ; "response_format", `String "mp3"
        ]
    in
    Ok
      { url = url_below base_url "/audio/speech"
      ; headers
      ; body_json
      ; clip_answer = Body_is_clip
      }
  | Some base_url, Google_tts ->
    (match Voice_google_tts.voice_of_string voice with
     | None ->
       Error
         (Printf.sprintf
            "voice config endpoint %s needs %s (got %S)"
            endpoint.id
            Voice_google_tts.expected_voice
            voice)
     | Some voice ->
       let project_header =
         match endpoint.quota_project with
         | Some project -> [ "x-goog-user-project", project ]
         | None -> []
       in
       Ok
         { url = url_below base_url "/text:synthesize"
         ; headers =
             [ "Authorization", "Bearer " ^ api_key; "Content-Type", "application/json" ]
             @ project_header
         ; body_json = Voice_google_tts.request_body voice ~message
         ; clip_answer = Google_audio_content
         })
  | Some base_url, Elevenlabs_direct ->
    let* model = asked_model () in
    let headers =
      [ "xi-api-key", api_key
      ; "Content-Type", "application/json"
      ; "Accept", "audio/mpeg"
      ]
    in
    let body_json =
      `Assoc
        [ "text", `String message
        ; "model_id", `String model
        ; ( "voice_settings"
          , `Assoc
              [ "stability", `Float tuning.stability
              ; "similarity_boost", `Float tuning.similarity_boost
              ; "style", `Float tuning.style
              ] )
        ]
    in
    (match elevenlabs_voice_id_result voice with
     | Error err -> Error err
     | Ok voice_id ->
       Ok
         { url = url_below base_url ("/text-to-speech/" ^ voice_id)
         ; headers
         ; body_json
         ; clip_answer = Body_is_clip
         })
;;

(* The voices an endpoint will admit to having.

   Only ElevenLabs answers this. Its list lives on a different API version than
   everything else masc sends it -- /v1 carries speech, /v2 carries the
   catalogue -- so the version is swapped rather than the path appended, and an
   address whose path does not end in a version is asked as it is.

   An OpenAI-compatible server has no such route: /v1/audio/speech takes a
   voice name and there is no listing beside it in the spec, and the two local
   servers this runbook names answer 404. Saying that is the honest answer, not
   a gap to fill with a guess at a vendor path. *)
let elevenlabs_catalogue_url address =
  let version = "/v1" in
  url_at address (fun base ->
    if String.ends_with ~suffix:version base
    then String.sub base 0 (String.length base - String.length version) ^ "/v2/voices"
    else base ^ "/voices")
;;

let voice_listing_request_for_endpoint (endpoint : Voice_config.endpoint) ~api_key =
  let adapter = adapter_for_endpoint endpoint in
  match adapter.transport with
  | Macos_say | Espeak_ng | Whisper_cli ->
    Error
      (Printf.sprintf
         "voice config endpoint %s runs a command and has no HTTP voice catalogue"
         endpoint.id)
  | Openai_compat ->
    Error
      (Printf.sprintf
         "voice config endpoint %s speaks the OpenAI shape, which has no voice list \
          to ask for: type the voice name the server expects"
         endpoint.id)
  | Google_tts ->
    Error
      (Printf.sprintf
         "voice config endpoint %s lists no voices here: type %s"
         endpoint.id
         Voice_google_tts.expected_voice)
  | Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s is reached through a tool, which is asked to \
          speak rather than asked what it can speak with"
         endpoint.id)
  | Elevenlabs_direct ->
    (match endpoint_base_url endpoint with
     | None -> Error (Printf.sprintf "voice config endpoint %s missing base_url" endpoint.id)
     | Some base_url ->
       Ok
         { listing_url = elevenlabs_catalogue_url base_url
         ; listing_headers = [ "xi-api-key", api_key ]
         })
;;

(* The two kinds that are a command rather than an address.

   Each argv below was run before it was written down. [say] is in the base
   system at /usr/bin/say and carries nine Korean voices, so speech out on a
   fresh mac needs nothing installed. [whisper-cli] comes from
   `brew install whisper-cpp` and takes the model as a file.

   masc records at 16 kHz mono 16-bit WAV already, which is the format
   whisper.cpp requires, so nothing is converted between the microphone and
   this. And -l auto detected Korean at p = 0.9986 on a sample from say, so
   there is no language to configure. *)
let macos_say_command = "say"
let espeak_ng_command = "espeak-ng"
let whisper_cli_command = "whisper-cli"

let endpoint_command (endpoint : Voice_config.endpoint) ~default =
  match endpoint.Voice_config.command with
  | Some command when String.trim command <> "" -> String.trim command
  | Some _ | None -> default
;;

(* WAVE because it is what say can actually encode and what every player
   masc hands a clip to reads. LEI16@22050 is say's own default sample
   format for this container; naming it keeps the bytes the same across
   macOS releases rather than following whatever the default becomes. *)
let macos_say_file_format = "WAVE"
let macos_say_data_format = "LEI16@22050"

let tts_command_for_endpoint (endpoint : Voice_config.endpoint) ~voice ~message ~output_file =
  let adapter = adapter_for_endpoint endpoint in
  match adapter.transport with
  | Openai_compat | Elevenlabs_direct | Google_tts | Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s is reached over %s, not by running a command"
         endpoint.Voice_config.id
         (Voice_config.string_of_endpoint_kind adapter.transport))
  | Whisper_cli ->
    Error
      (Printf.sprintf "voice config endpoint %s transcribes and does not speak"
         endpoint.Voice_config.id)
  | Macos_say ->
    let command = endpoint_command endpoint ~default:macos_say_command in
    (* A blank voice is not an error: say then uses the system voice, which is
       what a reader who never picked one has been listening to all along. *)
    let voice_args = if String.trim voice = "" then [] else [ "-v"; String.trim voice ] in
    (* The container and the samples are stated, never left to the file
       name. say reads the extension only to pick an encoder, and it has no
       MP3 one: measured 2026-09-13 on macOS 26, [say -o clip.mp3] exits 0
       having written a 16-byte empty MP3 tag frame -- silence that reaches
       the listener with no error anywhere. Named here, the same sentence
       came back as 111KB of 16-bit mono WAVE.

       The message rides behind "--". say reads every argument that starts
       with a dash as an option until it meets that marker, and a Keeper's
       sentence may start with one (measured 2026-12-25, macOS 27.2). *)
    Ok
      { argv =
          (command :: voice_args)
          @ [ "--file-format=" ^ macos_say_file_format
            ; "--data-format=" ^ macos_say_data_format
            ; "-o"
            ; output_file
            ; "--"
            ; message
            ]
      }
  | Espeak_ng ->
    let command = endpoint_command endpoint ~default:espeak_ng_command in
    (* A blank voice is not an error: espeak-ng then uses its default voice,
       the same one a reader who never picked one has been listening to. -w
       writes WAVE; measured 2026-10-07 with espeak-ng 1.52.0, the file came
       back as 16-bit mono 22050 Hz WAVE. The message rides argv, never a
       shell, behind "--": without it a message that starts with "-w/path"
       is read as a second -w and the clip lands in that path (measured
       2026-10-07, espeak-ng 1.52.0, text on stdin). *)
    let voice_args = if String.trim voice = "" then [] else [ "-v"; String.trim voice ] in
    Ok { argv = (command :: voice_args) @ [ "-w"; output_file; "--"; message ] }
;;

(* The command that lists the voices installed on this machine.

   say publishes its own catalogue, and a fresh mac needs it more than a hosted
   provider does: say does not fail on a voice it does not have. It exits 0 and
   speaks in another voice, so a mistyped name is silent -- measured
   2026-09-12, where "Eddy" alone gave an English voice reading Korean and
   "Eddy (한국어(한국))" gave the Korean one. A name typed from memory is a
   coin flip; a name picked from this list is not. *)
let voice_listing_command_for_endpoint (endpoint : Voice_config.endpoint) =
  let adapter = adapter_for_endpoint endpoint in
  match adapter.transport with
  | Macos_say ->
    let command = endpoint_command endpoint ~default:macos_say_command in
    Ok { argv = [ command; "-v"; "?" ] }
  | Espeak_ng ->
    let command = endpoint_command endpoint ~default:espeak_ng_command in
    Ok { argv = [ command; "--voices" ] }
  | Whisper_cli ->
    Error
      (Printf.sprintf "voice config endpoint %s transcribes and has no voices"
         endpoint.Voice_config.id)
  | Openai_compat | Elevenlabs_direct | Google_tts | Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s is reached over %s, which is not asked by running a \
          command"
         endpoint.Voice_config.id
         (Voice_config.string_of_endpoint_kind adapter.transport))
;;

(* The audio container a file declares in its first bytes. A closed set of the
   ones a masc voice path meets -- the capture's WAV, a provider's MP3, a
   browser's WebM -- and [Unrecognized] for everything else, so a reader decides
   only about containers it names. *)
type audio_container =
  | Wave
  | Flac
  | Mp3
  | Webm
  | Ogg_opus
  | Aiff
  | Mp4
  | Unrecognized

(* The number of leading bytes {!audio_container_of_leading_bytes} needs: the
   Ogg Opus identification header ends at offset 36. *)
let audio_container_probe_bytes = 36

let audio_container_of_leading_bytes bytes =
  let length = String.length bytes in
  let at offset literal =
    offset + String.length literal <= length
    && String.equal (String.sub bytes offset (String.length literal)) literal
  in
  (* An MP3 without an ID3 tag starts at its first frame: eleven sync bits, then
     a version that is not the reserved 01 and a layer of 01 (Layer III). The
     layer is what keeps an AAC ADTS stream, which shares the sync bits, out. *)
  let mp3_frame_sync =
    length >= 2
    && Char.code bytes.[0] = 0xFF
    && (let second = Char.code bytes.[1] in
        second land 0xE0 = 0xE0 && second land 0x18 <> 0x08 && second land 0x06 = 0x02)
  in
  if at 0 "RIFF" && at 8 "WAVE" then Wave
  else if at 0 "fLaC" then Flac
  else if at 0 "ID3" || mp3_frame_sync then Mp3
  else if at 0 "\x1A\x45\xDF\xA3" then Webm
  else if at 0 "OggS" && at 28 "OpusHead" then Ogg_opus
  else if at 0 "FORM" && (at 8 "AIFF" || at 8 "AIFC") then Aiff
  else if at 4 "ftyp" then Mp4
  else Unrecognized

let audio_container_name = function
  | Wave -> "WAV"
  | Flac -> "FLAC"
  | Mp3 -> "MP3"
  | Webm -> "WebM"
  | Ogg_opus -> "Ogg Opus"
  | Aiff -> "AIFF"
  | Mp4 -> "MP4/M4A"
  | Unrecognized -> "unrecognized"

let audio_container_content_type = function
  | Wave -> Some "audio/wav"
  | Flac -> Some "audio/flac"
  | Mp3 -> Some "audio/mpeg"
  | Webm -> Some "audio/webm"
  | Ogg_opus -> Some "audio/ogg"
  | Mp4 -> Some "audio/mp4"
  | Aiff | Unrecognized -> None

(* Whether whisper-cli reads a container, measured with whisper-cpp 1.9.2 on
   2026-09-13. For one it does not read, whisper-cli prints "failed to read
   audio file" to stderr and exits 0 with nothing on stdout, which is also what
   it answers for a recording of silence. A browser's MediaRecorder records
   WebM, so that is what a dashboard capture sends. [Unrecognized] is left to
   whisper-cli, which is the only thing that can say what it reads beyond the
   containers measured here. *)
type whisper_cli_input =
  | Reads
  | Does_not_read
  | Not_measured

let whisper_cli_input = function
  | Wave | Flac | Mp3 -> Reads
  | Webm | Ogg_opus | Aiff | Mp4 -> Does_not_read
  | Unrecognized -> Not_measured

let stt_command_for_endpoint (endpoint : Voice_config.endpoint) ~audio_file ~model =
  let adapter = adapter_for_endpoint endpoint in
  match adapter.transport with
  | Openai_compat | Elevenlabs_direct | Google_tts | Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s is reached over %s, not by running a command"
         endpoint.Voice_config.id
         (Voice_config.string_of_endpoint_kind adapter.transport))
  | Macos_say | Espeak_ng ->
    Error
      (Printf.sprintf "voice config endpoint %s speaks and does not transcribe"
         endpoint.Voice_config.id)
  | Whisper_cli ->
    (* The model is a file here rather than a name, which is what the section's
       model already means to this command. Blank is refused rather than
       defaulted to a path that may not exist: a wrong path fails inside
       whisper with a message about the model, and a reader should be told
       which setting is empty instead. *)
    if String.trim model = ""
    then
      Error
        (Printf.sprintf
           "voice config endpoint %s needs the model file to transcribe with; set its \
            model to the path of a ggml model"
           endpoint.Voice_config.id)
    else (
      let command = endpoint_command endpoint ~default:whisper_cli_command in
      Ok
        { argv =
            [ command
            ; "-m"
            ; String.trim model
            ; "-l"
            ; "auto"
            ; "-nt"
            ; "-f"
            ; audio_file
            ]
        })
;;

type hint_use =
  | Not_given
  | Sent
  | Not_taken

(* OpenAI documents [languages] and [keywords] for this model and for no other
   file transcription model (API reference, "Create transcription", read
   2026-12-25). Another model may refuse a field it does not know, so it is
   asked without them. The name alone decides: a server that is not OpenAI's
   and serves a model under this name is sent them too, with the recording. *)
let openai_model_taking_hints = "gpt-transcribe"

let hint_use endpoint ~model hints =
  if Voice_transcription_hints.is_none hints
  then Not_given
  else (
    match (adapter_for_endpoint endpoint).transport with
    | Openai_compat when String.equal model openai_model_taking_hints -> Sent
    | Openai_compat
    | Elevenlabs_direct
    | Google_tts
    | Voice_mcp
    | Macos_say
    | Espeak_ng
    | Whisper_cli -> Not_taken)
;;

let stt_request_for_endpoint (endpoint : Voice_config.endpoint) ~api_key ~audio_file ~model ~hints =
  let adapter = adapter_for_endpoint endpoint in
  match endpoint_base_url endpoint, adapter.transport with
  | None, _ ->
    Error (Printf.sprintf "voice config endpoint %s missing base_url" endpoint.id)
  | Some _, Voice_mcp ->
    Error
      (Printf.sprintf
         "voice config endpoint %s uses voice_mcp and cannot build HTTP STT request"
         endpoint.id)
  | Some _, (Macos_say | Espeak_ng | Whisper_cli) ->
    Error
      (Printf.sprintf
         "voice config endpoint %s runs a command and has no HTTP STT request"
         endpoint.id)
  | Some _, Google_tts ->
    Error
      (Printf.sprintf "voice config endpoint %s speaks and does not transcribe" endpoint.id)
  | Some base_url, Openai_compat ->
    let headers = if api_key = "" then [] else [ "Authorization", "Bearer " ^ api_key ] in
    let hint_fields =
      match hint_use endpoint ~model hints with
      | Not_given | Not_taken -> []
      | Sent ->
        List.map (fun language -> "languages[]", language) (Voice_transcription_hints.languages hints)
        @ List.map (fun name -> "keywords[]", name) (Voice_transcription_hints.names hints)
    in
    Ok
      { url = url_below base_url "/audio/transcriptions"
      ; headers
      ; form_fields = ("model", model) :: hint_fields
      ; file_field = "file", audio_file
      }
  | Some base_url, Elevenlabs_direct ->
    let headers = [ "xi-api-key", api_key ] in
    Ok
      { url = url_below base_url "/speech-to-text"
      ; headers
      ; form_fields = [ "model_id", model ]
      ; file_field = "file", audio_file
      }
;;
