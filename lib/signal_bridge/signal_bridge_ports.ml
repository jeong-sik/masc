module Address = Signal_bridge_address
module Delivery = Signal_bridge_delivery
module Kind = Signal_triggers.Kind
module Knock = Signal_triggers.Knock
module Lines = Signal_bridge_lines
module Trouble = Signal_bridge_trouble

let net t = Eio.Stdenv.net (Delivery.env t)
let clock t = Eio.Stdenv.clock (Delivery.env t)
let ips t reach address = Trouble.or_fail (Address.to_bind ~net:(net t) reach address)

(* -- Datagrams. -- *)

let datagrams t reach (address : Address.t) ~longest read =
  Eio.Switch.run (fun sw ->
      let socket = Address.first (ips t reach address) (fun ip ->
          Eio.Net.datagram_socket ~sw (net t) (`Udp (ip, address.port))) in
      let space = Cstruct.create longest in
      let rec next () =
        (match Eio.Net.recv socket space with
         | `Udp from, length ->
           (match read ~peer:(Address.peer from) (Cstruct.to_string space ~len:length) with
            | Some signal -> if Delivery.admit t then Delivery.tell t signal
            | None -> ())
         | `Unix _, _ -> ());
        next () in
      next ())

(* -- Clients. -- *)

let backlog = 16

let listen t ~sw reach (address : Address.t) =
  Address.first (ips t reach address) (fun ip ->
      Eio.Net.listen ~reuse_addr:true ~backlog ~sw (net t) (`Tcp (ip, address.port)))

type room = { most : int; mutable here : int }

let room most = { most; here = 0 }

(* Seconds, when this computer has no file left for one more connection. *)
let rest = 1.

let clients t ~sw room socket handle =
  let trouble = Delivery.troubles t in
  let client flow peer =
    if room.here < room.most then begin
      room.here <- room.here + 1;
      Fun.protect ~finally:(fun () -> room.here <- room.here - 1) (fun () -> handle flow peer)
    end in
  let failed problem = Delivery.say t "a connection failed: %s" (Trouble.said problem) in
  let rec next () =
    (match Eio.Net.accept_fork ~sw socket ~on_error:failed client with
     | () -> trouble None
     | exception (Eio.Io _ as problem) ->
       trouble (Some ("no connection gets in: " ^ Trouble.said problem));
       Eio.Time.sleep (clock t) rest);
    next () in
  next ()

let peer = function
  | `Tcp from -> Address.peer from
  | `Unix path -> path

(* -- Lines. -- *)

let most_clients = 32
let most_lines = 64
let longest_line = 65_536
let silence = 2.
let longest_visit = 60_000_000_000 (* nanoseconds *)
let probe_bytes = 64

let is_browser text = Knock.looks_like_browser_probe (String.sub text 0 (min probe_bytes (String.length text)))

let line_client t kind ~from ~browsers flow =
  let lines = Lines.create longest_line in
  let told = ref 0 in
  let until = Delivery.now t + longest_visit in
  (* Whether to go on with the next line. *)
  let tell (line : Lines.line) =
    let text = Lines.clean line.text in
    if line.cut then false
    else if String.equal text "" then true
    else if !told = most_lines || (browsers && !told = 0 && is_browser text) then false
    else begin
      incr told;
      if Delivery.admit t then Delivery.tell t (kind, from :: Lines.said text);
      true
    end in
  if Lines.read (clock t) flow ~within:silence (fun bytes ->
      Delivery.now t < until && List.for_all tell (Lines.feed lines bytes)) then
    match Lines.last lines with
    | None -> ()
    | Some line -> let (_ : bool) = tell line in ()

let tcp t reach address =
  Eio.Switch.run (fun sw ->
      clients t ~sw (room most_clients) (listen t ~sw reach address) (fun flow from ->
          line_client t Kind.Tcp ~from:("peer", `String (peer from)) ~browsers:true flow))

(* -- A socket of this user. -- *)

let clear_place t path = match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
  | found ->
    if not (found.Unix.st_kind = Unix.S_SOCK && found.Unix.st_uid = Unix.geteuid ())
    then failwith (path ^ " is in the way of the socket")
    else match Eio.Switch.run (fun sw -> ignore (Eio.Net.connect ~sw (net t) (`Unix path))) with
      | () -> failwith ("another program listens on " ^ path)
      | exception Eio.Io (Eio.Net.E (Eio.Net.Connection_failure (Eio.Net.Refused _)), _) -> Unix.unlink path

let others_cannot = 0o177

(* The socket is made with the mode that it keeps. Nothing else runs meanwhile:
   the call does not wait. *)
let listen_for_me t ~sw path =
  let before = Unix.umask others_cannot in
  Fun.protect ~finally:(fun () -> let (_ : int) = Unix.umask before in ()) (fun () ->
      Eio.Net.listen ~reuse_addr:false ~backlog ~sw (net t) (`Unix path))

let unix_socket t path =
  Eio.Path.(mkdirs ~exists_ok:true ~perm:0o700 (Eio.Stdenv.fs (Delivery.env t) / Filename.dirname path));
  clear_place t path;
  Eio.Switch.run (fun sw ->
      clients t ~sw (room most_clients) (listen_for_me t ~sw path) (fun flow _ ->
          line_client t Kind.Unix_socket ~from:("socket", `String path) ~browsers:false flow))

(* -- Knocks. -- *)

let most_knocking = 64
let looks_for = 0.15

(* What the client says first, until it is enough to tell a browser. *)
let first_bytes t flow =
  let kept = Buffer.create probe_bytes in
  let (_ : bool) = Eio.Fiber.first
      (fun () -> Lines.read (clock t) flow ~within:looks_for (fun bytes ->
           Buffer.add_string kept bytes;
           Buffer.length kept < probe_bytes && not (is_browser (Buffer.contents kept))))
      (fun () -> Eio.Time.sleep (clock t) looks_for; true) in
  Buffer.contents kept

let knocks t reach ~host tracker =
  let tracker = ref tracker in
  let knock ip port =
    let peer = Address.ip_to_string ip in
    let next, finished = Knock.record !tracker ~peer ~port ~now:(Delivery.now t) in
    tracker := next;
    if finished && Delivery.admit t then Delivery.tell t (Knock.signal Knock.Tcp ~peer next) in
  let ports = List.sort_uniq Int.compare (Knock.sequence !tracker) in
  Eio.Switch.run (fun sw ->
      let sockets = Address.first (ips t reach { host; port = 0 }) (fun ip ->
          List.map (fun port -> port, Eio.Net.listen ~reuse_addr:true ~backlog ~sw (net t) (`Tcp (ip, port))) ports) in
      let room = room most_knocking in
      Eio.Fiber.all (List.map (fun (port, socket) () ->
          clients t ~sw room socket (fun flow from -> match from with
              | `Tcp (ip, _) -> if not (is_browser (first_bytes t flow)) then knock ip port
              | `Unix _ -> ())) sockets))
