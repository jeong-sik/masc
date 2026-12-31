(** The TRPG table Lane Add-on worker (add-on OCaml RFC #60623, layer 4).

    The host asks what the table waits for ([lane_host_requests]) and brings
    each answer ([lane_host_result]): the scene, what each character does and
    the story of the next campaign. The operator opens and ends campaigns
    through [lane_act]. The table's screen is served on a loopback port beside
    them. *)

module Manifest = Trpg_table_worker_manifest
module Tools = Trpg_table_worker_tools
module Input = Trpg_table_worker_input
module Reply = Trpg_table_worker_reply
module State = Trpg_table_worker_state
module Status = Trpg_table_worker_status
module Frames = Trpg_table_worker_frames
module Site = Trpg_table_worker_site
module Web = Trpg_table_worker_web

type options

val options_of_args : string list -> (options, string) result
(** [--state-dir DIR --screen-port PORT], both required. The files written into
    the worker are read here, so a worker without one does not start. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serves the tools over stdio and the screen on its port, until the host
    closes stdio. The table plays on without the port. *)
