(** Voice runtime overlay.

    Voice TTS/STT/session endpoint rules are local MASC runtime concerns. They
    intentionally live outside the removed provider-adapter boundary; voice is
    separate from LLM provider routing and capability projection. *)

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
      (** The Google login of this computer, Application Default Credentials. *)

type adapter =
  { canonical_name : string
  ; transport : transport
  ; auth_mode : auth_mode
  ; aliases : string list
  }

(** Where the clip is in the answer to an {!http_request}. *)
type clip_answer =
  | Body_is_clip
  | Google_audio_content (** Read by {!Voice_google_tts.clip_of_answer}. *)

type http_request =
  { url : string
  ; headers : (string * string) list
  ; body_json : Yojson.Safe.t
  ; clip_answer : clip_answer
  }

(** What to send an endpoint to ask which voices it has. Separate from
    {!http_request} because this one carries no body: it is a read. *)
type voice_listing_request =
  { listing_url : string
  ; listing_headers : (string * string) list
  }

(** A command to run, argv already split. No shell: a message to speak is
    arbitrary text, and handing it to a shell would make quoting decide what
    runs. *)
type command_request = { argv : string list }
type stt_request =
  { url : string
  ; headers : (string * string) list
  ; form_fields : (string * string) list
  ; file_field : string * string
  }

val adapter_for_endpoint_kind : Voice_config.endpoint_kind -> adapter
(** The adapter a kind names. Endpoint resolution uses this same mapping;
    endpoint ids never override the declared transport. *)

val adapter_for_endpoint : Voice_config.endpoint -> adapter
val select_endpoints : ?provider:string -> Voice_config.endpoint list -> Voice_config.endpoint list
val auth_env_name : ?endpoint_api_key_env:string -> adapter -> string option
val endpoint_auth_env_name : Voice_config.endpoint -> string option

val endpoint_auth_mode : Voice_config.endpoint -> auth_mode
(** What a request to this endpoint is sent with: the variable it names, else
    what its kind uses. *)

(** How a transport speaks, if it does. Replaces a boolean that answered false
    for three unrelated reasons, so a transport added to {!transport} has to
    choose an arm instead of silently joining the endpoints that are never
    asked. *)
type speaker =
  | Over_http
  | By_command
  | By_mcp_tool
  | Does_not_speak

val speaker_of_transport : transport -> speaker

val speaker_of_endpoint : Voice_config.endpoint -> speaker
(** {!speaker_of_transport} for the adapter this endpoint's declared kind names.
    An id that happens to spell another adapter's alias does not change it. *)
val default_session_url : path:string -> string
val session_mcp_url_of_endpoint : Voice_config.endpoint -> (string, string) result
val endpoint_address : Voice_config.endpoint -> string option
(** Where a request to this endpoint goes, by the same resolution the transport
    uses: [mcp_url] before [base_url] for voice_mcp, the provider default for
    ElevenLabs and Google, [base_url] for OpenAI-compatible. [None] for a command
    kind. *)
val http_request_for_tts
  :  Voice_config.endpoint
  -> api_key:string
  -> message:string
  -> voice:string
  -> model:string option
  -> tuning:Voice_config.voice_tuning
  -> (http_request, string) result
(** [api_key] is the secret {!endpoint_auth_mode} names. [Error] when the kind is
    asked for a model and [model] is [None], or when [voice] is no voice of the
    kind. *)

type hint_use =
  | Not_given (** The caller gave no hints. *)
  | Sent (** The service was given them beside the recording. *)
  | Not_taken (** This service or model takes none, so it was asked without them. *)

val hint_use
  :  Voice_config.endpoint
  -> model:string
  -> Voice_transcription_hints.t
  -> hint_use

val stt_request_for_endpoint
  :  Voice_config.endpoint
  -> api_key:string
  -> audio_file:string
  -> model:string
  -> hints:Voice_transcription_hints.t
  -> (stt_request, string) result
(** The upload that asks an endpoint for a transcript. It carries [hints] when
    {!hint_use} says [Sent]. *)

(** The request that asks an endpoint which voices it has, or why there is
    nothing to ask. Only ElevenLabs publishes a catalogue; an OpenAI-compatible
    server takes a voice name and offers no listing beside it, and an endpoint
    reached through a tool is asked to speak rather than asked what it can
    speak with. Both of those are [Error] with that said in words, because the
    caller shows the reason to a reader who is about to type the name instead. *)
val voice_listing_request_for_endpoint
  :  Voice_config.endpoint
  -> api_key:string
  -> (voice_listing_request, string) result

(** The command that speaks one message, for the kinds that run one rather than
    reach an address. [Error] names the transport when the endpoint is reached
    another way, or says the endpoint transcribes rather than speaks. A blank
    [voice] is not an error: the command then uses the system voice. *)
val tts_command_for_endpoint
  :  Voice_config.endpoint
  -> voice:string
  -> message:string
  -> output_file:string
  -> (command_request, string) result

(** The command that transcribes one file. [model] is a path here rather than a
    name, which is what the section's model means to this command; blank is
    refused by name rather than defaulted to a path that may not exist. *)
type audio_container =
  | Wave
  | Flac
  | Mp3
  | Webm
  | Ogg_opus
  | Aiff
  | Mp4
  | Unrecognized
(** The container an audio file declares in its first bytes. *)

val audio_container_probe_bytes : int
(** How many leading bytes {!audio_container_of_leading_bytes} reads. *)

val audio_container_of_leading_bytes : string -> audio_container
(** The container named by a file's first {!audio_container_probe_bytes} bytes
    (fewer is fine; a short prefix is [Unrecognized] unless it already names
    one). *)

val audio_container_name : audio_container -> string

val audio_container_content_type : audio_container -> string option
(** The media type a transcription request names for a recording in this
    container. [None] for one that no HTTP transcription service here takes. *)

type whisper_cli_input =
  | Reads
  | Does_not_read
  | Not_measured

val whisper_cli_input : audio_container -> whisper_cli_input
(** Whether whisper-cli reads a container, measured with whisper-cpp 1.9.2:
    WAV, FLAC and MP3 are read; WebM, Ogg Opus, AIFF and MP4 are not, and for
    those whisper-cli exits 0 with an empty transcript rather than failing.
    [Not_measured] is left for whisper-cli to answer. *)

val stt_command_for_endpoint
  :  Voice_config.endpoint
  -> audio_file:string
  -> model:string
  -> (command_request, string) result

(** The command that lists the voices installed on this machine, for the kinds
    that publish one. [Error] says why there is nothing to ask for otherwise. *)
val voice_listing_command_for_endpoint
  :  Voice_config.endpoint
  -> (command_request, string) result
