(** The 22 signals the bridge turns into webhooks, as [hub.py] names them in
    [ALL_SIGNAL_KINDS]. A payload's [trigger_kind] is one of these names. *)

type t =
  | Udp
  | Port_knock
  | Tcp
  | Unix_socket  (** ["unix"] *)
  | Net_presence
  | Websocket
  | Mqtt
  | Sse
  | Audio_freq
  | Osc
  | Midi
  | Bluetooth
  | Thunderbolt_usb
  | Serial_uart
  | Fs_watch
  | Call_poke
  | Cron_pulse
  | Git_watch
  | Stdin_pipe
  | Http_poll
  | Process_watch
  | Power_battery

val all : t list
(** In [ALL_SIGNAL_KINDS] order. *)

val to_string : t -> string
val of_string : string -> t option
