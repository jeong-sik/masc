(** One request's view of the connection it goes out on. *)

(** The connection with every read and write recorded in [wire]. Interim
    responses are read past ({!Final_response_bytes}), and a large write goes
    down in slices with a yield between them, so the domain's other fibers
    run while it is encrypted. *)
val track
  :  wire:Request_wire.t
  -> [> `Close | `Flow | `R | `Shutdown | `W ] Eio.Flow.source
  -> Http_client_cache.connection
