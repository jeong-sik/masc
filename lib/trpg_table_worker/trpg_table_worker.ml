module Manifest = Trpg_table_worker_manifest
module Tools = Trpg_table_worker_tools
module Input = Trpg_table_worker_input
module Reply = Trpg_table_worker_reply
module State = Trpg_table_worker_state
module Status = Trpg_table_worker_status
module Frames = Trpg_table_worker_frames
module Site = Trpg_table_worker_site
module Web = Trpg_table_worker_web

let ( let* ) = Result.bind

type options = {
  state : string;
  port : int;
  manifest : Manifest.t;
  tools : Mcp_protocol.Mcp_types.tool list;
  site : Site.t;
}

let usage = "usage: masc-addon-worker trpg-table --state-dir DIR --screen-port PORT"

let options_of_args arguments =
  let* state, port = match arguments with
    | [ "--state-dir"; state; "--screen-port"; port ] | [ "--screen-port"; port; "--state-dir"; state ]
      when state <> "" -> Ok (state, port)
    | _ -> Error usage in
  let* port = match int_of_string_opt port with
    | Some port when 0 <= port && port <= Status.most_port -> Ok port
    | Some _ | None -> Error ("--screen-port needs a port number\n" ^ usage) in
  let started result = Result.map_error (fun why -> "the TRPG table worker cannot start: " ^ why) result in
  let* manifest = started (Manifest.load ()) in
  let* tools = started (Tools.all manifest.package) in
  let* site = started (Site.load ()) in
  Ok { state; port; manifest; tools; site }

module Server = Lane_worker_server.Make (Mcp_protocol_eio.Stdio_transport)

(* Seconds before a port that could not be taken is tried again. A worker that
   replaced another takes the port once the one before lets it go. *)
let retry = 5.0

let hex bytes = String.concat "" (List.map (fun byte -> Printf.sprintf "%02x" (Char.code byte)) (List.of_seq (String.to_seq bytes)))

let random env count = Eio.Buf_read.take count (Eio.Buf_read.of_flow ~max_size:count (Eio.Stdenv.secure_random env))

(* 62 bits, all that an int holds. The table shows the scores and the dice that
   came from the seed, so a short one could be found by trying each. *)
let seed env () = match random env 8 with
  | bytes -> Ok (Int64.to_int (Int64.shift_right_logical (String.get_int64_be bytes 0) 2))
  | exception (End_of_file | Eio.Io _ | Unix.Unix_error _ as raised) ->
    Error ("the system gave no random number for the dice: " ^ Printexc.to_string raised)

let run options (env : Eio_unix.Stdenv.base) =
  let clock = Eio.Stdenv.clock env in
  let now () = Eio.Time.now clock in
  let status = ref (Status.Waiting options.port) and since = ref (now ()) in
  let set next = if next <> !status then begin status := next; since := now () end in
  let worker = State.create ~state:options.state options.manifest ~now
      ~seed:(seed env)
      ~screen:(fun () -> Status.row !status ~since:!since) in
  (* A new name each start: a page that followed the worker before this one
     starts over. *)
  let reader = hex (random env 8) in
  let frames = Frames.create (State.flow worker) ~reader in
  let serve_once () =
    Eio.Switch.run (fun sw ->
        let socket = Eio.Net.listen (Eio.Stdenv.net env) ~sw ~backlog:16 ~reuse_addr:true
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, options.port)) in
        let port = match Eio.Net.listening_addr socket with
          | `Tcp (_, port) -> port
          | `Unix _ -> options.port in
        set (Status.Serving port);
        Web.serve options.site frames ~clock ~port socket) in
  let rec screen () =
    (match serve_once () with
     | () -> ()
     | exception (Unix.Unix_error _ | Eio.Io _ as problem) ->
       if !status <> Status.Taken options.port then
         Printf.eprintf "trpg-table screen: port %d: %s\n%!" options.port (Printexc.to_string problem);
       set (Status.Taken options.port));
    Eio.Time.sleep clock retry;
    screen () in
  (* The port is taken before the first message is read, so the first
     observation names the address. After each answer the screen reads what the
     table gained. *)
  Eio.Fiber.first screen (fun () ->
      Server.run ~name:"masc-trpg-table" ~version:options.manifest.revision
        ~max_reply_bytes:options.manifest.max_reply_bytes ~tools:options.tools
        ~before_read:(fun () -> Frames.refresh frames)
        (fun ?id name arguments -> State.answer ?id worker name arguments)
        ~transport:(Mcp_protocol_eio.Stdio_transport.create ~stdin:(Eio.Stdenv.stdin env)
                      ~stdout:(Eio.Stdenv.stdout env) ~max_size:max_int ()))
