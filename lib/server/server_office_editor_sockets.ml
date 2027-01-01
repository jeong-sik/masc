module Setting = Office_editor_setting

let editor_socket = "editor.sock"
let masc_socket = "masc.sock"

(* The editor's web server calls masc as a user of its own image, which is no
   user of this computer. The socket leads where masc's port leads already. *)
let masc_socket_permissions = 0o666
let listen_backlog = 128
let accept_retry_s = 1.0

type way =
  { opened_here : Eio.Net.Sockaddr.stream
  ; carried_to : Eio.Net.Sockaddr.stream
  }

let tcp address port : Eio.Net.Sockaddr.stream =
  `Tcp (Eio.Net.Ipaddr.of_raw (Ipaddr.to_octets address), port)
;;

(* A browser opens the editor at this address, so masc has to be able to listen
   there: on this computer, and without a certificate. *)
let where_a_browser_opens_the_editor () =
  let toml_key = Setting.toml_key Setting.Editor in
  match Setting.address Setting.Editor with
  | Error detail -> Error detail
  | Ok None -> Error (toml_key ^ " is not set in runtime.toml")
  | Ok (Some url) ->
    let { Http_origin.scheme; authority = { host; port } } = url.origin in
    (match scheme, port with
     | Http_origin.Http, Some port when Host_address.is_loopback_host host ->
       (match Host_address.url_host_of_string host with
        | Ip_address address -> Ok (tcp address port)
        | Host_name _ -> Ok (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)))
     | (Http_origin.Http | Http_origin.Https), (Some _ | None) ->
       Error
         (Printf.sprintf
            "%s has to be http:// with localhost or a loopback address and a port, because masc \
             listens there when %s is set"
            toml_key
            Setting.socket_folder_toml_key))
;;

let ways ~address ~port =
  match Setting.socket_folder () with
  | None -> Ok []
  | Some folder when Filename.is_relative folder ->
    Error (Setting.socket_folder_toml_key ^ " is not an absolute path")
  | Some folder ->
    let socket name = `Unix (Filename.concat folder name) in
    Result.map
      (fun editor ->
         [ { opened_here = editor; carried_to = socket editor_socket }
         ; { opened_here = socket masc_socket
           ; carried_to = tcp (Host_address.advertised_bind_address address) port
           }
         ])
      (where_a_browser_opens_the_editor ())
;;

(* A side that hung up ends its own direction, as the end of its bytes does. *)
let until_it_hangs_up f =
  try f () with
  | Eio.Io _ | End_of_file -> ()
;;

let carry one other =
  let direction from into () =
    until_it_hangs_up (fun () -> Eio.Flow.copy from into);
    until_it_hangs_up (fun () -> Eio.Flow.shutdown into `Send)
  in
  Eio.Fiber.both (direction one other) (direction other one)
;;

let named address = Format.asprintf "%a" Eio.Net.Sockaddr.pp address

let out_of_reach detail = Log.Server.error "the Excel editor is out of reach: %s" detail

let serve ~sw ~net ~clock { opened_here; carried_to } =
  let socket = Eio.Net.listen net ~sw ~reuse_addr:true ~backlog:listen_backlog opened_here in
  (match opened_here with
   | `Unix path -> Unix.chmod path masc_socket_permissions
   | `Tcp _ -> ());
  let rec accept () =
    (match
       Eio.Net.accept_fork
         ~sw
         socket
         ~on_error:(fun exn ->
           Log.Server.warn
             "a connection of the Excel editor was not carried to %s: %s"
             (named carried_to)
             (Printexc.to_string exn))
         (fun connection (_ : Eio.Net.Sockaddr.stream) ->
            Eio.Switch.run (fun sw -> carry connection (Eio.Net.connect ~sw net carried_to)))
     with
     | () -> ()
     | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
     | exception exn ->
       Log.Server.error
         "a connection of the Excel editor was not accepted at %s: %s"
         (named opened_here)
         (Printexc.to_string exn);
       Eio.Time.sleep clock accept_retry_s);
    accept ()
  in
  accept ()
;;

(* Eio removes the file of a Unix socket when the switch of the listener ends,
   also when the listener did not open, and raises when the file is not there.
   A switch of its own keeps that away from the server's. *)
let open_way ~sw ~net ~clock way =
  Eio.Fiber.fork_daemon ~sw (fun () ->
    try Eio.Switch.run (fun sw -> serve ~sw ~net ~clock way) with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn ->
      out_of_reach (Printf.sprintf "%s: %s" (named way.opened_here) (Printexc.to_string exn));
      `Stop_daemon)
;;

let start ~sw ~net ~clock ~address ~port =
  match ways ~address ~port with
  | Error detail -> out_of_reach detail
  | Ok ways -> List.iter (open_way ~sw ~net ~clock) ways
;;
