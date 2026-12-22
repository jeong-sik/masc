external set_keepalive
  :  Unix.file_descr
  -> every_s:int
  -> probes:int
  -> unit
  = "masc_tcp_keepalive_set"

type net = [ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t

type t =
  { net : net
  ; unreachable_within_s : unit -> float
  }

(* In ninths of the bound: a connection is probed once it has been quiet for
   one, and every one after that. The seventh probe without an answer ends it
   at the eighth. When the peer vanished with the last byte, that is before a
   timer set to the bound. An outage ends nothing as long as one probe after it
   is answered, so it may last six. *)
let steps_in_bound = 9.
let probes = 7

let watch t address fd =
  let every_s = max 1 (int_of_float (t.unreachable_within_s () /. steps_in_bound)) in
  try Eio_unix.Fd.use_exn "setsockopt" fd (fun fd -> set_keepalive fd ~every_s ~probes)
  with
  | Unix.Unix_error (error, _, _) ->
    (* The peer may have reset the connection already, which macOS answers with
       EINVAL. The first read says so better than a refused connect would. *)
    Log.Transport.warn
      "connection to %s is not watched for an unreachable peer: %s"
      (Format.asprintf "%a" Eio.Net.Sockaddr.pp address)
      (Unix.error_message error)
;;

module Network = struct
  type nonrec t = t
  type tag = [ `Generic | `Unix ]

  let connect t ~sw address =
    let socket =
      try Eio.Net.connect ~sw t.net address with
      | Eio.Io (error, _) ->
        (* Its context names the address, and so will the one that the caller's
           own [Eio.Net.connect] adds. *)
        let bt = Printexc.get_raw_backtrace () in
        Printexc.raise_with_backtrace (Eio.Exn.create error) bt
    in
    (match address with
     | `Tcp _ -> Option.iter (watch t address) (Eio_unix.Resource.fd_opt socket)
     | `Unix _ -> ());
    socket
  ;;

  let listen t ~reuse_addr ~reuse_port ~backlog ~sw address =
    Eio.Net.listen t.net ~reuse_addr ~reuse_port ~backlog ~sw address
  ;;

  let datagram_socket t ~reuse_addr ~reuse_port ~sw address =
    Eio.Net.datagram_socket t.net ~reuse_addr ~reuse_port ~sw address
  ;;

  let getaddrinfo t ~service host = Eio.Net.getaddrinfo t.net ~service host
  let getnameinfo t address = Eio.Net.getnameinfo t.net address
end

let wrap ~unreachable_within_s net =
  Eio.Resource.T ({ net; unreachable_within_s }, Eio.Net.Pi.network (module Network))
;;
