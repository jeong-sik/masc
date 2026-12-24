(** The operator's side of the signal triggers (add-on OCaml RFC #60623,
    layer 6), run as [masc-addon-worker signal-hub] beside a signal source and
    [masc-addon-worker signal-send] to try a route out. *)

module Address = Signal_bridge_address
module Config = Signal_bridge_config
module Doors = Signal_bridge_doors
module Lines = Signal_bridge_lines
module Readings = Signal_bridge_readings
module Source = Signal_bridge_source
module Web = Signal_bridge_web

val hub : Eio_unix.Stdenv.base -> string list -> int
(** [--config FILE] or [--routes JSON] ({!Config.of_text}), a [FILE] of [-]
    being the standard input. With [--dry-run] it reads the routes and starts
    none. The exit status: 0, 1 when a route failed, 2 when the routes cannot
    be read. *)

val send : Eio_unix.Stdenv.base -> string list -> int
