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

(* Only a long message needs segmentation. Measure each cluster with the
   same JSON writer as the envelope, excluding the two string delimiters.
   Once a cluster will not fit, a shorter one later cannot extend a prefix. *)
let body_prefix ~bytes text =
  let encoded = Buffer.create bytes in
  let delimiters = String.length (Yojson.Safe.to_string (`String "")) in
  let add ((left, kept) as acc) cluster =
    if left = 0
    then acc
    else (
      Buffer.clear encoded;
      Yojson.Safe.to_buffer encoded (`String cluster);
      let cost = Buffer.length encoded - delimiters in
      if cost > left then 0, kept else left - cost, kept + String.length cluster)
  in
  let _, kept = Uuseg_string.fold_utf_8 `Grapheme_cluster add (bytes, 0) text in
  String.sub text 0 kept
;;

(* Pass only the arguments needed to fill in the worker's translated
   labels. The question and the Goal title are already in the body. *)
let labels : Waiting.item -> Yojson.Safe.t option =
  let approval ~keeper_name ~tool_name extra =
    Some (`Assoc (("keeper", `String keeper_name) :: ("tool", `String tool_name) :: extra))
  in
  function
  | Waiting.Question { keeper_name; _ } -> Some (`Assoc [ "keeper", `String keeper_name ])
  | Waiting.Installation_question { count; _ } -> Some (`Assoc [ "count", `Int count ])
  | Waiting.Held_tool_call { keeper_name; tool_name; _ } -> approval ~keeper_name ~tool_name []
  | Waiting.Gate_request { keeper_name; tool_name; reason; _ } ->
    let module Queue = Keeper_approval_queue_rules_types in
    let phase =
      match reason with
      | Keeper_gate_person.Queued -> Queue.Phase_queued
      | Keeper_gate_person.Human_required -> Queue.Phase_human_required
      | Keeper_gate_person.Blocked -> Queue.Phase_blocked
    in
    approval ~keeper_name ~tool_name [ "phase", Queue.approval_queue_phase_to_yojson phase ]
  | Waiting.Goal_confirmation _ -> None
;;

let plaintext item =
  let { Waiting.path; title; body; topic = (_ : string) } = Waiting.notice item in
  let source = Waiting.dashboard_source (Waiting.source_of_item item) in
  let encode ?labels body =
    let fields =
      [ "source", `String source; "path", `String path; "title", `String title; "body", `String body ]
    in
    let fields = match labels with None -> fields | Some value -> ("labels", value) :: fields in
    Yojson.Safe.to_string (`Assoc fields)
  in
  let limit = Web_push_encryption.max_plaintext_bytes in
  (* JSON never shortens a UTF-8 string. Look one scalar past the limit so
     the sample cannot introduce a grapheme boundary at a possible cut. *)
  let sample = String_util.utf8_prefix ~max_bytes:(limit + Uchar.max_utf_8_decode_length) body in
  let json = encode sample in
  if not (String.is_valid_utf_8 json)
  then Error "the notice contains invalid UTF-8"
  else
    match Web_push_encryption.plaintext json with
    | Ok plaintext ->
      (* Never drop even one character to make room for a translation. *)
      (match labels item with
       | None -> Ok plaintext
       | Some labels ->
         (match Web_push_encryption.plaintext (encode ~labels body) with
          | Ok localized -> Ok localized
          | Error (Web_push_encryption.Too_long _) -> Ok plaintext))
    | Error (Web_push_encryption.Too_long _) ->
      let fixed = String.length (encode "") in
      if fixed > limit
      then Error (Printf.sprintf "the notice is %d octets with an empty body" fixed)
      else
        let prefix = body_prefix ~bytes:(limit - fixed) sample in
        Web_push_encryption.plaintext (encode prefix)
        |> Result.map_error (fun (Web_push_encryption.Too_long { length }) ->
          Printf.sprintf "the shortened notice is %d octets" length)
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
      | Ok trusted ->
        let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
        if Authz_state.acts_as_admin state user_id
        then Admin
        else if Authz_principal_state.is_admin state.Authz_state.principals user_id
        then Unknown "a change that ends its account's access has not reached the authorization log"
        else Not_admin))
;;
