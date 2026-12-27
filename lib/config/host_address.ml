(* Hosts, addresses and origins: how a bind setting, the host of a URL and
   the loopback peer relate. Every function here answers from its arguments;
   no default or operator setting lives in this module. *)

(* The address a client on this machine dials to reach a listener on it.

   A bind address answers a different question, "which interfaces do I
   accept on", and may be a wildcard -- [is_unspecified_host] exists because
   0.0.0.0 and :: mean "every interface" rather than a reachable peer, and
   dialing one is not reaching the server that bound it. Sharing one name for
   both let a client read the server's bind setting as its destination. *)
let loopback_peer = "127.0.0.1"

let loopback_origin ~port =
  Printf.sprintf "http://%s:%d" loopback_peer port

(** [is_loopback_host host] returns [true] when [host] resolves to any
    IPv4/IPv6 loopback address (via {!Ipaddr}).  Treats the literal
    "localhost" (after trim + lowercase) as loopback.  Malformed
    addresses return [false] — unlike a plain string prefix match,
    which would wrongly accept garbage like "127.invalid".

    "Any" means the whole of 127.0.0.0/8, which is what RFC 1122 §3.2.1.3
    reserves. This used to compare against 127.0.0.1 alone while saying
    otherwise, so 127.0.0.2 and systemd-resolved's 127.0.0.53 read as remote
    on the one implementation three others already treated as loopback
    (#27576). Traffic addressed anywhere in 127/8 cannot leave the host,
    which is what the callers are asking about.

    An IPv4-mapped IPv6 address (::ffff:127.0.0.1) is the same address
    arriving over a dual-stack socket; every implementation missed it. *)
let is_loopback_host host =
  let normalized = String.trim host |> String.lowercase_ascii in
  match normalized with
  | "localhost" | "127.0.0.1" | "::1" -> true
  | _ -> (
      match Ipaddr.of_string normalized with
      | Ok ip -> (
          match ip with
          | Ipaddr.V4 addr -> Ipaddr.V4.Prefix.(mem addr loopback)
          | Ipaddr.V6 addr -> (
              match Ipaddr.v4_of_v6 addr with
              | Some mapped -> Ipaddr.V4.Prefix.(mem mapped loopback)
              | None -> Ipaddr.V6.compare addr Ipaddr.V6.localhost = 0))
      | Error _ -> false)

(** Convenience wrapper for [Uri.host]-style inputs.  Returns [false]
    when the host is absent. *)
let is_loopback_host_opt = function
  | Some host -> is_loopback_host host
  | None -> false

let is_loopback_origin origin =
  let uri = Uri.of_string origin in
  Option.equal String.equal (Uri.scheme uri) (Some "http")
  && Option.is_none (Uri.userinfo uri)
  && is_loopback_host_opt (Uri.host uri)
  && (let path = Uri.path uri in String.equal path "" || String.equal path "/")
  && Uri.query uri = []
  && Option.is_none (Uri.fragment uri)

(** [is_unspecified_host host] returns [true] for the wildcard bind addresses
    0.0.0.0 and ::, which mean "every interface" rather than a reachable peer.
    Callers ask this to tell an advertised address apart from a bind address.

    Three modules carried a byte-identical copy of this before (#27219);
    unspecified and loopback are decided in the same place because the callers
    that ask one almost always ask the other. *)
let is_unspecified_host host =
  let trimmed = String.trim host in
  match trimmed with
  | "0.0.0.0" | "::" -> true
  | "127.0.0.1" | "localhost" | "::1" -> false
  | _ -> (
      match Ipaddr.of_string trimmed with
      | Ok (Ipaddr.V4 addr) -> Ipaddr.V4.compare addr Ipaddr.V4.any = 0
      | Ok (Ipaddr.V6 addr) -> Ipaddr.V6.compare addr Ipaddr.V6.unspecified = 0
      | Error _ -> false)

(* The host of a URL is an IP address or a name, and the two are written
   differently: RFC 3986 section 3.2.2 puts an IPv6 address in square brackets
   because its own colons would read as the port separator. The family is
   read from the parsed address, so no caller looks for a colon in text. *)
type url_host =
  | Ip_address of Ipaddr.t
  | Host_name of string

let url_host_of_string text =
  match Ipaddr.of_string text with
  | Ok address -> Ip_address address
  | Error (`Msg (_ : string)) -> Host_name text

let url_host_to_string = function
  | Ip_address (Ipaddr.V4 address) -> Ipaddr.V4.to_string address
  | Ip_address (Ipaddr.V6 address) -> "[" ^ Ipaddr.V6.to_string address ^ "]"
  | Host_name name -> name

let url_host_is_loopback host = is_loopback_host (url_host_to_string host)

(* An IPv6 wildcard listener may answer at 127.0.0.1 as well, but another
   process can bind that address at the same port and take what is sent there.
   [::1] stays with the listener, so a client that sends a credential dials it
   and not what [advertised_bind_address] answers. *)
let dialed_host = function
  | Ip_address (Ipaddr.V4 address) when Ipaddr.V4.compare address Ipaddr.V4.any = 0 ->
    Ip_address (Ipaddr.V4 Ipaddr.V4.localhost)
  | Ip_address (Ipaddr.V6 address)
    when Ipaddr.V6.compare address Ipaddr.V6.unspecified = 0 ->
    Ip_address (Ipaddr.V6 Ipaddr.V6.localhost)
  | (Ip_address (Ipaddr.V4 _ | Ipaddr.V6 _) | Host_name _) as host -> host

let http_origin ~address ~port =
  Printf.sprintf "http://%s:%d" (url_host_to_string (Ip_address address)) port

(* A wildcard bind address accepts on every interface and names no peer, so
   the address a client on this machine dials is the loopback peer. Every
   other bind address is the one the listener answers on, [::1] included: a
   listener bound to [::1] does not answer on 127.0.0.1. *)
let advertised_bind_address address =
  let loopback_peer = Ipaddr.V4 Ipaddr.V4.localhost in
  match address with
  | Ipaddr.V4 v4 ->
    if Ipaddr.V4.compare v4 Ipaddr.V4.any = 0 then loopback_peer else address
  | Ipaddr.V6 v6 ->
    if Ipaddr.V6.compare v6 Ipaddr.V6.unspecified = 0 then loopback_peer else address

(* agent_core has its own [Agent_core_strings.trim_trailing_slashes]: it does
   not depend on this library.

   [""] and ["/"] both become [""]. Paths, where ["/"] is the root and must
   survive, use [Env_config_core.strip_path_trailing_slashes] instead — a
   different function because it is a different rule, not a variant of this
   one.

   Scans the index once and calls [String.sub] at most once, so a value
   ending in many slashes does not allocate one string per slash. *)
let trim_trailing_slashes value =
  let len = String.length value in
  let rec last_non_slash i =
    if i < 0 || value.[i] <> '/' then i else last_non_slash (i - 1)
  in
  let last = last_non_slash (len - 1) in
  if last = len - 1 then value else String.sub value 0 (last + 1)

(** [normalize_advertised_host host] answers "what should a client dial?" for
    a host that may have been written as a bind setting.

    Rewrites two kinds of address to {!loopback_peer}:

    - the wildcards 0.0.0.0 and :: ({!is_unspecified_host}), which name every
      interface rather than a peer anyone can reach back on;
    - the two loopback spellings that some client libraries resolve to an
      IPv6-only socket: ["localhost"] and [::1].

    Every other host is returned trimmed, {b including the rest of
    127.0.0.0/8}. That is deliberately narrower than {!is_loopback_host},
    which accepts the whole /8: an operator who writes 127.0.1.1 picked one
    interface out of that range and keeps it. Widening this to
    [is_loopback_host] would rewrite that choice without saying so. *)
let normalize_advertised_host host =
  let trimmed = String.trim host in
  if String.equal trimmed loopback_peer then loopback_peer
  else if is_unspecified_host trimmed then loopback_peer
  else
    match String.lowercase_ascii trimmed with
    | "localhost" | "::1" -> loopback_peer
    | normalized -> (
        match Ipaddr.of_string normalized with
        | Ok (Ipaddr.V6 addr) when Ipaddr.V6.compare addr Ipaddr.V6.localhost = 0
          ->
            loopback_peer
        | Ok (Ipaddr.V6 _ | Ipaddr.V4 _) | Error _ -> trimmed)

let normalize_loopback_base_url base_url =
  let trimmed = String.trim base_url |> trim_trailing_slashes in
  let uri = Uri.of_string trimmed in
  match Uri.host uri with
  | Some host ->
      let normalized_host = normalize_advertised_host host in
      if String.equal normalized_host host then trimmed
      else
        Uri.with_host uri (Some normalized_host)
        |> Uri.to_string |> trim_trailing_slashes
  | None -> trimmed
