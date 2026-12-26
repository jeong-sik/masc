(** See [tls_stream_socket.mli]. *)

let record_bytes = 16_384

module Socket = struct
  type tag = [ `Generic ]

  type t =
    { tls : Tls_eio.t
    ; on_send_shutdown : unit -> unit
    }

  let read_methods = []
  let single_read t dst = Eio.Flow.single_read t.tls dst

  let single_write t bufs =
    Eio.Flow.single_write
      t.tls
      (Server_connection_socket.head_within ~room:record_bytes bufs)
  ;;

  let copy t ~src = Eio.Flow.copy src t.tls

  (* tls-eio treats [`All] as [`Send]: it writes close_notify and leaves the
     flow below open, so the peer still has to close after either. A plain
     socket's [`All] closes both directions itself and has nothing to wait
     for. *)
  let shutdown t command =
    (match command with
     | `Send | `All -> t.on_send_shutdown ()
     | `Receive -> ());
    Eio.Flow.shutdown t.tls command
  ;;

  let close t = Eio.Flow.close t.tls
end

let handler = Eio.Net.Pi.stream_socket (module Socket)
let wrap ~on_send_shutdown tls = Eio.Resource.T ({ Socket.tls; on_send_shutdown }, handler)
