(** The camera package's two ports and its process (add-on OCaml RFC #60623,
    layer 3): [lane_observe] reads the local preview's state, and
    [request_preview] asks the operator on this computer to preview or
    disconnect. The controls page runs beside them on 127.0.0.1. *)

module Preview = Camera_preview
module Controls = Camera_controls
module Changes = Camera_changes

val server : Camera_preview.t -> Addon_worker.server
(** The MCP ports over one preview. The first call that passes fixes the
    worker's context; a call from another instance or incarnation is
    refused. *)

type options

val options_of_args : string list -> (options, string) result
(** [--port N], and [--masc-port N] with [--webhook-key PATH] together or
    not at all. Without [--port] the controls listen on 19473. *)

val run : options -> Eio_unix.Stdenv.base -> unit
(** Serve the controls and, with a webhook key, post every state change,
    until the host closes stdio. *)
