(** The signal-triggers bridge's wire: signal kinds and protocols, JSON as
    the Python bridge read and wrote it, the signed request per protocol,
    the codecs that turn a datagram, a call, a knock, a clock, a stream's
    frames or a frame of audio into a signal's fields, and the readers that
    turn a command's output, a directory listing or a poll into the
    signals of a change (add-on OCaml RFC #60623, layer 6). *)

module Kind = Signal_kind
module Protocol = Signal_protocol
module Json = Signal_json
module Time = Signal_time
module Secret = Signal_secret
module Payload = Signal_payload
module Sender = Signal_sender
module Wol = Signal_wol
module Osc = Signal_osc
module Udp_payload = Signal_udp_payload
module Call_payload = Signal_call_payload
module Knock = Signal_knock
module Midi = Signal_midi
module Cron = Signal_cron
module Cron_pulse = Signal_cron_pulse
module Read = Signal_read
module Websocket = Signal_websocket
module Mqtt = Signal_mqtt
module Mqtt_topic = Signal_mqtt_topic
module Sse = Signal_sse
module Tone = Signal_tone
module Device = Signal_device
module Wifi = Signal_wifi
module Fs = Signal_fs
module Git = Signal_git
module Process = Signal_process
module Power = Signal_power
module Http_poll = Signal_http_poll
