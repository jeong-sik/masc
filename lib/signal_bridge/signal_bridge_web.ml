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
      Result.map_error (fun (`Msg why) -> why) (Tls.Config.client ~authenticator ()) in
  { env; trust }

type answer = { status : int; headers : Http.Header.t; body : Eio.Flow.source_ty Eio.Resource.t }
type connection = [ Eio.Flow.two_way_ty | Eio.Resource.close_ty ] Eio.Resource.t

let connect_to t ~sw url ips : connection =
  let plain = Address.first ips (fun ip -> Eio.Net.connect ~sw (Eio.Stdenv.net t.env) (`Tcp (ip, url.port))) in
  if not url.secure then (plain :> connection)
  else match t.trust with
    | Error why -> failwith ("no certificate to trust: " ^ why)
    | Ok trust ->
      let ip = Result.to_option (Ipaddr.of_string url.host) in
      let host = match ip with
        | Some _ -> None
        | None -> Some (Domain_name.host_exn (Domain_name.of_string_exn url.host)) in
      (Tls_eio.client_of_flow trust ?host ?ip plain :> connection)

let call t ~sw url ips ?body ~headers meth =
  let client = Cohttp_eio.Client.make_generic (fun ~sw _ -> connect_to t ~sw url ips) in
  match Cohttp_eio.Client.call_result client ~sw ~headers:(Http.Header.of_list headers) ?body meth url.uri with
  | Ok (response, body) ->
    { status = Http.Status.to_int (Http.Response.status response); headers = Http.Response.headers response;
      body = (body :> Eio.Flow.source_ty Eio.Resource.t) }
  | Error Cohttp_eio.Client.Connection_closed -> failwith "the server closed the connection"
  | Error (Cohttp_eio.Client.Invalid_response why) -> failwith why

let addresses t url =
  Trouble.or_fail (Address.stands_for ~net:(Eio.Stdenv.net t.env) { host = url.host; port = url.port })

let connect t ~sw url = connect_to t ~sw url (addresses t url)

let post t url ~headers body =
  Eio.Switch.run (fun sw ->
      (call t ~sw url (addresses t url) ~body:(Cohttp_eio.Body.of_string body) ~headers `POST).status)

(* What the law compares, of the addresses that the request goes to. *)
let place url ips =
  { Laws.origin_of = { secure = url.secure; host = url.host; port = url.port };
    public = List.for_all (fun ip -> Option.is_none (Egress_proxy_net.sockaddr_refusal (`Tcp (ip, url.port)))) ips }

let most_hops = 5

type 'a next = Done of 'a | Goes_to of string

let get t first ~headers ~own answered =
  let rec go url ips (request : string Laws.request) =
    let headers = if request.carries then headers @ own else headers in
    let next = Eio.Switch.run (fun sw ->
        let answer = call t ~sw url ips ~headers `GET in
        match answer.status, Http.Header.get_multi answer.headers "location" with
        | (301 | 302 | 303 | 307 | 308), [ place ] -> Goes_to place
        | (301 | 302 | 303 | 307 | 308), _ -> failwith "a redirect names one Location"
        | _, _ -> Done (answered answer)) in
    match next with
    | Done said -> said
    | Goes_to location ->
      let next = Trouble.or_fail (of_uri (Uri.with_fragment (Uri.resolve "" url.uri (Uri.of_string location)) None)) in
      let ips = addresses t next in
      (match Laws.follow String.equal request (place next ips) with
       | Laws.Follow later -> go next ips later
       | Laws.Refuse Laws.Too_many_hops -> failwith "too many redirects"
       | Laws.Refuse Laws.Leaves_https -> failwith "a redirect leaves https"
       | Laws.Refuse Laws.Reaches_inside -> failwith "a redirect from the internet leads to a private address") in
  let ips = addresses t first in
  go first ips { Laws.at_place = place first ips; carries = true; hops = most_hops }
