(* Keep a dedicated socket for the lifetime of the server. Reusing the port
   across starts prevents a provider which is still stopping from reaching a
   different service. The ingress checks the current origin on every request. *)
type listener =
  { root : Eio.Switch.t
  ; origin : string
  }

let active : listener option ref = ref None
let start_lock = Eio.Mutex.create ()

let bind ~root ~net ~clock ~receive =
  let host = "127.0.0.1" in
  let config = Http_server_eio.make_config ~host ~port:0 in
  match
    Server_bootstrap_http.listen_tcp_result
      ~sw:root
      ~net
      ~backlog:config.listen_backlog
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  with
  | Error _ -> Error "cannot bind the webhook listener"
  | Ok socket ->
    let port =
      match Eio.Net.listening_addr socket with
      | `Tcp (_, port) -> port
      | `Unix _ -> assert false
    in
    (match
       Server_request_authority.make_trust_policy
         ~bind_host:host ~bind_port:port ~https_port:None ~explicit_base_url:None
     with
     | Error _ ->
       Eio.Net.close socket;
       Error "cannot configure the webhook listener"
     | Ok trust_policy ->
       let listener = { root; origin = Host_address.loopback_origin ~port } in
       let request_handler = Server_http_ingress.webhook_http1_handler ~trust_policy ~receive in
       let clear () =
         match !active with
         | Some current when current == listener -> active := None
         | Some _ | None -> ()
       in
       Eio.Switch.on_release root clear;
       active := Some listener;
       Eio.Fiber.fork_daemon ~sw:root (fun () ->
         Fun.protect ~finally:clear (fun () ->
           Eio.Switch.run (fun sw ->
             Server_bootstrap_http.serve
               ~sw ~clock ~socket ~addr_label:listener.origin ~request_handler));
         `Stop_daemon);
       Ok listener.origin)
;;

let ensure ~receive =
  Eio_context.run_on_owner_domain (fun () ->
    match Eio_context.get_owner_root_switch_opt (), Eio_context.get_net_opt (),
          Eio_context.get_clock_opt () with
    | Some root, Some net, Some clock ->
      Eio.Mutex.use_rw ~protect:true start_lock (fun () ->
        match !active with
        | Some current when current.root == root -> Ok current.origin
        | Some _ | None -> bind ~root ~net ~clock ~receive)
    | _ -> Error "the server is not ready to receive webhooks")
;;
