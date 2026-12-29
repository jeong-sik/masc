(** What a [keeper_surface_read] call asks for, from its [mode] argument. *)

type surface_read_mode =
  | Local_lane
  | Message_file
  | Discord_channel
  | Messages  (** A Discord channel's or a Slack channel's, by [surface]. *)
  | Discord_members
  | Discord_member
  | Emojis  (** A Discord server's or the Slack workspace's, by [surface]. *)
  | Discord_roles
  | Discord_channels
  | Slack_thread
  | Slack_templates  (** The message templates of this build, not of Slack. *)

val surface_read_mode_of_args : Yojson.Safe.t -> (surface_read_mode, string) result
(** [Local_lane] when the call names no mode. *)

val surface_read_mode_label : surface_read_mode -> string
