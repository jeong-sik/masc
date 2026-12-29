let hear ~closed connection () = match Wss_connection.read connection with
  | Message text -> Some text
  | Closed { code; reason = _ } -> closed code; None
  | exception End_of_file -> None

let connect env : Radio_voices_dialogue.connect = fun ~url ~closed talk ->
  match
    Eio.Switch.run (fun sw ->
      let connection = Wss_connection.connect ~liveness:Protocol_heartbeat ~sw ~env ~url in
      Fun.protect ~finally:(fun () -> Wss_connection.close connection) (fun () ->
        talk { send = Wss_connection.send_text connection; hear = hear ~closed connection }))
  with
  | said -> said
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  (* The name, the network, TLS and the service each fail with an exception of
     their own. *)
  | exception error -> Error (Printexc.to_string error)
