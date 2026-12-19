type protocol = Tcp | Udp

(* str.lower() turns no non-ASCII character into t, c, p, u or d, so
   lowercasing ASCII decides the same match. *)
let protocol_of_string text =
  match String.lowercase_ascii (Signal_text.strip text) with "tcp" -> Some Tcp | "udp" -> Some Udp | _ -> None

let protocol_to_string = function Tcp -> "tcp" | Udp -> "udp"

module Peers = Map.Make (String)

(* A held peer: its knocks newest first, and when it was taken on, which
   breaks a tie between peers to forget as Python's dict order did. *)
type held = { newest : int * float; older : (int * float) list; order : int }

let knocks held = List.rev (held.newest :: held.older)
let last_at held = snd held.newest

type t = {
  first : int;
  rest : int list;
  window : float;
  max_peers : int;
  peers : held Peers.t;
  count : int;
  next_order : int;
}

type error = Sequence_length of int | Port_out_of_range of int | Bad_window of float | Bad_max_peers of int

let default_window = 10.0
let default_max_peers = 1024
let max_ports = 16
let max_port = 65535

let create ?(window = default_window) ?(max_peers = default_max_peers) ports =
  let length = List.length ports in
  match ports with
  | [] -> Error (Sequence_length length)
  | first :: rest ->
    if length > max_ports then Error (Sequence_length length)
    else (
      match List.find_opt (fun port -> port < 0 || port > max_port) ports with
      | Some port -> Error (Port_out_of_range port)
      | None ->
        if not (Float.is_finite window && window > 0.) then Error (Bad_window window)
        else if max_peers <= 0 then Error (Bad_max_peers max_peers)
        else Ok { first; rest; window; max_peers; peers = Peers.empty; count = 0; next_order = 0 })

let sequence tracker = tracker.first :: tracker.rest

let forget peer tracker =
  if Peers.mem peer tracker.peers then { tracker with peers = Peers.remove peer tracker.peers; count = tracker.count - 1 }
  else tracker

(* Room for one more peer: those quiet for longer than the window go
   first, then the one whose last knock is oldest, the first taken on of
   equals, as Python's min over the dict found it. *)
let make_room tracker ~now =
  let quiet = Peers.filter (fun _ held -> now -. last_at held > tracker.window) tracker.peers in
  let tracker = Peers.fold (fun peer _ tracker -> forget peer tracker) quiet tracker in
  if tracker.count < tracker.max_peers then tracker
  else
    match List.sort (fun (_, a) (_, b) -> Int.compare a.order b.order) (Peers.bindings tracker.peers) with
    | [] -> tracker
    | (peer, held) :: others ->
      let oldest, _ =
        List.fold_left
          (fun (oldest, at) (peer, held) -> if last_at held < at then (peer, last_at held) else (oldest, at))
          (peer, last_at held) others in
      forget oldest tracker

let rec take count = function
  | [] -> []
  | item :: rest -> if count <= 0 then [] else item :: take (count - 1) rest

let last count items =
  let length = List.length items in
  List.filteri (fun index _ -> index >= length - count) items

let ports_of knocks = List.map fst knocks

let record tracker ~peer ~port ~now =
  match tracker.rest with
  | [] -> (tracker, port = tracker.first)
  | _ :: _ -> (
    let sequence = sequence tracker in
    let length = List.length sequence in
    match Peers.find_opt peer tracker.peers with
    | None ->
      if port <> tracker.first then (tracker, false)
      else begin
        let tracker = if tracker.count >= tracker.max_peers then make_room tracker ~now else tracker in
        let held = { newest = (port, now); older = []; order = tracker.next_order } in
        ( { tracker with
            peers = Peers.add peer held tracker.peers;
            count = tracker.count + 1;
            next_order = tracker.next_order + 1 },
          false )
      end
    | Some held ->
      let recent = last length (List.filter (fun (_, at) -> now -. at <= tracker.window) (knocks held) @ [ (port, now) ]) in
      (* Equal ports mean equal length, Python's first test. Every knock
         kept is at most the window before now, so the span from the first
         to now is too: Python's span test always held. *)
      if List.equal Int.equal (ports_of recent) sequence then (forget peer tracker, true)
      else begin
        let rec keep size =
          if size < 1 then []
          else
            let suffix = last size recent in
            if List.equal Int.equal (ports_of suffix) (take size sequence) then suffix else keep (size - 1) in
        match List.rev (keep (min (List.length recent) (length - 1))) with
        | [] -> (forget peer tracker, false)
        | newest :: older -> ({ tracker with peers = Peers.add peer { held with newest; older } tracker.peers }, false)
      end)

let method_prefixes = [ "GET "; "POST "; "PUT "; "DELETE "; "HEAD "; "OPTIONS "; "PATCH "; "CONNECT "; "TRACE " ]
let host_prefix = "host:"

(* _looks_like_http_line on ISO-8859-1 text: no character there lowercases
   into ASCII, so lowercasing the bytes decides the same match. *)
let http_line line =
  List.exists (fun prefix -> String.starts_with ~prefix line) method_prefixes
  || String.starts_with ~prefix:host_prefix
       (String.lowercase_ascii (String.sub line 0 (min (String.length host_prefix) (String.length line))))

let tls_record = '\x16'
let tls_major = '\x03'
let http2_preface = "PRI * HTTP/2.0"

let looks_like_browser_probe data =
  let length = String.length data in
  if length = 0 then false
  else if length >= 2 && Char.equal data.[0] tls_record && Char.equal data.[1] tls_major then true
  else if String.starts_with ~prefix:http2_preface data then true
  else if http_line data then true
  else begin
    let rec first_kept index =
      if index < length && (Char.equal data.[index] '\r' || Char.equal data.[index] '\n') then first_kept (index + 1)
      else index in
    let start = first_kept 0 in
    start < length && http_line (String.sub data start (length - start))
  end

let signal protocol ~peer tracker =
  ( Signal_kind.Port_knock,
    [ ("protocol", `String (protocol_to_string protocol));
      ("peer", `String peer);
      ("sequence", `List (List.map (fun port -> `Int port) (sequence tracker))) ] )
