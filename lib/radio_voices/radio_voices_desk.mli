(** The tool [radio_voices]: the operator sees on a page who speaks with which
    voices, changes that, and hears a voice before anybody else does. *)

type t

val create :
  Eio_unix.Stdenv.base ->
  sw:Eio.Switch.t ->
  Radio_voices_reading.t ->
  live:Radio_voices_laws.choice option ->
  station:string ->
  on_air:(Radio_station.Config.t -> (Radio_station.Config.t, string) result) ->
  most_bytes:int ->
  t
(** [station] is the path of [station.toml], and [on_air] adds the channels that
    were opened since. [live] is the voice of presenters without one of their own.
    No answer to [status] or [save] is larger than [most_bytes], and a recording
    must fit too. The worker puts such an answer into its own, so [most_bytes]
    has to leave room for that. Lines are read in [sw]. *)

type request

val request : Yojson.Safe.t -> (request, string) result
(** An [action] with its fields:
    - [status];
    - [health] reads the on-air renderer, separately from preview audio;
    - [save]: the [revision] that the page shows, a [speaker] and their [profile],
      which has the keys of a speaker's table in [station.toml];
    - [preview]: a [revision], a [speaker], a [route] (one entry of [models]) and
      a [text], and if wanted [allow_paid] and [backchannel];
    - [preview_result]: a [preview_id]. *)

val edit : request -> Radio_worker_laws.edit
val reads_only : request -> bool

type page
(** A status or save request with the worker's equipment at this instant.
    No renderer, service credentials or voice numbers cross this boundary. *)

val page : equipment:Yojson.Safe.t -> Yojson.Safe.t -> (page, string) result
(** The worker reports [default_model] (null when unset), Supertonic [presets]
    and the [ffmpeg], [supertonic], [runtime] and [elevenlabs_key] flags.
    The host checks each configured local engine itself, without a render. *)

val page_edit : page -> Radio_worker_laws.edit

val perform_page :
  station:string ->
  on_air:(Radio_station.Config.t -> (Radio_station.Config.t, Radio_station.Desk.problem) result) ->
  numbers:(unit -> ((string * string) list, string) result) ->
  most_bytes:int ->
  fits:(Yojson.Safe.t -> bool) ->
  Addon_records.Writes.t -> page -> (Yojson.Safe.t, Radio_station.Desk.problem) result
(** Use the same page as {!perform}. Read the private numbers locally and
    recheck their mapping during a save. Their order is immaterial. *)

val perform :
  fits:(Yojson.Safe.t -> bool) -> t -> Addon_records.Writes.t -> request ->
  (Yojson.Safe.t, Radio_station.Desk.problem) result
(** Preserves the distinction between correctable input and private errors. *)

val answer :
  ?fits:(Yojson.Safe.t -> bool) -> t -> Addon_records.Writes.t -> request ->
  (Yojson.Safe.t, string) result
(** Numbers of the voice service and its key are in no answer.

    A save checks [fits] on the new page before writing the file. A preview
    checks it on its receipt before asking a voice. Nothing is saved or
    read aloud when [station.toml] or the numbers are not
    those of the [revision]. A preview asks one voice only, and one that can cost
    money only with [allow_paid]. It is in no folder of the station and nobody
    else can hear it. The page asks for it with [preview_result] until its state
    is no longer [pending]. It is gone after five minutes. *)
