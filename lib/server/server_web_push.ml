(* See the interface. *)

module Waiting = Server_operator_waiting
module Subscription = Web_push_subscription
module Pool = Masc_http_client.Pool

type admin =
  | Admin
  | Not_admin
  | Unknown of string

type response =
  | Status of int
  | Refused_host of Outbound_address.host_refusal
  | No_response of string

type post =
  endpoint:Subscription.endpoint -> headers:(string * string) list -> body:string -> response

type outcome =
  | Delivered
  | Gone
  | Refused_signature of int
  | Failed of string

let outcome_of_response = function
  | Status status when status >= 200 && status < 300 -> Delivered
  (* RFC 8030 section 7.3; Apple answers 410. *)
  | Status (404 | 410) -> Gone
  (* RFC 8292 section 4.2: the token or its key was refused. *)
  | Status ((401 | 403) as status) -> Refused_signature status
  | Status status -> Failed (Printf.sprintf "status %d" status)
  | Refused_host refusal -> Failed (Outbound_address.host_refusal_to_string refusal)
  | No_response detail -> Failed detail
;;

let ttl_seconds = 24 * 60 * 60
let token_refresh_seconds = 60. *. 60.
let request_timeout_seconds = 10.

(* A push service answers with an empty body or a short error; nothing reads
   it, so a longer one is not kept. *)
let response_body_limit = 4096

(* The longest prefix of [text] of at most [bytes] octets that does not split
   a UTF-8 character. *)
let utf8_continuation_mask = 0xC0
let utf8_continuation_bits = 0x80

let utf8_prefix text bytes =
  let continues at = Char.code text.[at] land utf8_continuation_mask = utf8_continuation_bits in
  let rec boundary length = if length > 0 && continues length then boundary (length - 1) else length in
  if bytes >= String.length text then text else String.sub text 0 (boundary (max 0 bytes))
;;

let plaintext item =
  let { Waiting.path; title; body; topic = (_ : string) } = Waiting.notice item in
  let source = Waiting.dashboard_source (Waiting.source_of_item item) in
  let encode body =
    Yojson.Safe.to_string
      (`Assoc
          [ "source", `String source; "path", `String path; "title", `String title; "body", `String body ])
  in
  (* Each octet cut from the body takes at least one octet off the JSON, so
     one cut usually fits; each round is shorter than the one before. *)
  let rec fit body =
    match Web_push_encryption.plaintext (encode body) with
    | Ok plaintext -> Ok plaintext
    | Error (Web_push_encryption.Too_long { length }) ->
      if String.equal body ""
      then Error (Printf.sprintf "the notice is %d octets with an empty body" length)
      else
        fit
          (utf8_prefix body
             (String.length body - (length - Web_push_encryption.max_plaintext_bytes)))
  in
  fit body
;;

let origin (subscription : Subscription.t) =
  Web_push_vapid.audience_to_string (Subscription.endpoint_audience subscription.endpoint)
;;

let headers ~topic ~(authorization : Web_push_vapid.authorization) =
  [ "TTL", string_of_int ttl_seconds
  ; "Urgency", "high"
  ; "Topic", topic
  ; "Content-Encoding", "aes128gcm"
  ; "Content-Type", "application/octet-stream"
  ; "Authorization", authorization.header
  ]
;;

let send ~post ~plaintext ~headers (subscription : Subscription.t) =
  match Web_push_encryption.encrypt subscription.keys plaintext with
  | Error error -> Failed (Web_push_encryption.exchange_error_to_string error)
  | Ok body -> (
    match post ~endpoint:subscription.endpoint ~headers ~body with
    | response -> outcome_of_response response
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    (* The exception's arguments may hold the endpoint: log only its name. *)
    | exception exn -> Failed ("the request raised " ^ Printexc.exn_slot_name exn))
;;

type decision =
  | Send
  | Remove of string
  | Hold of string

let decide ~key_id ~admin_of (subscription : Subscription.t) =
  if not (String.equal subscription.key_id key_id)
  then Remove "it was made for another server key"
  else
    match admin_of subscription.account with
    | Admin -> Send
    | Not_admin -> Remove "its account is no longer an administrator"
    | Unknown detail -> Hold detail
;;

let remove ~dir removals =
  match removals with
  | [] -> ()
  | _ :: _ -> (
    match
      Web_push_subscription_store.delete ~dir
        (List.map (fun ((subscription : Subscription.t), (_ : string)) -> subscription.id) removals)
    with
    | Ok (_ : string list) ->
      List.iter
        (fun (subscription, reason) ->
          Log.Server.info "web push: removed a subscription at %s: %s" (origin subscription) reason)
        removals
    | Error error ->
      Log.Server.warn "web push: %s" (Web_push_subscription_store.error_to_string error))
;;

let push ~dir ~post ~admin_of ~authorization item subscriptions =
  match plaintext item with
  | Error detail -> Log.Server.warn "web push: %s" detail
  | Ok plaintext ->
  match Web_push_key_store.load_or_create ~dir with
  | Error error -> Log.Server.warn "web push: %s" (Web_push_key_store.error_to_string error)
  | Ok key ->
    let key_id = Web_push_vapid.key_id key in
    let decided = List.map (fun subscription -> subscription, decide ~key_id ~admin_of subscription) subscriptions in
    remove ~dir
      (List.filter_map
         (function
           | subscription, Remove reason -> Some (subscription, reason)
           | (_ : Subscription.t), (Send | Hold (_ : string)) -> None)
         decided);
    List.iter
      (function
        | subscription, Hold detail ->
          Log.Server.warn "web push: nothing sent to %s: %s" (origin subscription) detail
        | (_ : Subscription.t), (Send | Remove (_ : string)) -> ())
      decided;
    let topic = (Waiting.notice item).topic in
    (* Signed before the sends start, one origin at a time. *)
    let sends =
      List.filter_map
        (function
          | (subscription : Subscription.t), Send ->
            let authorization =
              authorization key (Subscription.endpoint_audience subscription.endpoint)
            in
            Some (subscription, headers ~topic ~authorization)
          | (_ : Subscription.t), (Remove (_ : string) | Hold (_ : string)) -> None)
        decided
    in
    let outcomes =
      Eio.Fiber.List.map
        (fun (subscription, headers) -> subscription, send ~post ~plaintext ~headers subscription)
        sends
    in
    remove ~dir
      (List.filter_map
         (function
           | subscription, Gone -> Some (subscription, "its push service no longer has it")
           | (_ : Subscription.t), (Delivered | Refused_signature (_ : int) | Failed (_ : string)) ->
             None)
         outcomes);
    List.iter
      (function
        | subscription, Refused_signature status ->
          Log.Server.warn "web push: %s refused the server's token with status %d" (origin subscription)
            status
        | subscription, Failed detail ->
          Log.Server.warn "web push: sending to %s failed: %s" (origin subscription) detail
        | (_ : Subscription.t), (Delivered | Gone) -> ())
      outcomes
;;

let teller ~dir ~post ~admin_of ~now =
  (* The teller's fiber is the only user, and nothing here yields between a
     look-up and its replacement. *)
  let tokens : (string, Web_push_vapid.authorization) Hashtbl.t = Hashtbl.create 4 in
  let authorization key audience =
    let cache_key = Web_push_vapid.key_id key ^ " " ^ Web_push_vapid.audience_to_string audience in
    let at = now () in
    match Hashtbl.find_opt tokens cache_key with
    | Some (kept : Web_push_vapid.authorization)
      when float_of_int kept.expires_at -. at >= token_refresh_seconds -> kept
    | Some (_ : Web_push_vapid.authorization) | None ->
      let fresh = Web_push_vapid.authorization key ~audience ~now:at in
      Hashtbl.replace tokens cache_key fresh;
      fresh
  in
  function
  | Waiting.Ended (_ : Waiting.item) -> ()
  | Waiting.Began item -> (
    match Web_push_subscription_store.list ~dir with
    | Error error -> Log.Server.warn "web push: %s" (Web_push_subscription_store.error_to_string error)
    | Ok [] -> ()
    | Ok (_ :: _ as subscriptions) -> push ~dir ~post ~admin_of ~authorization item subscriptions)
;;

(* Pool texts name the push service's origin, never a path. A text that may
   carry the request itself is left out: the endpoint is a credential. *)
let response_of_failure = function
  | Masc_http_client.Pool_unavailable as failure ->
    No_response (Masc_http_client.failure_to_string failure)
  (* The answer came; only its body, which nothing reads, was too long. *)
  | Masc_http_client.Request_failed (Pool.Body_limit_exceeded { status; limit = (_ : int) }) ->
    Status status
  | Masc_http_client.Request_failed
      ((Pool.Connect_failed _ | Pool.Connect_held_back _ | Pool.Timed_out _ | Pool.Idle_timed_out _)
       as error) -> No_response (Pool.request_error_to_string error)
  | Masc_http_client.Request_failed (Pool.Exchange_failed (_ : string)) ->
    No_response "the exchange failed after connecting"
  | Masc_http_client.Request_failed (Pool.Invalid_request (_ : Pool.invalid_request)) ->
    No_response "the request was refused before sending"
;;

let http_post ~net ~clock ~endpoint ~headers ~body =
  let url = Subscription.endpoint_to_string endpoint in
  match Outbound_address.resolve_allowed_host ~net (Uri.of_string url) with
  | Error refusal -> Refused_host refusal
  | Ok resolved_addresses -> (
    match
      Masc_http_client.request ~clock ~timeout_sec:request_timeout_seconds
        ~max_body_bytes:response_body_limit ~resolved_addresses ~method_:`POST ~url ~headers ~body ()
    with
    | Ok response -> Status response.status
    | Error failure -> response_of_failure failure)
;;

let zone_admin_of account =
  match Authz_types.User_id.of_string account with
  (* No person has an id that does not read, so none of them is an
     administrator. *)
  | Error (_ : Authz_id.error) -> Not_admin
  | Ok user_id -> (
    match Runtime_account_access.current_multi_account_zone () with
    | None -> Unknown "no authorization zone is published"
    | Some (zone, (_ : unit -> int)) -> (
      match Authz_zone.read zone with
      | Error uncertain -> Unknown (Authz_zone.uncertain_to_string uncertain)
      | Ok trusted -> (
        let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
        let principal = Authz_types.Principal.Human user_id in
        match
          Auth.check_permission ~role:(Auth_gate.role_of state principal)
            ~narrowing:(Auth.narrowing_of_principal state principal)
            ~permission:Masc_domain.CanAdmin
        with
        | Auth.Permission_allowed -> Admin
        | Auth.Permission_outside_role | Auth.Permission_outside_set { name = (_ : string) } ->
          Not_admin)))
;;
