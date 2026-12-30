type scheme = Http_origin.scheme =
  | Http
  | Https

type trust_class =
  | Configured_bind
  | Explicit_trusted_host
  | Webhook_tunnel_host
  | Office_editor_host

let names_this_server = function
  | Configured_bind | Explicit_trusted_host -> true
  | Webhook_tunnel_host | Office_editor_host -> false
;;

type listener_scope =
  | Loopback_listener
  | Network_listener

let listener_scope_of_host host =
  if Host_address.is_loopback_host host
  then Loopback_listener
  else Network_listener
;;

type host_port = Http_origin.host_port =
  { host : string
  ; port : int option
  }

type authority =
  { host : string
  ; port : int option
  ; scheme : scheme
  ; trust_class : trust_class
  ; listener_scope : listener_scope
  }

type trusted_identity =
  { authority : host_port
  ; scheme : scheme
  }

type trust_policy =
  { configured_bind : trusted_identity
  ; configured_tls : trusted_identity option
  ; explicit_trusted_host : trusted_identity option
  ; listener_scope : listener_scope
  }

type trust_policy_error =
  | Malformed_bind_authority
  | Malformed_tls_authority

type classification =
  | Missing
  | Single of authority
  | Multiple
  | Malformed
  | Untrusted

type h2_classification =
  | H2_authority of classification
  | Unsupported_asterisk_form_options

exception Unbound_request_authority

type serialized_origin = Http_origin.t

let scheme_to_string = Http_origin.scheme_to_string

let trust_policy_error_to_string = function
  | Malformed_bind_authority -> "configured HTTP bind authority is malformed"
  | Malformed_tls_authority -> "configured HTTPS listener authority is malformed"
;;

let rendered_host host =
  Host_address.(url_host_to_string (url_host_of_string host))
;;

let host_port_of_parts ~host ~port =
  let suffix = Option.fold ~none:"" ~some:(Printf.sprintf ":%d") port in
  Http_origin.parse_strict_host_port (rendered_host host ^ suffix)
;;

let default_port_for_scheme = function
  | Http -> Some 80
  | Https -> Some 443
;;

let effective_port_value ~scheme port =
  match port with
  | Some _ as explicit -> explicit
  | None -> default_port_for_scheme scheme
;;

let effective_port ~scheme (authority : authority) =
  effective_port_value ~scheme authority.port
;;

let effective_host_port ~scheme (authority : host_port) =
  effective_port_value ~scheme authority.port
;;

let host_port_equivalent_for_scheme ~scheme (left : host_port)
    (right : host_port) =
  String.equal left.host right.host
  && Option.equal Int.equal
       (effective_host_port ~scheme left)
       (effective_host_port ~scheme right)
;;

let trusted_host_port_matches ~scheme (trusted : host_port)
    (candidate : host_port) =
  Option.equal Int.equal
    (effective_host_port ~scheme trusted)
    (effective_host_port ~scheme candidate)
  && (String.equal trusted.host candidate.host
      || (Host_address.is_loopback_host trusted.host
          && Host_address.is_loopback_host candidate.host))
;;

(* One of the listeners' own identities: the cleartext bind or the TLS
   listener. The effective port follows the identity's scheme. *)
let configured_identity_matches (configured : trusted_identity) request_authority =
  let same_port =
    Option.equal Int.equal
      (effective_host_port ~scheme:configured.scheme configured.authority)
      (effective_host_port ~scheme:configured.scheme request_authority)
  in
  not (Host_address.is_unspecified_host configured.authority.host)
  && same_port
  && (String.equal configured.authority.host request_authority.host
      || (Host_address.is_loopback_host configured.authority.host
          && Host_address.is_loopback_host request_authority.host))
;;

let identity_of_base_url
      { Public_base_url.origin = { Http_origin.authority; scheme }; text = _ }
  : trusted_identity
  =
  { authority; scheme }
;;

let make_trust_policy ~bind_host ~bind_port ~https_port ~explicit_base_url :
    (trust_policy, trust_policy_error) result =
  (* A wildcard is a socket bind address, never a wire authority. Keep the
     listener's local identity reachable when a distinct public base URL is
     also configured by folding it through the shared advertised-host rule.
     The TLS listener shares the host and has its own port. *)
  let listener_scope = listener_scope_of_host bind_host in
  let configured_host = Host_address.normalize_advertised_host bind_host in
  let configured_identity ~scheme ~port ~error =
    match host_port_of_parts ~host:configured_host ~port:(Some port) with
    | None -> Error error
    | Some authority -> Ok ({ authority; scheme } : trusted_identity)
  in
  match configured_identity ~scheme:Http ~port:bind_port ~error:Malformed_bind_authority with
  | Error _ as error -> error
  | Ok configured_bind ->
    (match
       match https_port with
       | None -> Ok None
       | Some port ->
         Result.map
           Option.some
           (configured_identity ~scheme:Https ~port ~error:Malformed_tls_authority)
     with
     | Error _ as error -> error
     | Ok configured_tls ->
       Ok
         { configured_bind
         ; configured_tls
         ; explicit_trusted_host = Option.map identity_of_base_url explicit_base_url
         ; listener_scope
         })
;;

let projection_context (trust_policy : trust_policy) : authority =
  let identity, trust_class =
    match trust_policy.explicit_trusted_host with
    | Some identity -> identity, Explicit_trusted_host
    | None -> trust_policy.configured_bind, Configured_bind
  in
  { host = identity.authority.host
  ; port = identity.authority.port
  ; scheme = identity.scheme
  ; trust_class
  ; listener_scope = trust_policy.listener_scope
  }
;;

(* The listener identity of [scheme]: the cleartext bind for [Http], the TLS
   listener for [Https] when one is configured. *)
let configured_identity_admission
    ~(trust_policy : trust_policy)
    ~(scheme : scheme)
    (parsed : host_port) : authority option =
  let identity =
    match scheme with
    | Http -> Some trust_policy.configured_bind
    | Https -> trust_policy.configured_tls
  in
  match identity with
  | Some configured when configured_identity_matches configured parsed ->
    Some
      { host = parsed.host
      ; port = parsed.port
      ; scheme
      ; trust_class = Configured_bind
      ; listener_scope = trust_policy.listener_scope
      }
  | Some _ | None -> None
;;

let admit_authority
    ~(trust_policy : trust_policy)
    ~(wire_scheme : scheme)
    (parsed : host_port) : authority option =
  let explicit_match () =
    match trust_policy.explicit_trusted_host with
    | Some trusted
      when trusted.scheme = wire_scheme
           && trusted_host_port_matches
                ~scheme:wire_scheme
                trusted.authority
                parsed ->
      Some
        { host = parsed.host
        ; port = parsed.port
        ; scheme = wire_scheme
        ; trust_class = Explicit_trusted_host
        ; listener_scope = trust_policy.listener_scope
        }
    | Some _ | None -> None
  in
  match configured_identity_admission ~trust_policy ~scheme:wire_scheme parsed with
  | Some _ as admitted -> admitted
  | None -> explicit_match ()
;;

let webhook_tunnel_origin : serialized_origin option Atomic.t = Atomic.make None

let is_dns_label label =
  let len = String.length label in
  len >= 1
  && len <= 63
  && label.[0] <> '-'
  && label.[len - 1] <> '-'
  && String.for_all
       (function
         | 'a' .. 'z' | '0' .. '9' | '-' -> true
         | _ -> false)
       label
;;

let is_all_digits s =
  String.length s > 0
  && String.for_all
       (function
         | '0' .. '9' -> true
         | _ -> false)
       s
;;

let is_public_dns_host host =
  let lower = String.lowercase_ascii host in
  not (Host_address.is_loopback_host lower)
  && not (Host_address.is_unspecified_host lower)
  &&
  match Ipaddr.of_string lower with
  | Ok _ -> false
  | Error _ ->
    let labels = String.split_on_char '.' lower in
    (match List.rev labels with
     | last :: _ :: _ ->
       not (String.equal last "localhost")
       && not (is_all_digits last)
       && List.for_all is_dns_label labels
     | [] | [ _ ] -> false)
;;

let set_webhook_tunnel_origin raw =
  match Http_origin.parse raw with
  | Ok ({ Http_origin.scheme = Http_origin.Https; authority } as origin)
    when authority.port <> Some 0 && is_public_dns_host authority.host ->
    Atomic.set webhook_tunnel_origin (Some origin);
    Ok origin
  | Ok { Http_origin.scheme = Http_origin.Https | Http_origin.Http; _ }
  | Error `Malformed -> Error `Malformed
;;

let current_webhook_tunnel_origin () = Atomic.get webhook_tunnel_origin
let clear_webhook_tunnel_origin () = Atomic.set webhook_tunnel_origin None

let webhook_tunnel_admission ~(trust_policy : trust_policy) (parsed : host_port) :
    authority option =
  match Atomic.get webhook_tunnel_origin with
  | Some origin
    when origin.scheme = Https
         && String.equal origin.authority.host parsed.host
         && Option.equal Int.equal
              (effective_host_port ~scheme:Https origin.authority)
              (effective_host_port ~scheme:Https parsed) ->
    Some
      { host = parsed.host
      ; port = parsed.port
      ; scheme = Https
      ; trust_class = Webhook_tunnel_host
      ; listener_scope = trust_policy.listener_scope
      }
  | Some _ | None -> None
;;

(* The settings are read at each request no other identity admits, so a saved
   address holds at the next one. One that does not read admits nothing. *)
let office_editor_admission ~(trust_policy : trust_policy) (parsed : host_port) :
    authority option =
  let module Setting = Office_editor_setting in
  match Setting.address Setting.Editor, Setting.address Setting.Masc_for_the_editor with
  | Ok (Some (_ : Public_base_url.t)), Ok (Some { Public_base_url.origin; text = _ })
    when host_port_equivalent_for_scheme ~scheme:origin.scheme origin.authority parsed ->
    Some
      { host = parsed.host
      ; port = parsed.port
      ; scheme = origin.scheme
      ; trust_class = Office_editor_host
      ; listener_scope = trust_policy.listener_scope
      }
  | (Ok (Some _ | None) | Error _), (Ok (Some _ | None) | Error _) -> None
;;

let admit_http1_authority
    ~(trust_policy : trust_policy)
    (parsed : host_port) : authority option =
  match trust_policy.explicit_trusted_host with
  | Some trusted
    when trusted.scheme = Https
         && trusted_host_port_matches
              ~scheme:Https
              trusted.authority
              parsed ->
    Some
      { host = parsed.host
      ; port = parsed.port
      ; scheme = Https
      ; trust_class = Explicit_trusted_host
      ; listener_scope = trust_policy.listener_scope
      }
  | Some _ | None ->
    (match admit_authority ~trust_policy ~wire_scheme:Http parsed with
     | Some _ as admitted -> admitted
     | None ->
       (* HTTP/1.1 carries no wire scheme: a Host naming the TLS listener is
          that listener's identity, as on HTTP/2 with [:scheme https]. The
          cleartext bind was tried first so a Host naming it stays Http. An
          explicit trusted host was already matched above for either scheme.
          Only if none of the server's configured identities matched do we
          check the hosts admitted for one purpose: an active webhook HTTPS
          tunnel, and the address the Excel editor's server calls. That server
          speaks HTTP/1.1, so HTTP/2 admits no such host. *)
       (match configured_identity_admission ~trust_policy ~scheme:Https parsed with
        | Some _ as admitted -> admitted
        | None ->
          (match webhook_tunnel_admission ~trust_policy parsed with
           | Some _ as admitted -> admitted
           | None -> office_editor_admission ~trust_policy parsed)))
;;

let classify_http1_request ~(trust_policy : trust_policy) request =
  match Httpun.Headers.get_multi request.Httpun.Request.headers "host" with
  | [] -> Missing
  | [ raw ] ->
    (match Http_origin.parse_host_port raw with
     | None -> Malformed
     | Some parsed ->
       Option.fold
         ~none:Untrusted
         ~some:(fun admitted -> Single admitted)
         (admit_http1_authority ~trust_policy parsed))
  | _ -> Multiple
;;

let classify_h2_request ~(trust_policy : trust_policy) request =
  let authorities = H2.Headers.get_multi request.H2.Request.headers ":authority" in
  let hosts = H2.Headers.get_multi request.H2.Request.headers "host" in
  match Http_origin.scheme_of_string request.H2.Request.scheme, authorities with
  | None, _ -> H2_authority Malformed
  | Some _, []
    when request.H2.Request.meth = `OPTIONS
         && String.equal request.H2.Request.target "*" ->
    (match hosts with
     | [] -> Unsupported_asterisk_form_options
     | [ raw_host ] ->
       (match Http_origin.parse_strict_host_port raw_host with
        | Some _ -> Unsupported_asterisk_form_options
        | None -> H2_authority Malformed)
     | _ -> H2_authority Malformed)
  | Some _, [] ->
    H2_authority
      (match hosts with
       | [] | [ _ ] -> Missing
       | _ -> Malformed)
  | Some scheme, [ raw_authority ] ->
    let classification =
      match Http_origin.parse_strict_host_port raw_authority with
      | None -> Malformed
      | Some parsed ->
        let host_cross_check =
          match hosts with
          | [] -> true
         | [ raw_host ] ->
           (match Http_origin.parse_strict_host_port raw_host with
            | Some host ->
              host_port_equivalent_for_scheme ~scheme parsed host
            | None -> false)
          | _ -> false
        in
        if not host_cross_check
        then Malformed
        else (
          let admitted =
            match admit_authority ~trust_policy ~wire_scheme:scheme parsed with
            | Some _ as ok -> ok
            | None ->
              (match scheme with
               | Https -> webhook_tunnel_admission ~trust_policy parsed
               | Http -> None)
          in
          Option.fold
            ~none:Untrusted
            ~some:(fun admitted -> Single admitted)
            admitted)
    in
    H2_authority classification
  | Some _, _ -> H2_authority Malformed
;;

let host (authority : authority) = authority.host
let port (authority : authority) = authority.port
let scheme (authority : authority) = authority.scheme
let listener_is_loopback (authority : authority) =
  match authority.listener_scope with
  | Loopback_listener -> true
  | Network_listener -> false
;;

let trust_class (authority : authority) = authority.trust_class

let port_or_default (authority : authority) =
  match authority.port with
  | Some port -> port
  | None ->
    (match authority.scheme with
     | Http -> 80
     | Https -> 443)
;;

let rendered (authority : authority) =
  match authority.port with
  | None -> rendered_host authority.host
  | Some port -> Printf.sprintf "%s:%d" (rendered_host authority.host) port
;;

let of_host_port ~host ~port =
  match host_port_of_parts ~host ~port:(Some port) with
  | Some authority ->
    Ok
      ({ host = authority.host
       ; port = authority.port
       ; scheme = Http
       ; trust_class = Configured_bind
       ; listener_scope = listener_scope_of_host host
       }
        : authority)
  | None -> Error `Malformed
;;

let parse_serialized_origin = Http_origin.parse

let serialized_origin_host (origin : serialized_origin) = origin.authority.host

let serialized_origin_to_string (origin : serialized_origin) =
  let scheme = scheme_to_string origin.scheme in
  let host = rendered_host origin.authority.host in
  match origin.authority.port with
  | None -> Printf.sprintf "%s://%s" scheme host
  | Some port ->
    if Option.equal Int.equal (Some port) (default_port_for_scheme origin.scheme)
    then Printf.sprintf "%s://%s" scheme host
    else Printf.sprintf "%s://%s:%d" scheme host port
;;
let serialized_origin_equal
    (left : serialized_origin)
    (right : serialized_origin) =
  left.scheme = right.scheme
  && host_port_equivalent_for_scheme
       ~scheme:left.scheme
       left.authority
       right.authority
;;

let serialized_origin_matches_authority
    (origin : serialized_origin)
    (authority : authority) =
  origin.scheme = authority.scheme
  && String.equal origin.authority.host authority.host
  && Option.equal Int.equal
       (effective_host_port ~scheme:origin.scheme origin.authority)
       (effective_port ~scheme:authority.scheme authority)
;;

let is_loopback_ipaddr = function
  | Ipaddr.V4 addr -> Ipaddr.V4.Prefix.(mem addr loopback)
  | Ipaddr.V6 addr ->
    (match Ipaddr.v4_of_v6 addr with
     | Some mapped -> Ipaddr.V4.Prefix.(mem mapped loopback)
     | None -> Ipaddr.V6.compare addr Ipaddr.V6.localhost = 0)
;;

let is_loopback_sockaddr (addr : Eio.Net.Sockaddr.stream) =
  match addr with
  | `Unix _ -> true
  | `Tcp (ip, _) ->
    let ipaddr =
      Eio.Net.Ipaddr.fold
        ~v4:(fun v4 ->
          Ipaddr.V4 (Ipaddr.V4.of_octets_exn (v4 : [ `V4 ] Eio.Net.Ipaddr.t :> string)))
        ~v6:(fun v6 ->
          Ipaddr.V6 (Ipaddr.V6.of_octets_exn (v6 : [ `V6 ] Eio.Net.Ipaddr.t :> string)))
        ip
    in
    is_loopback_ipaddr ipaddr
;;

let current_key : authority Eio.Fiber.key = Eio.Fiber.create_key ()
let peer_loopback_key : bool Eio.Fiber.key = Eio.Fiber.create_key ()

let with_current ?(peer_is_loopback = false) authority f =
  let bind inner =
    Eio.Fiber.with_binding current_key authority (fun () ->
      Eio.Fiber.with_binding peer_loopback_key peer_is_loopback inner)
  in
  bind (fun () -> Http_reqd.with_callback_context bind f)
;;

let current () = Eio.Fiber.get current_key

let current_peer_is_loopback () =
  match Eio.Fiber.get peer_loopback_key with
  | Some value -> value
  | None -> false
;;

let current_exn () =
  match current () with
  | Some authority -> authority
  | None -> raise Unbound_request_authority
;;
