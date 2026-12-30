(** Same-origin, session-authenticated terminal for the managed pool. *)

val expose_controls : Yojson.Safe.t -> Yojson.Safe.t
(** Add the current reader's operator access only to the managed guests.
    Never cache that decision in the shared worker observation. *)

val add_routes :
  transport_sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  controller:(string -> Server_workspace_pool.t) ->
  Http_server_eio.Router.t -> Http_server_eio.Router.t
(** An upgrade does not run anything. The opening message must confirm
    the exact worker, Keeper, generation and visible pool revision. *)
