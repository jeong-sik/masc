(** Non-blocking Voice PTT recording and STT transcription command runner
    executing on {!Io_domain} and short systhreads (never occupying the CPU
    {!Worker_pool}).

    Dispatching any command returns immediately without blocking the UI domain.
    All external audio/process work is injected through {!backend} so tests can
    exercise state transitions and cancellation races deterministically without
    audio hardware. *)

open Masc_tui_core

type phase =
  | Voice_idle
  | Voice_recording of { started_ns : Clock.Mono.t; level_db : float option }
  | Voice_transcribing
  | Voice_failed of string

type command =
  | Start_ptt of { device : string option }
  | Stop_ptt
  | Cancel_ptt
      (** Always answered by [Phase_changed Voice_idle], also when the words
          were reported just before. What comes ahead of the answer is about a
          recording that is over. *)
  | Probe_capabilities

type capabilities = {
  recorder_available : bool;
  recorder_cmd : string option;
  stt_available : bool;
}

type recorder_kind =
  | Recorder_rec
  | Recorder_sox
  | Recorder_ffmpeg

type audio_platform =
  | Audio_macos
  | Audio_linux_pulse
  | Audio_linux_alsa

val resolve_recorder_from :
  find:(string -> string option) -> (recorder_kind * string) option
(** Resolve the first supported local audio recorder in order
    [rec -> sox -> ffmpeg]. Shared by both [probe] and [record_until_stopped]
    so capability probing and recording never diverge. *)

val build_record_argv_for_platform :
  platform:audio_platform ->
  kind:recorder_kind ->
  bin_path:string ->
  device:string option ->
  out_path:string ->
  string array
(** Build deterministic 16 kHz mono WAV recording argv for [rec], [sox], or
    [ffmpeg] targeting [platform] (macOS [coreaudio]/[avfoundation], Linux
    [pulseaudio]/[pulse], or Linux [alsa]). *)

val build_record_argv :
  kind:recorder_kind ->
  bin_path:string ->
  device:string option ->
  out_path:string ->
  string array
(** Build deterministic 16 kHz mono WAV recording argv for [rec], [sox], or
    [ffmpeg] (macOS [avfoundation] input [:default] or explicit device). *)

val rms_level_of_pcm16_le : bytes -> offset:int -> len:int -> float
(** Compute normalized [[0.0 .. 1.0]] perceptual RMS microphone level from
    signed 16-bit little-endian PCM audio bytes. *)

val decode_voice_config :
  recorder_cmd:string option -> Yojson.Safe.t -> (capabilities, string) result
(** Decode [GET /api/v1/voice/config] ([stt.active_endpoint.enabled]) into
    {!capabilities}. *)

type event =
  | Phase_changed of phase
  | Level_meter of float
  | Transcript_ready of string
      (** Ends the recording. No [Phase_changed Voice_idle] comes with it: a
          receiver that lets go of the recording there would not know whose
          words these are. *)
  | Capabilities of capabilities
  | Voice_error of string

type backend = {
  probe : unit -> (capabilities, string) result;
  record_until_stopped :
    device:string option ->
    stop_signal:unit Eio.Promise.t ->
    on_level:(float -> unit) ->
    (string, string) result;
  transcribe : audio_path:string -> (string, string) result;
  cleanup_audio : audio_path:string -> unit;
}

val http_and_local_backend :
  io:Io_domain.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  endpoint:Http_client.endpoint ->
  backend
(** Production backend resolving local audio tools via [$PATH] (never hardcoded
    paths) in a systhread with [/dev/null] stdio redirection and
    [SIGINT -> SIGTERM -> SIGKILL] child reaping, reading raw WAV bytes and
    posting them to [POST /api/v1/voice/transcribe] ([Content-Type: audio/wav])
    on {!Io_domain}, and unlinking temporary audio files on every exit path.
    The server gives each speech endpoint its own time and may ask several, so
    the wait for the transcript ends with its answer or with {!Cancel_ptt}. *)

type t

val create :
  sw:Eio.Switch.t ->
  backend:backend ->
  on_event:(event -> unit) ->
  t

val dispatch : t -> command -> unit
(** Non-blocking command dispatch. Safe to invoke directly from the UI loop. *)

val phase : t -> phase
val stop : t -> unit
(** Cancel any active recording session cleanly. *)
