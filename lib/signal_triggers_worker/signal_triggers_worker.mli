(** The signal-triggers package's two ports. A UDP, OSC, MQTT or other
    signal reaches MASC only as a signed request to the host's webhook
    ingress, which an operator's bridge sends. The worker takes no input of
    its own: it reports that the host admits the signals, and a direct
    [send] fails before any effect. *)

val server : unit -> Addon_worker.server
