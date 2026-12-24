type protocol = Tcp | Udp

(* str.lower() turns no non-ASCII character into t, c, p, u or d, so
   lowercasing ASCII decides the same match. *)
let protocol_of_string text =
  match String.lowercase_ascii (Signal_text.strip text) with "tcp" -> Some Tcp | "udp" -> Some Udp | _ -> None

let protocol_to_string = function Tcp -> "tcp" | Udp -> "udp"

type t = {
  sequence : int list;
  window : int;
  max_peers : int;
  held : string Signal_knock_laws.held;
}

type error = Sequence_length of int | Port_out_of_range of int | Bad_window of float | Bad_max_peers of int

let default_window = 10.0
let default_max_peers = 1024
let max_ports = 16
let max_port = 65535
let ns_per_second = 1e9

(* Some 30 years: a time and a window added up fit in an int. *)
let max_window = 1e9

let create ?(window = default_window) ?(max_peers = default_max_peers) sequence =
  let length = List.length sequence in
  if length < 1 || length > max_ports then Error (Sequence_length length)
  else
    match List.find_opt (fun port -> port < 0 || port > max_port) sequence with
    | Some port -> Error (Port_out_of_range port)
    | None ->
      if not (window > 0. && window <= max_window) then Error (Bad_window window)
      else if max_peers <= 0 then Error (Bad_max_peers max_peers)
      else Ok { sequence; window = Float.to_int (window *. ns_per_second); max_peers; held = [] }

let sequence tracker = tracker.sequence

let record tracker ~peer ~port ~now =
  let rings, held =
    Signal_knock_laws.knocked String.equal tracker.sequence tracker.window tracker.max_peers tracker.held peer port now
  in
  ({ tracker with held }, rings)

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
