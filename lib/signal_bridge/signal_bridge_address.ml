module Text = Signal_triggers.Text

type t = { host : string; port : int }

let unbracketed host =
  let last = String.length host - 1 in
  if last > 0 && host.[0] = '[' && host.[last] = ']' then String.sub host 1 (last - 1) else host

let of_string text =
  match String.rindex_opt text ':' with
  | None -> Error (Printf.sprintf "%S is not HOST:PORT" text)
  | Some colon ->
    let host = unbracketed (Text.strip (String.sub text 0 colon)) in
    let port = Text.strip (String.sub text (colon + 1) (String.length text - colon - 1)) in
    (match Text.ascii_number port with
     | `Number port when port <= 65535 -> Ok { host = (if String.equal host "" then "127.0.0.1" else host); port }
     | `Number _ | `Not_digits | `Too_long -> Error (Printf.sprintf "%S has no port from 0 to 65535" text))

let written host port =
  if String.contains host ':' then Printf.sprintf "[%s]:%d" host port else Printf.sprintf "%s:%d" host port

let to_string { host; port } = written host port

type reach = This_computer | Any_address
type ip = Eio.Net.Ipaddr.v4v6

(* ::ffff:0:0/96, an IPv4 address written as IPv6. *)
let mapped = String.make 10 '\000' ^ "\255\255"

let is_loopback (ip : ip) =
  Eio.Net.Ipaddr.fold ip
    ~v4:(fun ip -> (ip : [ `V4 ] Eio.Net.Ipaddr.t :> string).[0] = '\127')
    ~v6:(fun ip ->
        let bytes = (ip : [ `V6 ] Eio.Net.Ipaddr.t :> string) in
        String.equal bytes (Eio.Net.Ipaddr.V6.loopback : [ `V6 ] Eio.Net.Ipaddr.t :> string)
        || (String.starts_with ~prefix:mapped bytes && bytes.[12] = '\127'))

let nowhere_v4 = String.make 4 '\000'

(* A connection to the unspecified address goes to this computer. *)
let is_this_computer (ip : ip) =
  is_loopback ip
  || Eio.Net.Ipaddr.fold ip
       ~v4:(fun ip -> String.equal (ip : [ `V4 ] Eio.Net.Ipaddr.t :> string) nowhere_v4)
       ~v6:(fun ip ->
           let bytes = (ip : [ `V6 ] Eio.Net.Ipaddr.t :> string) in
           String.equal bytes (Eio.Net.Ipaddr.V6.any : [ `V6 ] Eio.Net.Ipaddr.t :> string)
           || String.equal bytes (mapped ^ nowhere_v4))

let is_v4 (ip : ip) = Eio.Net.Ipaddr.fold ip ~v4:(fun _ -> true) ~v6:(fun _ -> false)

let stands_for ~net { host; port } =
  match Eio.Net.getaddrinfo_stream ~service:(string_of_int port) net host with
  | exception (Eio.Io _ | Unix.Unix_error _ as problem) ->
    Error (Printf.sprintf "%s: %s" host (Printexc.to_string problem))
  | addresses ->
    let v4, v6 = List.partition is_v4 (List.filter_map (function
        | `Tcp (ip, _) -> Some ip
        | `Unix _ -> None) addresses) in
    (match v4 @ v6 with
     | [] -> Error (Printf.sprintf "%s stands for no address" host)
     | ips -> Ok ips)

let to_bind ~net reach address =
  match reach, stands_for ~net address with
  | (This_computer | Any_address), (Error _ as problem) -> problem
  | Any_address, Ok ips -> Ok ips
  | This_computer, Ok ips ->
    (match List.filter is_loopback ips with
     | [] -> Error (Printf.sprintf "%s is reached from other computers, which this route does not allow" address.host)
     | ips -> Ok ips)

let rec first ips attempt = match ips with
  | [] -> invalid_arg "Signal_bridge.Address.first: no address"
  | [ ip ] -> attempt ip
  | ip :: rest -> (try attempt ip with Eio.Io _ | Unix.Unix_error _ -> first rest attempt)

let ip_to_string (ip : ip) = Format.asprintf "%a" Eio.Net.Ipaddr.pp ip
let peer (ip, port) = written (ip_to_string ip) port
