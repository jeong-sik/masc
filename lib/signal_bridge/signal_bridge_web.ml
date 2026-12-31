module Address = Signal_bridge_address
module Laws = Signal_follow_laws
module Text = Signal_triggers.Text
module Trouble = Signal_bridge_trouble

type url = { uri : Uri.t; secure : bool; host : string; port : int }

let of_uri uri =
  let host = Option.map (fun host -> String.lowercase_ascii (Address.unbracketed host)) (Uri.host uri) in
  match Option.map String.lowercase_ascii (Uri.scheme uri), host with
  | Some ("http" | "https" as scheme), Some host when not (String.equal host "") ->
    let secure = String.equal scheme "https" in
    let port = Option.value (Uri.port uri) ~default:(if secure then 443 else 80) in
    if Option.is_some (Uri.userinfo uri) then Error "a URL must not hold a user name or a password"
    else if Option.is_some (Uri.fragment uri) then Error "a URL must not hold a fragment"
    else if port < 1 || port > 65535 then Error "the port of a URL is from 1 to 65535"
    else Ok { uri; secure; host; port }
  | _, _ -> Error "a URL starts with http:// or https:// and names a host"

let url text =
  let text = Text.strip text in
  if String.exists (fun letter -> letter <= ' ' || letter = '\127') text
  then Error "a URL must not hold a space or a control character"
  else of_uri (Uri.of_string text)

let shown url = Uri.to_string (Uri.with_query url.uri [])

type t = { env : Eio_unix.Stdenv.base; trust : (Tls.Config.client, string) result }

let create env =
  Crypto_rng.ensure_default ();
  let trust = match Ca_certs.authenticator () with
    | Error (`Msg why) -> Error why
    | Ok authenticator ->
      Result.map_error (fun (`Msg why) -> why)
        (Tls.Config.client ~authenticator ~ciphers:Tls_ciphers.preferred ()) in
  { env; trust }

type connection = [ Eio.Flow.two_way_ty | Eio.Resource.close_ty ] Eio.Resource.t

(* What cohttp reads from. It takes the end of the connection for the end of any
   body and waits for the end of any line, so both are looked at here. *)
module Metered = struct
  type t = { flow : connection; mutable ahead : int; mutable ended : bool }

  (* Bytes that may come before the next piece of a body. *)
  let most_ahead = 131_072
  let read_methods = []

  let single_read t space = match Eio.Flow.single_read t.flow space with
    | length ->
      t.ahead <- t.ahead + length;
      if t.ahead > most_ahead then failwith "the server sent a header without an end";
      length
    | exception End_of_file -> t.ended <- true; raise End_of_file

  let single_write t bytes = Eio.Flow.single_write t.flow bytes
  let copy t ~src = Eio.Flow.copy src t.flow
  let shutdown t what = Eio.Flow.shutdown t.flow what
  let close t = Eio.Resource.close t.flow
end

let metered : (Metered.t, [ Eio.Flow.two_way_ty | Eio.Resource.close_ty ]) Eio.Resource.handler =
  Eio.Resource.handler
    (Eio.Resource.H (Eio.Resource.Close, Metered.close)
     :: Eio.Resource.bindings (Eio.Flow.Pi.two_way (module Metered)))

module Whole = struct
  type t = { body : Eio.Flow.source_ty Eio.Resource.t; from : Metered.t; says_its_end : bool }

  let read_methods = []

  let single_read t space = match Eio.Flow.single_read t.body space with
    | length -> t.from.Metered.ahead <- 0; length
    | exception End_of_file when t.says_its_end && t.from.Metered.ended ->
      failwith "the server closed the connection in the middle of its answer"
end

let whole = Eio.Flow.Pi.source (module Whole)

(* cohttp writes an IPv6 address without its brackets. *)
let host_header url =
  let host = if String.contains url.host ':' then "[" ^ url.host ^ "]" else url.host in
  match Uri.port url.uri with
  | None -> host
  | Some port -> Printf.sprintf "%s:%d" host port

type answer = { status : int; headers : Http.Header.t; body : Eio.Flow.source_ty Eio.Resource.t }

let secured t ~host (plain : connection) : connection = match t.trust with
  | Error why -> failwith ("no certificate to trust: " ^ why)
  | Ok trust ->
    let ip = Result.to_option (Ipaddr.of_string host) in
    let host = match ip with
      | Some _ -> None
      | None -> Some (Domain_name.host_exn (Domain_name.of_string_exn host)) in
    (Tls_eio.client_of_flow trust ?host ?ip plain :> connection)

(* Also which of the addresses it reached. *)
let connect_to t ~sw url ips : Address.ip * connection =
  let ip, plain =
    Address.first ips (fun ip -> ip, Eio.Net.connect ~sw (Eio.Stdenv.net t.env) (`Tcp (ip, url.port))) in
  let plain = (plain :> connection) in
  ip, if url.secure then secured t ~host:url.host plain else plain

let call t ~sw url ips ?body ~headers meth =
  let ip, flow = connect_to t ~sw url ips in
  let from = { Metered.flow; ahead = 0; ended = false } in
  let client = Cohttp_eio.Client.make_generic (fun ~sw:_ _ : connection -> Eio.Resource.T (from, metered)) in
  let headers = Http.Header.of_list (("Host", host_header url) :: headers) in
  match Cohttp_eio.Client.call_result client ~sw ~headers ?body meth url.uri with
  | Ok (response, body) ->
    let headers = Http.Response.headers response in
    let says_its_end = match Http.Header.get_transfer_encoding headers with
      | Http.Transfer.Chunked | Http.Transfer.Fixed _ -> true
      | Http.Transfer.Unknown -> false in
    let body = { Whole.body = (body :> Eio.Flow.source_ty Eio.Resource.t); from; says_its_end } in
    ip, { status = Http.Status.to_int (Http.Response.status response); headers; body = Eio.Resource.T (body, whole) }
  | Error Cohttp_eio.Client.Connection_closed -> failwith "the server closed the connection"
  | Error (Cohttp_eio.Client.Invalid_response why) -> failwith (Printf.sprintf "the answer is not HTTP: %S" why)

let addresses t url =
  Trouble.or_fail (Address.stands_for ~net:(Eio.Stdenv.net t.env) { host = url.host; port = url.port })

let connect t ~sw url = snd (connect_to t ~sw url (addresses t url))

let post t url ~headers body =
  Eio.Switch.run (fun sw ->
      let _, answer = call t ~sw url (addresses t url) ~body:(Cohttp_eio.Body.of_string body) ~headers `POST in
      answer.status)

(* An address of this computer in a private range is as near as any other of its
   addresses, so whose it is comes before its range. *)
let reach ~own ip =
  if Address.is_this_computer ip then Laws.This_computer
  else match (own () : (Own_addresses.t list, unit) result) with
    | Error () -> failwith (Public_address.refusal_to_string Own_addresses_unread)
    | Ok own ->
      let ip = Public_address.of_eio ip in
      if Public_address.is_own own ip then Laws.This_computer
      else match Public_address.refusal_given ~own:(fun () -> Ok own) ip with
        | None -> Laws.Everyone
        | Some _ -> Laws.Inside

let place ~own url ips =
  let nearest = List.fold_left (fun nearest ip ->
      let reach = reach ~own ip in
      if Laws.nearer reach nearest then reach else nearest) Laws.Everyone ips in
  { Laws.origin_of = { secure = url.secure; host = url.host; port = url.port }; reached_by = nearest }

(* A name may stand for a nearer address beside the ones that a redirect may lead
   to. The request goes to the others. With none left the law refuses. *)
let no_nearer ~own reached ips =
  match List.filter (fun ip -> not (Laws.nearer (reach ~own ip) reached)) ips with
  | [] -> ips
  | allowed -> allowed

let most_hops = 5

type 'a next = Done of 'a | Goes_to of { location : string; from : Address.ip }

(* The addresses of this computer for one step of a request: read when the first
   address needs them, and the same for every address compared in that step. *)
let own_addresses_once () =
  let read = lazy (Public_address.own_addresses ()) in
  fun () -> Lazy.force read

let get t first ~headers ~own answered =
  let rec go url ips (request : string Laws.request) =
    let headers = if request.carries then headers @ own else headers in
    let next = Eio.Switch.run (fun sw ->
        let from, answer = call t ~sw url ips ~headers `GET in
        match answer.status, Http.Header.get_multi answer.headers "location" with
        | (301 | 302 | 303 | 307 | 308), [ location ] -> Goes_to { location; from }
        | (301 | 302 | 303 | 307 | 308), _ -> failwith "a redirect names one Location"
        | _, _ -> Done (answered answer)) in
    match next with
    | Done said -> said
    | Goes_to { location; from } ->
      let here = own_addresses_once () in
      let reached = reach ~own:here from in
      let next = Trouble.or_fail (of_uri (Uri.with_fragment (Uri.resolve "" url.uri (Uri.of_string location)) None)) in
      let ips = no_nearer ~own:here reached (addresses t next) in
      (match Laws.follow String.equal (Laws.arrive request reached) (place ~own:here next ips) with
       | Laws.Follow later -> go next ips later
       | Laws.Refuse Laws.Too_many_hops -> failwith "too many redirects"
       | Laws.Refuse Laws.Leaves_https -> failwith "a redirect leaves https"
       | Laws.Refuse Laws.Comes_nearer -> failwith "a redirect leads to an address nearer to this computer") in
  let ips = addresses t first in
  go first ips { Laws.at_place = place ~own:(own_addresses_once ()) first ips; carries = true; hops = most_hops }
