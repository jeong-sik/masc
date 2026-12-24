module Address = Signal_bridge_address
module Web = Signal_bridge_web
module Cron = Signal_triggers.Cron
module Cron_pulse = Signal_triggers.Cron_pulse
module Kind = Signal_triggers.Kind
module Knock = Signal_triggers.Knock
module Mqtt = Signal_triggers.Mqtt
module Topic = Signal_triggers.Mqtt_topic
module Text = Signal_triggers.Text
module Tone = Signal_triggers.Tone

let ( let* ) = Result.bind

type door = With_token of { token : string; reach : Address.reach } | Anyone_on_this_computer
type serial = { device : string; baud : int }
type broker = { address : Address.t; tls : bool; login : Mqtt.login }

type t =
  | Udp of Address.reach * Address.t
  | Osc of Address.reach * Address.t
  | Tcp of Address.reach * Address.t
  | Midi of Address.reach * Address.t
  | Port_knock of Address.reach * string * Knock.t
  | Unix_socket of string
  | Websocket of door * Address.t
  | Call_poke of door * Address.t
  | Mqtt of broker * Mqtt.subscription
  | Sse of { url : Web.url; token : string option }
  | Audio_freq of { rate : int; detector : Tone.detector }
  | Serial_uart of serial
  | Stdin_pipe of { pattern : string; matches : string -> bool }
  | Cron_pulse of Cron_pulse.schedule
  | Bluetooth of string
  | Thunderbolt_usb of string
  | Fs_watch of string
  | Net_presence of Address.t option
  | Git_watch of { folder : string; every : float }
  | Http_poll of { url : Web.url; token : string option; every : float }
  | Process_watch of { name : string; every : float }
  | Power_battery of { low : int; every : float }

type given = {
  arg : string;
  token : string option;
  every : float option;
  reach : Address.reach;
  no_token : bool;
  login : Mqtt.login;
  tls : bool;
}

let refuse format = Printf.ksprintf Result.error format
let or_else default text = if String.equal text "" then default else text
let number text = Option.bind (float_of_string_opt text) (fun read -> if Float.is_finite read then Some read else None)

let whole text = match Text.ascii_number text with
  | `Number read -> Some read
  | `Not_digits | `Too_long -> None

(* -- Ports in a row. -- *)

let knock reach arg =
  let arg = or_else "127.0.0.1:7001,7002,7003" arg in
  match String.rindex_opt arg ':' with
  | None -> refuse "%S is not HOST:PORT,PORT" arg
  | Some colon ->
    let ports = List.map Text.strip
        (String.split_on_char ',' (String.sub arg (colon + 1) (String.length arg - colon - 1))) in
    let* ports = List.fold_right (fun port ports ->
        let* ports = ports in
        match whole port with
        | Some port when port > 0 -> Ok (port :: ports)
        | Some _ | None -> refuse "%S is not a port" port) ports (Ok []) in
    let* { Address.host; port = _ } = Address.of_string (String.sub arg 0 colon ^ ":0") in
    (match Knock.create ports with
     | Ok tracker -> Ok (Port_knock (reach, host, tracker))
     | Error (Knock.Sequence_length count) -> refuse "a knock has 1 to 16 ports, not %d" count
     | Error (Knock.Port_out_of_range port) -> refuse "%d is not a port" port
     | Error (Knock.Bad_window window) -> refuse "a knock cannot take %g seconds" window
     | Error (Knock.Bad_max_peers peers) -> refuse "a knock cannot follow %d callers" peers)

(* -- Topics. -- *)

let topic text = match Topic.filter text with
  | Ok filter -> Ok filter
  | Error Topic.Empty_or_nul -> Error "a topic filter must not be empty or hold a NUL"
  | Error Topic.Bad_hash -> refuse "%S: # stands alone at the end" text
  | Error Topic.Bad_plus -> refuse "%S: + stands alone between two /" text
  | Error Topic.Filter_not_utf8 -> Error "a topic filter must be UTF-8"
  | Error Topic.Filter_too_long -> Error "a topic filter is too long"

let mqtt given arg =
  let broker, topics = match Text.split arg with
    | [] -> "127.0.0.1:1883", []
    | broker :: topics -> broker, topics in
  let* address = Address.of_string broker in
  let first, others = match topics with
    | [] -> "home/#", []
    | first :: others -> first, others in
  let* first = topic first in
  let* others = List.fold_right (fun text topics ->
      let* topics = topics in
      Result.map (fun topic -> topic :: topics) (topic text)) others (Ok []) in
  match Mqtt.subscription first others with
  | Some subscription -> Ok (Mqtt ({ address; tls = given.tls; login = given.login }, subscription))
  | None -> Error "these topic filters are too long for one subscription"

(* -- Tones. -- *)

(* The capture runs at the rate that still holds the tone. *)
let voice_rate = 16000
let full_rate = 48000
let above_voice = 7500.

let detector ?target_hz ?dtmf ?peak_db rate = match Tone.detector ?target_hz ?dtmf ?peak_db rate with
  | Ok detector -> Ok (Audio_freq { rate; detector })
  | Error (Tone.Bad_sample_rate rate | Tone.Rate_below_a_frame rate | Tone.Unheard_dtmf rate) ->
    refuse "nothing is heard at %d samples a second" rate
  | Error Tone.Nothing_to_detect -> Error "there is no tone to listen for"
  | Error (Tone.Unheard_target hz) -> refuse "a tone of %g Hz is not heard" hz
  | Error (Tone.Unreachable_peak db) -> refuse "no sound reaches %g dB" db

let audio arg =
  let low = String.lowercase_ascii arg in
  if String.equal low "dtmf" then detector ~dtmf:true voice_rate
  else if String.starts_with ~prefix:"-" low then
    let level = if String.ends_with ~suffix:"db" low then String.sub low 0 (String.length low - 2) else low in
    match number (Text.strip level) with
    | Some peak_db when peak_db < 0. -> detector ~peak_db voice_rate
    | Some _ | None -> refuse "%S is not a level below 0 dB" arg
  else match number (or_else "1000" low) with
    | Some target_hz when target_hz > 0. ->
      detector ~target_hz (if target_hz >= above_voice then full_rate else voice_rate)
    | Some _ | None -> refuse "%S is not dtmf, a frequency in Hz or a level such as -20dB" arg

(* -- Clocks. -- *)

let cron_problem = function
  | Cron.Field_count text -> refuse "%S does not have five fields" text
  | Cron.Empty_element text -> refuse "%S has an empty item" text
  | Cron.Bad_step text -> refuse "%S is not a step" text
  | Cron.Bad_range text -> refuse "%S is not a range" text
  | Cron.Out_of_bounds text | Cron.Range_out_of_bounds text -> refuse "%S is outside its field" text
  | Cron.Bad_token text -> refuse "%S is not a number, a range or *" text
  | Cron.Too_many_digits text -> refuse "%S is too long" text

let shortest_pulse = 1.

let cron arg =
  match Text.split arg with
  | [ _; _; _; _; _ ] ->
    (match Cron.parse arg with
     | Ok schedule -> Ok (Cron_pulse (Cron_pulse.Cron schedule))
     | Error problem -> cron_problem problem)
  | _ ->
    (match Option.bind (number (or_else "300" arg)) (fun seconds ->
         if seconds < shortest_pulse then None else Cron_pulse.interval seconds) with
     | Some interval -> Ok (Cron_pulse (Cron_pulse.Every interval))
     | None -> refuse "%S is neither five cron fields nor seconds from 1" arg)

(* -- The others. -- *)

let serial arg =
  let default = "/dev/cu.usbmodem1101" in
  match String.rindex_opt arg '@' with
  | None | Some 0 -> Ok (Serial_uart { device = or_else default arg; baud = 115200 })
  | Some at ->
    let device = Text.strip (String.sub arg 0 at) in
    (match whole (Text.strip (String.sub arg (at + 1) (String.length arg - at - 1))) with
     | Some baud when baud > 0 -> Ok (Serial_uart { device = or_else default device; baud })
     | Some _ | None -> refuse "%S has no speed after @" arg)

let longest_pattern = 512

let stdin_pipe pattern =
  if String.equal pattern "" then
    Ok (Stdin_pipe { pattern; matches = (fun line -> not (String.equal (Text.strip line) "")) })
  else if String.length pattern > longest_pattern then refuse "a pattern holds at most %d bytes" longest_pattern
  else match Re.Perl.re pattern with
    | parsed ->
      let compiled = Re.compile parsed in
      Ok (Stdin_pipe { pattern; matches = Re.execp compiled })
    | exception (Re.Perl.Parse_error | Re.Perl.Not_supported) ->
      refuse "%S is not a pattern that this bridge reads" pattern

let battery arg = match whole (or_else "20" arg) with
  | Some low when low >= 1 && low <= 99 -> Ok low
  | Some _ | None -> refuse "%S is not a charge from 1 to 99 percent" arg

let shortest_look = 0.05

let every given default = match given.every with
  | None -> Ok default
  | Some seconds when Float.is_finite seconds && seconds >= shortest_look -> Ok seconds
  | Some seconds -> refuse "interval_sec is %g, below %g" seconds shortest_look

let door given = match given.token, given.no_token with
  | Some token, _ -> Ok (With_token { token; reach = given.reach })
  | None, true -> Ok Anyone_on_this_computer
  | None, false -> Error "it needs inbound_token_env, or allow_unauthenticated_local for this computer alone"

type setting = Token | Interval | Remote_bind | No_token | Login | Over_tls

let setting_name = function
  | Token -> "inbound_token_env"
  | Interval -> "interval_sec"
  | Remote_bind -> "allow_remote_bind"
  | No_token -> "allow_unauthenticated_local"
  | Login -> "user_env"
  | Over_tls -> "tls"

let settings (kind : Kind.t) = match kind with
  | Udp | Osc | Tcp | Midi | Port_knock -> [ Remote_bind ]
  | Websocket | Call_poke -> [ Token; Remote_bind; No_token ]
  | Sse -> [ Token ]
  | Http_poll -> [ Token; Interval ]
  | Git_watch | Process_watch | Power_battery -> [ Interval ]
  | Mqtt -> [ Login; Over_tls ]
  | Unix_socket | Audio_freq | Serial_uart | Stdin_pipe | Cron_pulse | Bluetooth | Thunderbolt_usb
  | Fs_watch | Net_presence -> []

let given_settings given =
  List.filter_map (fun (setting, is_given) -> if is_given then Some setting else None)
    [ Token, Option.is_some given.token; Interval, Option.is_some given.every;
      Remote_bind, (match given.reach with Address.Any_address -> true | Address.This_computer -> false);
      No_token, given.no_token;
      Login, (match given.login with Mqtt.Anonymous -> false | Mqtt.User _ | Mqtt.User_and_password _ -> true);
      Over_tls, given.tls ]

(* An operator who gives a token believes that it is asked for. *)
let only_its_own (kind : Kind.t) given =
  match List.find_opt (fun setting -> not (List.mem setting (settings kind))) (given_settings given) with
  | None -> Ok ()
  | Some setting -> refuse "%s has no use for %s" (Kind.to_string kind) (setting_name setting)

let read (kind : Kind.t) given =
  let* () = only_its_own kind given in
  let arg = Text.strip given.arg in
  let listen default make =
    Result.map (fun address -> make given.reach address) (Address.of_string (or_else default arg)) in
  let behind default make =
    let* address = Address.of_string (or_else default arg) in
    Result.map (fun door -> make door address) (door given) in
  match kind with
  | Udp -> listen "127.0.0.1:9100" (fun reach address -> Udp (reach, address))
  | Osc -> listen "127.0.0.1:9000" (fun reach address -> Osc (reach, address))
  | Tcp -> listen "127.0.0.1:9101" (fun reach address -> Tcp (reach, address))
  | Midi -> listen "127.0.0.1:5004" (fun reach address -> Midi (reach, address))
  | Port_knock -> knock given.reach arg
  | Unix_socket -> Ok (Unix_socket (or_else "./.masc/signal-trigger.sock" arg))
  | Websocket -> behind "127.0.0.1:9103" (fun door address -> Websocket (door, address))
  | Call_poke -> behind "127.0.0.1:9102" (fun door address -> Call_poke (door, address))
  | Mqtt -> mqtt given arg
  | Sse ->
    Result.map (fun url -> Sse { url; token = given.token }) (Web.url (or_else "http://127.0.0.1:8080/events" arg))
  | Audio_freq -> audio arg
  | Serial_uart -> serial arg
  | Stdin_pipe -> stdin_pipe given.arg
  | Cron_pulse -> cron arg
  | Bluetooth -> Ok (Bluetooth arg)
  | Thunderbolt_usb -> Ok (Thunderbolt_usb arg)
  | Fs_watch -> Ok (Fs_watch (or_else "./inbox" arg))
  | Net_presence ->
    if List.mem (String.lowercase_ascii arg) [ ""; "wifi" ] then Ok (Net_presence None)
    else Result.map (fun address -> Net_presence (Some address)) (Address.of_string arg)
  | Git_watch -> Result.map (fun every -> Git_watch { folder = or_else "." arg; every }) (every given 2.)
  | Http_poll ->
    let* url = Web.url arg in
    Result.map (fun every -> Http_poll { url; token = given.token; every }) (every given 30.)
  | Process_watch ->
    if String.equal arg "" then Error "it needs a part of the program's name"
    else Result.map (fun every -> Process_watch { name = arg; every }) (every given 2.)
  | Power_battery ->
    let* low = battery arg in
    Result.map (fun every -> Power_battery { low; every }) (every given 10.)
