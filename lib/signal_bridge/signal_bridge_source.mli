(** What one route listens to or looks at, read from its kind and argument. *)

module Address = Signal_bridge_address
module Web = Signal_bridge_web

(** Who may ring over HTTP or a WebSocket. *)
type door =
  | With_token of { token : string; reach : Address.reach }
  | Anyone_on_this_computer

type serial = { device : string; baud : int }
type broker = { address : Address.t; tls : bool; login : Signal_triggers.Mqtt.login }

type t =
  | Udp of Address.reach * Address.t
  | Osc of Address.reach * Address.t
  | Tcp of Address.reach * Address.t
  | Midi of Address.reach * Address.t
  | Port_knock of Address.reach * string * Signal_triggers.Knock.t  (** The host. *)
  | Unix_socket of string
  | Websocket of door * Address.t
  | Call_poke of door * Address.t
  | Mqtt of broker * Signal_triggers.Mqtt.subscription
  | Sse of { url : Web.url; token : string option }
  | Audio_freq of { rate : int; detector : Signal_triggers.Tone.detector }
  | Serial_uart of serial
  | Stdin_pipe of { pattern : string; matches : string -> bool }
  | Cron_pulse of Signal_triggers.Cron_pulse.schedule
  | Bluetooth of string  (** Part of a name or an id; empty for every device. *)
  | Thunderbolt_usb of string
  | Fs_watch of string
  | Net_presence of Address.t option
  | Git_watch of { folder : string; every : float }
  | Http_poll of { url : Web.url; token : string option; every : float }
  | Process_watch of { name : string; every : float }
  | Power_battery of { low : int; every : float }  (** Low at so many percent. *)

type given = {
  arg : string;
  token : string option;  (** What a caller must know, or what this route gives. *)
  every : float option;  (** Seconds between two looks. *)
  reach : Address.reach;
  no_token : bool;  (** Let anyone on this computer ring without a token. *)
  login : Signal_triggers.Mqtt.login;  (** Who this route is to the broker. *)
  tls : bool;  (** Reach the broker over TLS. *)
}

val read : Signal_triggers.Kind.t -> given -> (t, string) result
(** A setting that this kind does not use is refused. *)
