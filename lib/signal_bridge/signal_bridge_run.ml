module Captures = Signal_bridge_captures
module Config = Signal_bridge_config
module Delivery = Signal_bridge_delivery
module Doors = Signal_bridge_doors
module Kind = Signal_triggers.Kind
module Midi = Signal_triggers.Midi
module Ports = Signal_bridge_ports
module Source = Signal_bridge_source
module Streams = Signal_bridge_streams
module Trouble = Signal_bridge_trouble
module Udp_payload = Signal_triggers.Udp_payload
module Watchers = Signal_bridge_watchers
module Web = Signal_bridge_web

let longest_datagram = 65_535
let longest_midi = 4096

(* Another program on the same port sends its own messages. *)
let osc_prefix = "/masc/"

let osc = match Udp_payload.osc_prefix osc_prefix with
  | Some prefix -> Udp_payload.Osc_only prefix
  | None -> invalid_arg "Signal_bridge.Run: the OSC prefix is not UTF-8"

let every_message = match Midi.filter () with
  | Ok filter -> filter
  | Error (Midi.Bad_channel _ | Midi.Bad_note _) -> invalid_arg "Signal_bridge.Run: a filter without a limit"

let route t : Source.t -> unit = function
  | Udp (reach, address) -> Ports.datagrams t reach address ~longest:longest_datagram (Udp_payload.signal Any)
  | Osc (reach, address) -> Ports.datagrams t reach address ~longest:longest_datagram (Udp_payload.signal osc)
  | Midi (reach, address) -> Ports.datagrams t reach address ~longest:longest_midi (Midi.signal every_message)
  | Tcp (reach, address) -> Ports.tcp t reach address
  | Unix_socket path -> Ports.unix_socket t path
  | Port_knock (reach, host, tracker) -> Ports.knocks t reach ~host tracker
  | Websocket (door, address) -> Doors.websocket t door address
  | Call_poke (door, address) -> Doors.call_poke t door address
  | Mqtt (broker, subscription) -> Streams.mqtt t broker subscription
  | Sse { url; token } -> Streams.sse t url ~token
  | Audio_freq { rate; detector } -> Captures.audio t ~rate detector
  | Serial_uart serial -> Captures.serial t serial
  | Stdin_pipe { pattern; matches } -> Captures.standard_input t ~pattern matches
  | Cron_pulse schedule -> Captures.pulses t schedule
  | Bluetooth part -> Watchers.bluetooth t part
  | Thunderbolt_usb part -> Watchers.thunderbolt_usb t part
  | Fs_watch folder -> Watchers.files t folder
  | Net_presence address -> Watchers.presence t address
  | Git_watch { folder; every } -> Watchers.git t folder ~every
  | Http_poll { url; token; every } -> Watchers.http t url ~token ~every
  | Process_watch { name; every } -> Watchers.processes t name ~every
  | Power_battery { low; every } -> Watchers.power t ~low ~every

let run env routes =
  let web = Web.create env in
  let failed, fail = Eio.Promise.create () in
  let one (config : Config.route) () =
    let t = Delivery.create env web config in
    Delivery.say t "%s to %s" (Kind.to_string config.kind) (Web.shown config.url);
    match Trouble.attempt (fun () -> route t config.source) with
    | Ok () -> Delivery.say t "the input ended"
    | Error why ->
      (* Another route may have failed first. *)
      let (_ : bool) = Eio.Promise.try_resolve fail (Printf.sprintf "signal %s failed: %s" config.id why) in
      Eio.Fiber.await_cancel () in
  Eio.Fiber.first
    (fun () -> Eio.Fiber.all (List.map one routes); Ok ())
    (fun () -> Error (Eio.Promise.await failed))
