(** The station's settings, [station.toml]. A value of this type passed every
    check: each name is a Keeper's name, no two programmes of a channel share
    an hour, and nobody presents two channels in the same hour. *)

type delivery = Scripted | Ad_lib

val delivery_of_string : string -> (delivery, string) result

type station_music = Always | Never | On_failure

type voice_engine = {
  label : string;
  voices : (string * string) list;  (** A voice's name and the label shown for it. *)
  version : string;
  timeout_seconds : int;
}
(** A speech model on this machine. *)

type route =
  | Runtime  (** The speaker's own voice settings. *)
  | Eleven_flash of string option
  | Eleven_turbo of string option  (** With the name of a voice in [voices.json]. *)
  | Supertonic of string option  (** With the name of a preset. *)
  | Local of { model : string; voice : string; version : string; timeout_seconds : int }

type speech = {
  dialect : string option;
  direction : string option;
  models : route list;  (** In the order to try. *)
  backchannel_models : route list;
}

type recording = {
  tracks : Radio_station_track.t list;  (** The same recording. *)
  local_sha256 : (Radio_station_track.t * string) list;  (** The contents each local file must have. *)
}

type listener_limits = { period : int; tabs : int }

val min_listener_period : int
(** Seconds between checks when the station does not count listeners. *)

type programme = {
  index : int;
  title : string;
  credit : string option;
  concept : string;
  topic : string;
  audience : string;
  aim : string;
  direction : string;
  sound : string;
  lens : string;
  review_music_breaks : bool;
  review_panel_sources : bool;
  music_editor : string option;
}
(** What a programme is about. Its hours, presenter and panel are in the
    {!Radio_schedule_laws.show} that holds it. *)

(** The texts of a programme. *)
type about = Title | Credit | Concept | Topic | Audience | Aim | Direction | Sound | Lens

val abouts : about list
val about_key : about -> string
val about_most : about -> int
(** The most characters that the station takes for it. *)

type channel = {
  id : string;
  name : string;
  frequency : string;
  description : string;
  brief_editor : string option;
  pop_up : bool;  (** Opened while the station was on the air ({!Radio_station_lineup}). *)
  air : programme Radio_schedule_laws.channel;  (** Its programmes, the earliest first. *)
}

type t = {
  name : string;
  motto : string;
  timezone : string;
  zone : Iana_zone.t;
  outlet : string;
  language : string;
  country : string;
  device_name : string;
  script_delivery : delivery;
  review_repeated_questions : bool;
  recover_unread_reviews : bool;
  explicit_panel_turns : bool;
  review_prepared_replies : bool;
  station_music : station_music;
  require_station_music_choice : bool;
  listener_promos : string list;
  listener_promos_for_originals : bool;
  prefer_auto_sources : bool;
  listener_counts : listener_limits option;
  unavailable_youtube_embeds : string list;
  one_play_per_day : bool;
  song_cooldown_hours : int;
  fallback_excerpt_cooldown_hours : int option;
  repeat_break_music : bool;
  recordings : recording list;
  same_recording_seconds : int;
  pre_break_seconds : int;
  max_pre_break_seconds : int;
  break_reminder_seconds : int;
  standby_failover_seconds : int;
  standby_offer_timeout_seconds : int;
  idle_spot_delay_seconds : int;
  notice_repeat_seconds : int;
  timed_minutes : int list;
  timed_window_seconds : int;
  timed_rest_seconds : int;
  decide_timeout_seconds : float;
  request_hold_seconds : int;
  panel_pickup_hold_seconds : int;
  reading_after_silence_seconds : int;
  handover_seconds : int;
  voice_lookahead_seconds : int;
  tts_http_timeout_seconds : int;
  dialogue_first_audio_timeout_seconds : int;
  ffmpeg_encode_timeout_seconds : int;
  local_tts_timeout_seconds : int;
  speech_retry_seconds : int;
  panel_ask_timeout_seconds : int;
  panel_buffer_seconds : int;
  buffer_panel_after_song : bool;
  panel_idle_seconds : int;
  panel_start_seconds : int;
  panel_followup_seconds : int;
  panel_review_seconds : int;
  max_consecutive_spots : int;
  auto_dj_enabled : bool;
  one_song_ahead : bool;
  trust_cf_headers : bool;
  allow_open_hosting : bool;
  default_host : string option;
  credits : (string * string) list;
  speech : (string * speech) list;
  local_voices : (string * voice_engine) list;
  hosts : string list;
  panelists : string list;
  standby_hosts : string list;
  newsroom : string list;
  calendar_editor : string option;
  news_editor : string option;
  channels : channel list;
}

val speech_retry_limit : int
(** Maximum interval in seconds, for both the setting and later recording attempts. *)

(** What a setting is when the file leaves it out. Here are the ones that
    {!Radio_station_document} leaves out, too. *)
module Default : sig
  val same_recording_seconds : int
  val timed_window_seconds : int
  val timed_rest_seconds : int
  val decide_timeout_seconds : float
  val panel_pickup_hold_seconds : int
  val handover_seconds : int
  val voice_lookahead_seconds : int
  val tts_http_timeout_seconds : int
  val dialogue_first_audio_timeout_seconds : int
  val ffmpeg_encode_timeout_seconds : int
  val local_tts_timeout_seconds : int
  val speech_retry_seconds : int
end

val programmes :
  default_host:string option -> string -> Otoml.t list -> (programme Radio_schedule_laws.show list, string) result
(** A channel's programmes from their tables, the earliest first. The text is
    what an error calls the channel. *)

val route_name : route -> string
(** The name of its speech model, as the settings have it. *)

val route_voice : route -> string option
(** The name of its voice, when the settings give one. *)

val route : (string * voice_engine) list -> string -> Otoml.t -> (route, string) result
(** A speech model by its name, or a table with the name and a voice. *)

val speech : (string * voice_engine) list -> string -> Otoml.t -> (speech, string) result
(** The table of one speaker, with the station's own speech models. The text is what
    an error calls the table. *)

val country : string -> (string, string) result
(** The station's two-letter storefront, in uppercase. *)

val with_channels : t -> channel list -> (t, string) result
(** The station with these channels. Refused when two have the same id, or
    somebody would present two of them in the same hour. *)

val check_editors : newsroom:string list -> channel -> (unit, string) result
(** Check the editors of this channel against the same newsroom as a
    settings file. A replacement timetable may name new music editors. *)

val most_bytes : int
(** No [station.toml] is larger. *)

val of_toml : string -> (t, string) result
(** The settings in the text of a [station.toml]. The first thing wrong is
    the error, with the table and the key it is in. A key the station does
    not know is refused. *)

val credit : t -> string -> string
(** The public name of a participant, or their handle without a credit. *)

val music_choice_required : t -> bool
(** A presenter must specify a choice only when the station supplies
    music on failure and the operator has required the choice. *)

val load : string -> (t, string) result
(** {!of_toml} of a file. Refused: a file or a folder on its path that
    belongs to another user or that others can write, a symbolic link, and
    more than 512 KiB. *)

(** {1 Who can be on it} *)

val all_hosts : t -> string list
(** The hosts of the station, then those of its channels and programmes. A
    name can be there more than once. *)

val all_panelists : t -> string list
(** The panel of the station, then that of each programme, likewise. *)
