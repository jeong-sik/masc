type t =
  | Udp
  | Port_knock
  | Tcp
  | Unix_socket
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

let all =
  [ Udp; Port_knock; Tcp; Unix_socket; Net_presence; Websocket; Mqtt; Sse; Audio_freq; Osc; Midi; Bluetooth;
    Thunderbolt_usb; Serial_uart; Fs_watch; Call_poke; Cron_pulse; Git_watch; Stdin_pipe; Http_poll;
    Process_watch; Power_battery ]

let to_string = function
  | Udp -> "udp"
  | Port_knock -> "port_knock"
  | Tcp -> "tcp"
  | Unix_socket -> "unix"
  | Net_presence -> "net_presence"
  | Websocket -> "websocket"
  | Mqtt -> "mqtt"
  | Sse -> "sse"
  | Audio_freq -> "audio_freq"
  | Osc -> "osc"
  | Midi -> "midi"
  | Bluetooth -> "bluetooth"
  | Thunderbolt_usb -> "thunderbolt_usb"
  | Serial_uart -> "serial_uart"
  | Fs_watch -> "fs_watch"
  | Call_poke -> "call_poke"
  | Cron_pulse -> "cron_pulse"
  | Git_watch -> "git_watch"
  | Stdin_pipe -> "stdin_pipe"
  | Http_poll -> "http_poll"
  | Process_watch -> "process_watch"
  | Power_battery -> "power_battery"

let of_string name = List.find_opt (fun kind -> String.equal (to_string kind) name) all
