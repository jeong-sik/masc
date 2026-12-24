(** The routes that read what comes in by itself. *)

module Delivery = Signal_bridge_delivery

val audio : Delivery.t -> rate:int -> Signal_triggers.Tone.detector -> unit
(** Listens to the microphone with [rec], [arecord] or [ffmpeg] until the
    program ends. *)

val serial : Delivery.t -> Signal_bridge_source.serial -> unit
(** A signal for each line of a serial device, until it is unplugged. A line
    past 65,536 bytes is left out. *)

val standard_input : Delivery.t -> pattern:string -> (string -> bool) -> unit
(** A signal for each line that the function takes, until the input ends. Fails
    when masc refuses one. *)

val pulses : Delivery.t -> Signal_triggers.Cron_pulse.schedule -> unit
(** Until it is cancelled. *)
