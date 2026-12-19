(** The signal-triggers bridge's wire: signal kinds and protocols, JSON as
    the Python bridge read and wrote it, and the signed request per
    protocol (add-on OCaml RFC #60623, layer 6). *)

module Kind = Signal_kind
module Protocol = Signal_protocol
module Json = Signal_json
module Time = Signal_time
module Secret = Signal_secret
module Payload = Signal_payload
module Sender = Signal_sender
