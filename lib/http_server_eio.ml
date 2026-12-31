(** Http_server_eio - Eio-native HTTP server using httpun-eio

    The WebSocket upgrade on top of this server is driven by the masc-owned
    ws-direct stack, not httpun-ws.
    Phase 2 of Eio migration.

    @see <https://github.com/anmonteiro/httpun> httpun documentation
*)

(** Server configuration *)
type config = {
  port: int;
  host: string;
  listen_backlog: int;
}

let make_config ~port ~host = {
  port;
  host;
  listen_backlog = Env_config_runtime.Transport.tcp_listen_backlog ();
}

(** HTTP request handler type *)
type request_handler =
  Httpun.Request.t ->
  Http_reqd.t ->
  unit

(** Simple response helpers *)
module Response = struct
  let scoped_headers_key : (string * string) list Eio.Fiber.key = Eio.Fiber.create_key ()
  let caller_cache_scope_key : string Eio.Fiber.key = Eio.Fiber.create_key ()

  let with_scoped_headers headers send =
    Eio.Fiber.with_binding scoped_headers_key headers send

  let scoped_headers () =
    (* Offline response preparation has no request fiber or admitted headers. *)
    try match Eio.Fiber.get scoped_headers_key with Some headers -> headers | None -> []
    with Effect.Unhandled _ -> []

  let with_caller_cache_scope scope send =
    Eio.Fiber.with_binding caller_cache_scope_key scope send

  let caller_cache_scope () =
    try Eio.Fiber.get caller_cache_scope_key
    with Effect.Unhandled _ -> None

  let text_plain_content_type = "text/plain; charset=utf-8"
  let html_content_type = "text/html; charset=utf-8"
  let json_content_type = "application/json; charset=utf-8"

  let rev_prepend_headers headers acc =
    List.fold_left (fun acc header -> header :: acc) acc headers

  let content_headers ?(before_headers = []) ?(after_headers = [])
      ?(tail_headers = []) ~content_type body =
    let content_length = string_of_int (String.length body) in
    let headers_rev =
      let base = rev_prepend_headers before_headers [] in
      let base =
        ("content-length", content_length) :: ("content-type", content_type) :: base
      in
      let base = rev_prepend_headers after_headers base in
      rev_prepend_headers tail_headers base
    in
    Httpun.Headers.of_rev_list headers_rev

  let response ?before_headers ?after_headers ?tail_headers ~content_type status body =
    Httpun.Response.create
      ~headers:(content_headers ?before_headers ?after_headers ?tail_headers ~content_type body)
      status

  let static_response ~content_type status body =
    response ~content_type status body, body

  let not_found_response =
    static_response ~content_type:text_plain_content_type `Not_found "404 Not Found"

  let method_not_allowed_body = "405 Method Not Allowed"

  let text ?(status = `OK) body reqd =
    Http_reqd.respond_with_string reqd
      (response ~content_type:text_plain_content_type status body)
      body

  let html ?(status = `OK) ?(headers = []) body reqd =
    Http_reqd.respond_with_string reqd
      (response ~after_headers:headers ~content_type:html_content_type status body)
      body

  let bytes ?(status = `OK) ?(headers = []) ~content_type body reqd =
    let headers = scoped_headers () @ headers in
    Http_reqd.respond_with_string reqd
      (response ~after_headers:headers ~content_type status body)
      body

  let shared ?(status = `OK) ?(headers = []) ~content_type body reqd =
    let headers = scoped_headers () @ headers in
    Http_reqd.respond_with_shared reqd
      (response ~after_headers:headers ~content_type status (Shared_body.to_string body))
      body

  let empty ?(status = `No_content) reqd =
    let response =
      Httpun.Response.create
        ~headers:(Httpun.Headers.of_list [ "content-length", "0" ])
        status
    in
    Http_reqd.respond_with_string reqd response ""

  (** JSON response with optional zstd compression (dictionary-enhanced)

      Uses trained multi-format dictionary for small messages (32-2048 bytes)
      achieving ~70% compression vs ~6% with standard zstd.

      @param compress Enable compression if client accepts (default: true)
      @param request Optional request to check Accept-Encoding header *)
  (* One entity tag policy for every response that carries one. Truncated
     because a tag only has to distinguish this body from the previous body of
     the same resource, not resist collision from an attacker. *)
  let etag_hex_chars = 12

  let etag_of_digest digest =
    let hash = Digest.to_hex digest in
    String.sub hash 0 (min etag_hex_chars (String.length hash))

  let etag_of_body body = etag_of_digest (Digest.string body)

  (* Weak, because the same JSON goes out gzipped, zstd-compressed, or plain
     depending on Accept-Encoding, and those are three encodings of one
     payload rather than three payloads. If-None-Match compares weakly, which
     is the comparison we want. *)
  let weak_etag_of_digest digest = "W/\"" ^ etag_of_digest digest ^ "\""

  let weak_etag_value body = weak_etag_of_digest (Digest.string body)

  (* Store the response but revalidate before every use. Without this a cache
     is free to invent a freshness lifetime for a 200 that carries a validator
     and serve keeper state that has moved on. Authenticated requests add
     [private] so shared caches never store or revalidate caller-scoped data. *)
  let json_revalidate_cache_control = "no-cache"
  let private_json_revalidate_cache_control = "private, no-cache"
  let credential_vary_header = ("vary", "Cookie, Authorization")

  let resolve_caller_scope = function
    | Some _ as explicit -> explicit
    | None -> caller_cache_scope ()

  let effective_json_revalidate_cache_control ?caller_scope () =
    match resolve_caller_scope caller_scope with
    | Some _ -> private_json_revalidate_cache_control
    | None -> json_revalidate_cache_control

  let caller_vary_headers ?caller_scope () =
    match resolve_caller_scope caller_scope with
    | Some _ -> [ credential_vary_header ]
    | None -> []

  let has_header_ci ~name headers =
    let wanted = String.lowercase_ascii name in
    List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) wanted) headers

  let has_credential_vary headers =
    let has_cookie = ref false in
    let has_auth = ref false in
    List.iter
      (fun (k, v) ->
        if String.equal (String.lowercase_ascii k) "vary" then
          List.iter
            (fun token ->
              match String.lowercase_ascii (String.trim token) with
              | "cookie" -> has_cookie := true
              | "authorization" -> has_auth := true
              | _ -> ())
            (String.split_on_char ',' v))
      headers;
    !has_cookie && !has_auth

  (* What a request gets, decided before any socket work. Kept as a closed
     variant and a pure function so every combination of method, status, and
     If-None-Match is decidable in a test without constructing a [Reqd]. *)
  type json_conditional =
    | Untagged
    (** No validator offered: the response is not a successful safe read, so a
        tag would invite revalidation of something that should not be reused. *)
    | Tagged of string
    (** Full body, carrying this tag for the client to present next time. *)
    | Not_modified of string
    (** The client's tag matches; it already holds this body. *)

  (* The opaque part of an entity tag: [W/"x"] and ["x"] both give ["x"]. *)
  let opaque_tag tag =
    let tag = String.trim tag in
    if String.starts_with ~prefix:"W/" tag
    then String.sub tag 2 (String.length tag - 2)
    else tag

  let scope_etag ?caller_scope etag =
    match resolve_caller_scope caller_scope with
    | None -> etag
    | Some scope -> etag_of_body (scope ^ "\000" ^ etag)

  let scope_weak_etag ?caller_scope etag =
    match resolve_caller_scope caller_scope with
    | None -> etag
    | Some scope -> weak_etag_value (scope ^ "\000" ^ opaque_tag etag)

  (* If-None-Match uses the weak comparison (RFC 9110 section 13.1.2): two
     tags match when their opaque parts are equal, whichever of them carries
     [W/]. A proxy that weakens a strong tag still gets its 304. *)
  let client_tag_matches ~etag ~client_tag =
    let client_tag = String.trim client_tag in
    let wanted = opaque_tag etag in
    String.equal client_tag "*"
    || List.exists
         (fun tag -> String.equal (opaque_tag tag) wanted)
         (String.split_on_char ',' client_tag)

  let weak_request_holds_tag ?caller_scope ~etag (request : Httpun.Request.t) =
    let safe_read = match request.Httpun.Request.meth with `GET | `HEAD -> true | _ -> false in
    if not safe_read then false
    else
      match Httpun.Headers.get request.headers "if-none-match" with
      | None -> false
      | Some client_tag ->
        let scoped = scope_weak_etag ?caller_scope etag in
        client_tag_matches ~etag:scoped ~client_tag

  let validator_headers_for ~caller_scope ~extra_headers ~etag_value =
    let cache_control_headers =
      if has_header_ci ~name:"cache-control" extra_headers then []
      else [ ("cache-control", effective_json_revalidate_cache_control ?caller_scope ()) ]
    in
    let vary_headers =
      if has_credential_vary extra_headers then []
      else caller_vary_headers ?caller_scope ()
    in
    ("etag", etag_value) :: (cache_control_headers @ vary_headers)

  let json_conditional ~status ~(meth : Httpun.Method.t) ~if_none_match ~body =
    let safe_read = match meth with `GET | `HEAD -> true | _ -> false in
    if not (safe_read && status = `OK) then Untagged
    else
      let etag_value = weak_etag_value body in
      match if_none_match with
      | Some client_tag when client_tag_matches ~etag:etag_value ~client_tag ->
        Not_modified etag_value
      | Some _ | None -> Tagged etag_value

  let prepare_json ?(status = `OK) ?(compress = true) ?(extra_headers = []) ?caller_scope ~(request : Httpun.Request.t) ?etag body =
    let caller_scope = resolve_caller_scope caller_scope in
    let send ~validator_headers =
      let final_body, compression_headers =
        Http_response_payload.compress_body_on_cpu
          ~compress
          ~accept_encoding:(Httpun.Headers.get request.headers "accept-encoding")
          body
      in
      (response
           ~before_headers:(extra_headers @ validator_headers)
           ~tail_headers:compression_headers
           ~content_type:json_content_type status final_body), final_body
    in
    let outcome =
      let safe_read = match request.Httpun.Request.meth with `GET | `HEAD -> true | _ -> false in
      if not (safe_read && status = `OK) then Untagged
      else
        let raw_etag =
          match etag with
          | Some etag_value -> etag_value
          | None -> weak_etag_value body
        in
        let etag_value = scope_weak_etag ?caller_scope raw_etag in
        let if_none_match =
          Httpun.Headers.get request.Httpun.Request.headers "if-none-match"
        in
        match if_none_match with
        | Some client_tag when client_tag_matches ~etag:etag_value ~client_tag ->
          Not_modified etag_value
        | Some _ | None -> Tagged etag_value
    in
    match outcome with
    | Untagged -> send ~validator_headers:[]
    | Tagged etag_value ->
      send ~validator_headers:(validator_headers_for ~caller_scope ~extra_headers ~etag_value)
    | Not_modified etag_value ->
      (* The body is not compressed, written to the socket, or parsed by the
         client. That is the whole saving: the value was computed either way. *)
      let headers =
        Httpun.Headers.of_list
          (extra_headers @ validator_headers_for ~caller_scope ~extra_headers ~etag_value)
      in
      Httpun.Response.create ~headers `Not_modified, ""

  let json ?status ?compress ?extra_headers ?request ?etag body reqd =
    let extra_headers = scoped_headers () @ Option.value ~default:[] extra_headers in
    let caller_scope = caller_cache_scope () in
    let request =
      match request with
      | Some request -> request
      | None -> Http_reqd.request reqd
    in
    let response, final_body =
      prepare_json ?status ?compress ~extra_headers ?caller_scope ~request ?etag body
    in
    Http_reqd.respond_with_string reqd response final_body

  let json_lazy ?(status = `OK) ?(compress = true) ?(extra_headers = []) ?request
      ~etag (lazy_body : unit -> string) reqd =
    let request =
      match request with
      | Some req -> req
      | None -> Http_reqd.request reqd
    in
    let safe_read = match request.Httpun.Request.meth with `GET | `HEAD -> true | _ -> false in
    if not (safe_read && status = `OK) then
      json ~status ~compress ~extra_headers ~request ~etag (lazy_body ()) reqd
    else
      let extra_headers = scoped_headers () @ extra_headers in
      let caller_scope = caller_cache_scope () in
      let scoped_etag = scope_weak_etag ?caller_scope etag in
      let if_none_match =
        Httpun.Headers.get request.Httpun.Request.headers "if-none-match"
      in
      let validator_headers =
        validator_headers_for ~caller_scope ~extra_headers ~etag_value:scoped_etag
      in
      match if_none_match with
      | Some client_tag when client_tag_matches ~etag:scoped_etag ~client_tag ->
        let headers = Httpun.Headers.of_list (extra_headers @ validator_headers) in
        Http_reqd.respond_with_string reqd
          (Httpun.Response.create ~headers `Not_modified)
          ""
      | Some _ | None ->
        let body = lazy_body () in
        let final_body, compression_headers =
          Http_response_payload.compress_body_on_cpu
            ~compress
            ~accept_encoding:(Httpun.Headers.get request.headers "accept-encoding")
            body
        in
        Http_reqd.respond_with_string reqd
          (response
             ~before_headers:(extra_headers @ validator_headers)
             ~tail_headers:compression_headers
             ~content_type:json_content_type status final_body)
          final_body

  let json_value ?status ?compress ?extra_headers ?request value reqd =
    let extra_headers = scoped_headers () @ Option.value ~default:[] extra_headers in
    let caller_scope = caller_cache_scope () in
    let request = match request with Some request -> request | None -> Http_reqd.request reqd in
    let response, body =
      Json_text.encode ~name:__FUNCTION__ value (fun body ->
        prepare_json ?status ?compress ~extra_headers ?caller_scope ~request body)
    in
    Http_reqd.respond_with_string reqd response body

  let json_value_of_work ?compress ?extra_headers ?request work reqd =
    let extra_headers = scoped_headers () @ Option.value ~default:[] extra_headers in
    let caller_scope = caller_cache_scope () in
    let request = match request with Some request -> request | None -> Http_reqd.request reqd in
    let response, body =
      Pool_work.submit (Pool_work.wrap work (fun compute ->
        let status, value = compute () in
        prepare_json ~status ?compress ~extra_headers ?caller_scope ~request
          (Yojson.Safe.to_string value)))
    in
    Http_reqd.respond_with_string reqd response body

  let strong_tag_value etag = "\"" ^ etag ^ "\""

  let effective_strong_tag_value ?caller_scope etag =
    strong_tag_value (scope_etag ?caller_scope etag)

  let bytes_validator ?caller_scope ~extra_headers ~etag ~cache_control =
    let vary_headers =
      if has_credential_vary extra_headers then []
      else caller_vary_headers ?caller_scope ()
    in
    ("etag", effective_strong_tag_value ?caller_scope etag)
    :: ("cache-control", cache_control)
    :: vary_headers

  let request_holds_tag ?caller_scope ~etag (request : Httpun.Request.t) =
    match Httpun.Headers.get request.headers "if-none-match" with
    | Some client_tag ->
      client_tag_matches ~etag:(effective_strong_tag_value ?caller_scope etag) ~client_tag
    | None -> false

  let not_modified ~headers reqd =
    Http_reqd.respond_with_string reqd
      (Httpun.Response.create
         ~headers:(Httpun.Headers.of_list (scoped_headers () @ headers))
         `Not_modified)
      ""

  let bytes_not_modified ?(extra_headers = []) ~etag ~cache_control reqd =
    let caller_scope = caller_cache_scope () in
    let extra_headers = scoped_headers () @ extra_headers in
    Http_reqd.respond_with_string reqd
      (Httpun.Response.create
         ~headers:
           (Httpun.Headers.of_list
              (bytes_validator ?caller_scope ~extra_headers ~etag ~cache_control @ extra_headers))
         `Not_modified)
      ""

  let bytes_cached ?(extra_headers = []) ~etag ~cache_control ~request ~content_type body reqd =
    let caller_scope = caller_cache_scope () in
    if request_holds_tag ?caller_scope ~etag request
    then bytes_not_modified ~extra_headers ~etag ~cache_control reqd
    else
      let extra_headers = scoped_headers () @ extra_headers in
      Http_reqd.respond_with_string reqd
        (response
           ~after_headers:
             (bytes_validator ?caller_scope ~extra_headers ~etag ~cache_control @ extra_headers)
           ~content_type `OK body)
        body

  let not_found reqd =
    let response, body = not_found_response in
    Http_reqd.respond_with_string reqd response body

  (* RFC 9110 §15.5.6: a 405 names the methods the resource takes. *)
  let method_not_allowed ~allow reqd =
    let allow = String.concat ", " (List.map Httpun.Method.to_string allow) in
    Http_reqd.respond_with_string reqd
      (response ~after_headers:[ "allow", allow ] ~content_type:text_plain_content_type
         `Method_not_allowed method_not_allowed_body)
      method_not_allowed_body

  let internal_error msg reqd =
    text ~status:`Internal_server_error ("500 Internal Server Error: " ^ msg) reqd
end

(** Request helpers *)
module Request = struct
  (** Read request body - loops until EOF (httpun requires repeated schedule_read) *)
  let max_body_bytes () = Env_config_runtime.Transport.max_body_bytes ()

  let respond_error reqd status body =
    let headers =
      Response.content_headers ~tail_headers:[("connection", "close")]
        ~content_type:Response.text_plain_content_type body
    in
    let response = Httpun.Response.create ~headers status in
    Http_reqd.respond_with_string reqd response body

  let too_large_body max_bytes =
    Printf.sprintf "413 Request Entity Too Large (max %d bytes)" max_bytes

  let respond_too_large reqd max_bytes =
    respond_error reqd `Payload_too_large (too_large_body max_bytes)

  (* [exn] is what the route's body callback raised. Its text can name a
     file of the server, so it goes to the log and the body is the fixed
     sentence. *)
  let respond_internal_error reqd exn =
    Log.Http.error "[http] request body handler failed: %s" (Printexc.to_string exn);
    respond_error reqd `Internal_server_error Http_error_body.internal_server_error

  type body_read_error = Http_reqd.body_read_error =
    | Too_large of int
    | Internal of exn

  let read_body_async_with_limit reqd ~max_bytes ~on_body ~on_error =
    Http_reqd.read_body reqd ~max_bytes ~on_body ~on_error

  let read_body_async reqd callback =
    read_body_async_with_limit reqd
      ~max_bytes:(max_body_bytes ())
      ~on_body:callback
      ~on_error:(function
        | Too_large max_bytes -> respond_too_large reqd max_bytes
        | Internal exn -> respond_internal_error reqd exn)

  (** Get path from request target *)
  let path (request : Httpun.Request.t) =
    match String.index_opt request.target '?' with
    | Some idx -> String.sub request.target 0 idx
    | None -> request.target

  (** Get HTTP method *)
  let method_ (request : Httpun.Request.t) =
    request.meth

  (** Get header value *)
  let header (request : Httpun.Request.t) name =
    Httpun.Headers.get request.headers name
end

(** Router for simple path-based routing *)
module Router = struct
  type route_kind = Exact | Prefix

  (* The Gluten protocol-upgrade capability.  A handle made at the
     httpun-eio connection boundary ([Http_reqd.of_gluten]) carries it;
     plain HTTP routes never need it; WebSocket-upgrade routes ([ws_get])
     require it to hand the post-101 socket to the ws-direct runtime.
     A discovery GET still runs when the transport carries no capability.
     [dispatch] reads it from the handle. *)
  type upgrade = Http_reqd.upgrade

  type ws_handler =
    upgrade:upgrade option -> Httpun.Request.t -> Http_reqd.t -> unit

  (* A route either handles the request in-band ([Owner], the common
     case, and [Serving]) or upgrades the connection to WebSocket ([Ws]).
     Encoding this as a typed variant keeps the route table the single
     source of truth for which paths upgrade and for which domain a handler
     runs on, instead of a path-string match in the connection handler. *)
  type route_target =
    | Owner of request_handler
    | Serving of request_handler
    | Ws of ws_handler

  type route = {
    kind: route_kind;
    path: string;
    methods: Httpun.Method.t list;
    handler: route_target;
    access: Route_access.t;
  }

  type resolution =
    [ `Matched of route
    | `Method_not_allowed
    | `Not_found ]

  type method_routes = {
    exact_by_path: (string, route) Hashtbl.t;
    mutable prefix_routes: route list;
  }

  (* Every registration, newest first. It is shared state like the method
     index, so a router that was passed to a registration
     function and is used afterwards describes the same table in [routes] and
     in [resolve]. *)
  type route_log = {
    mutable entries: route list;
    mutable count: int;
  }

  type t = {
    get: method_routes;
    post: method_routes;
    put: method_routes;
    delete: method_routes;
    options: method_routes;
    (* The methods registered for each exact path, in registration order. *)
    exact_paths: (string, Httpun.Method.t list) Hashtbl.t;
    log: route_log;
  }

  let create_method_routes () =
    {
      exact_by_path = Hashtbl.create 128;
      prefix_routes = [];
    }

  let create () =
    {
      get = create_method_routes ();
      post = create_method_routes ();
      put = create_method_routes ();
      delete = create_method_routes ();
      options = create_method_routes ();
      exact_paths = Hashtbl.create 128;
      log = { entries = []; count = 0 };
    }

  let route_count router = router.log.count

  let routes router = List.rev router.log.entries

  let copy_method_routes routes =
    {
      exact_by_path = Hashtbl.copy routes.exact_by_path;
      prefix_routes = routes.prefix_routes;
    }

  (* The route records and the prefix lists are immutable, so the copy shares
     them and owns the tables and the log that a registration changes. *)
  let copy router =
    {
      get = copy_method_routes router.get;
      post = copy_method_routes router.post;
      put = copy_method_routes router.put;
      delete = copy_method_routes router.delete;
      options = copy_method_routes router.options;
      exact_paths = Hashtbl.copy router.exact_paths;
      log = { entries = router.log.entries; count = router.log.count };
    }

  let insert_prefix_route route routes =
    let route_len = String.length route.path in
    let rec loop acc = function
      | [] -> List.rev (route :: acc)
      | candidate :: rest
        when route_len >= String.length candidate.path ->
          List.rev_append acc (route :: candidate :: rest)
      | candidate :: rest -> loop (candidate :: acc) rest
    in
    loop [] routes

  let method_routes router = function
    | `GET -> Some router.get
    | `POST -> Some router.post
    | `PUT -> Some router.put
    | `DELETE -> Some router.delete
    | `OPTIONS -> Some router.options
    | `HEAD | `CONNECT | `TRACE | `Other _ -> None

  (* The table a request is looked up in. HEAD has none of its own: it is
     answered by the GET route, and the response leaves without content
     ([Http_reqd], RFC 9110 §9.3.2). *)
  let request_routes router = function
    | `HEAD -> Some router.get
    | (`GET | `POST | `PUT | `DELETE | `OPTIONS | `CONNECT | `TRACE | `Other _) as method_ ->
      method_routes router method_

  (* What a 405 on [path] lists in [Allow]: the methods registered for it as
     an exact path, with HEAD after GET. *)
  let allowed_methods router path =
    Hashtbl.find_opt router.exact_paths path
    |> Option.value ~default:[]
    |> List.concat_map (function
      | `GET -> [ `GET; `HEAD ]
      | (`HEAD | `POST | `PUT | `DELETE | `OPTIONS | `CONNECT | `TRACE | `Other _) as
        method_ -> [ method_ ])

  let add_to_method_routes kind route method_routes =
    match kind with
    | Exact -> Hashtbl.replace method_routes.exact_by_path route.path route
    | Prefix ->
        method_routes.prefix_routes <-
          insert_prefix_route route method_routes.prefix_routes

  let add_kind kind ~access ~path ~methods ~handler router =
    let route = { kind; path; methods; handler; access } in
    (match kind with
     | Exact ->
         let known = Option.value (Hashtbl.find_opt router.exact_paths path) ~default:[] in
         let added =
           List.filter
             (fun method_ ->
                Option.is_some (method_routes router method_) && not (List.mem method_ known))
             methods
         in
         Hashtbl.replace router.exact_paths path (known @ added);
         List.iter
           (fun method_ ->
              match method_routes router method_ with
              | Some routes -> add_to_method_routes Exact route routes
              | None -> ())
           methods
     | Prefix ->
         List.iter
           (fun method_ ->
              match method_routes router method_ with
              | Some routes -> add_to_method_routes Prefix route routes
              | None -> ())
           methods);
    router.log.entries <- route :: router.log.entries;
    router.log.count <- router.log.count + 1;
    router

  (* Typed registration. [Make_typed] is the only way to register a route: it
     applies the wrapper that goes with the kind to the handler and records the
     kind in the same call, so a route cannot say [Permission] and run a handler
     that checks nothing. [add_kind], the function that takes the access and the
     handler as separate arguments, is not exported. *)
  module type Wrappers = sig
    type state

    val with_ready_read_signed_in
      :  (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_ready_read_anyone
      :  (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_read_auth
      :  (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_permission_auth
      :  permission:Masc_domain.permission
      -> (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_token_permission_auth
      :  permission:Masc_domain.permission
      -> (state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_private_token_permission_auth
      :  permission:Masc_domain.permission
      -> (state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_tool_auth
      :  tool_name:string
      -> (state -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_tool_actor_auth
      :  tool_name:string
      -> (state -> string -> Httpun.Request.t -> Http_reqd.t -> unit)
      -> request_handler

    val with_tool_principal_auth
      :  tool_name:string
      -> (state
          -> Authz_types.Principal.t
          -> Authz_types.Pat_binding.t
          -> Httpun.Request.t
          -> Http_reqd.t
          -> unit)
      -> request_handler

    val with_canonical_loopback_host : request_handler -> request_handler
  end

  module type Typed = sig
    type state
    type state_handler = state -> Httpun.Request.t -> Http_reqd.t -> unit
    type token_handler = state -> string -> Httpun.Request.t -> Http_reqd.t -> unit
    type actor_handler = state -> string -> Httpun.Request.t -> Http_reqd.t -> unit
    type principal_handler =
      state
      -> Authz_types.Principal.t
      -> Authz_types.Pat_binding.t
      -> Httpun.Request.t
      -> Http_reqd.t
      -> unit

    type _ auth =
      | Always_public : request_handler auth
      | Ready_read_signed_in : state_handler auth
      | Ready_read_anyone : state_handler auth
      | Ready_read_on_canonical_host :
          { reader : Route_access.reader }
          -> state_handler auth
      | Read_auth : state_handler auth
      | Permission : Masc_domain.permission -> state_handler auth
      | Token_permission : Masc_domain.permission -> token_handler auth
      | Private_token_permission : Masc_domain.permission -> token_handler auth
      | Tool : { tool_name : string } -> state_handler auth
      | Tool_actor : { tool_name : string } -> actor_handler auth
      | Tool_principal : { tool_name : string } -> principal_handler auth
      | Self_authenticated :
          Route_access.self_authenticated_reason
          -> request_handler auth

    val access : _ auth -> Route_access.t
    val get : 'h auth -> string -> 'h -> t -> t
    val post : 'h auth -> string -> 'h -> t -> t

    val add
      :  'h auth
      -> path:string
      -> methods:Httpun.Method.t list
      -> 'h
      -> t
      -> t

    val prefix_get : 'h auth -> string -> 'h -> t -> t
    val prefix_post : 'h auth -> string -> 'h -> t -> t
    val prefix_put : 'h auth -> string -> 'h -> t -> t
    val prefix_delete : 'h auth -> string -> 'h -> t -> t
    module Serving : sig
      val get : 'h auth -> string -> 'h -> t -> t
    end

    val ws_get : string -> ws_handler -> t -> t
  end

  module Make_typed (W : Wrappers) : Typed with type state = W.state = struct
    type state = W.state
    type state_handler = state -> Httpun.Request.t -> Http_reqd.t -> unit
    type token_handler = state -> string -> Httpun.Request.t -> Http_reqd.t -> unit
    type actor_handler = state -> string -> Httpun.Request.t -> Http_reqd.t -> unit
    type principal_handler =
      state
      -> Authz_types.Principal.t
      -> Authz_types.Pat_binding.t
      -> Httpun.Request.t
      -> Http_reqd.t
      -> unit

    type _ auth =
      | Always_public : request_handler auth
      | Ready_read_signed_in : state_handler auth
      | Ready_read_anyone : state_handler auth
      | Ready_read_on_canonical_host :
          { reader : Route_access.reader }
          -> state_handler auth
      | Read_auth : state_handler auth
      | Permission : Masc_domain.permission -> state_handler auth
      | Token_permission : Masc_domain.permission -> token_handler auth
      | Private_token_permission : Masc_domain.permission -> token_handler auth
      | Tool : { tool_name : string } -> state_handler auth
      | Tool_actor : { tool_name : string } -> actor_handler auth
      | Tool_principal : { tool_name : string } -> principal_handler auth
      | Self_authenticated :
          Route_access.self_authenticated_reason
          -> request_handler auth

    let access : type h. h auth -> Route_access.t = function
      | Always_public -> Route_access.Always_public
      | Ready_read_signed_in -> Route_access.Ready_read Route_access.Signed_in
      | Ready_read_anyone -> Route_access.Ready_read Route_access.Anyone
      | Ready_read_on_canonical_host { reader } -> Route_access.Ready_read reader
      | Read_auth -> Route_access.Read_auth
      | Permission permission -> Route_access.Permission permission
      | Token_permission permission -> Route_access.Token_permission permission
      | Private_token_permission permission ->
        Route_access.Private_token_permission permission
      | Tool { tool_name } -> Route_access.Tool { tool_name }
      | Tool_actor { tool_name } -> Route_access.Tool_actor { tool_name }
      | Tool_principal { tool_name } -> Route_access.Tool_actor { tool_name }
      | Self_authenticated reason -> Route_access.Self_authenticated reason

    (* The handler a route runs: [handler] inside the wrapper the kind names.
       The kinds that wrap nothing hand [handler] over unchanged. *)
    let wrapped : type h. h auth -> h -> request_handler =
      fun auth handler ->
      match auth with
      | Always_public -> handler
      | Self_authenticated _ -> handler
      | Ready_read_signed_in -> W.with_ready_read_signed_in handler
      | Ready_read_anyone -> W.with_ready_read_anyone handler
      | Ready_read_on_canonical_host { reader } ->
        let ready_read =
          match reader with
          | Route_access.Signed_in -> W.with_ready_read_signed_in handler
          | Route_access.Anyone -> W.with_ready_read_anyone handler
        in
        W.with_canonical_loopback_host ready_read
      | Read_auth -> W.with_read_auth handler
      | Permission permission -> W.with_permission_auth ~permission handler
      | Token_permission permission ->
        W.with_token_permission_auth ~permission handler
      | Private_token_permission permission ->
        W.with_private_token_permission_auth ~permission handler
      | Tool { tool_name } -> W.with_tool_auth ~tool_name handler
      | Tool_actor { tool_name } -> W.with_tool_actor_auth ~tool_name handler
      | Tool_principal { tool_name } -> W.with_tool_principal_auth ~tool_name handler

    let register auth ~kind ~path ~methods handler routes =
      add_kind kind ~access:(access auth) ~path ~methods
        ~handler:(Owner (wrapped auth handler)) routes

    let get auth path handler routes =
      register auth ~kind:Exact ~path ~methods:[`GET] handler routes

    let post auth path handler routes =
      register auth ~kind:Exact ~path ~methods:[`POST] handler routes

    let add auth ~path ~methods handler routes =
      register auth ~kind:Exact ~path ~methods handler routes

    let prefix_get auth prefix handler routes =
      register auth ~kind:Prefix ~path:prefix ~methods:[`GET] handler routes

    let prefix_post auth prefix handler routes =
      register auth ~kind:Prefix ~path:prefix ~methods:[`POST] handler routes

    let prefix_put auth prefix handler routes =
      register auth ~kind:Prefix ~path:prefix ~methods:[`PUT] handler routes

    let prefix_delete auth prefix handler routes =
      register auth ~kind:Prefix ~path:prefix ~methods:[`DELETE] handler routes

    module Serving = struct
      let get auth path handler routes =
        add_kind Exact ~access:(access auth) ~path ~methods:[`GET]
          ~handler:(Serving (wrapped auth handler)) routes
    end

    (* The handler checks the credential before it upgrades, so the only kind
       that applies is [Self_authenticated Websocket_upgrade]. *)
    let ws_get path handler routes =
      add_kind Exact
        ~access:(Route_access.Self_authenticated Route_access.Websocket_upgrade)
        ~path ~methods:[`GET] ~handler:(Ws handler) routes
  end

  let starts_with_prefix ~prefix ~plen target target_len =
    if plen > target_len then false
    else
      let rec loop i =
        if i = plen then true
        else if String.unsafe_get prefix i = String.unsafe_get target i then
          loop (i + 1)
        else false
      in
      loop 0

  let resolve_prefix routes req_path =
    let req_len = String.length req_path in
    let rec loop = function
      | [] -> None
      | route :: rest ->
        let plen = String.length route.path in
        if starts_with_prefix ~prefix:route.path ~plen req_path req_len then
          Some route
        else loop rest
    in
    loop routes.prefix_routes

  let resolve router request =
    let req_path = Request.path request in
    let req_method = Request.method_ request in
    let unmatched () =
      if Hashtbl.mem router.exact_paths req_path then `Method_not_allowed else `Not_found
    in
    match request_routes router req_method with
    | Some routes -> (
        match Hashtbl.find_opt routes.exact_by_path req_path with
        | Some route -> `Matched route
        | None -> (
            match resolve_prefix routes req_path with
            | Some route -> `Matched route
            | None -> unmatched ()))
    | None -> unmatched ()

  let has_access router request access =
    match resolve router request with
    | `Matched route -> route.access = access
    | `Not_found -> false
    | `Method_not_allowed ->
      let path = Request.path request in
      let methods = Option.value ~default:[] (Hashtbl.find_opt router.exact_paths path) in
      List.exists (fun meth ->
        match method_routes router meth with
        | None -> false
        | Some routes ->
          Option.exists (fun route -> route.access = access)
            (Hashtbl.find_opt routes.exact_by_path path)) methods

  let dispatch router request reqd =
    match resolve router request with
    | `Matched route -> (
        match route.handler with
        | Owner handler | Serving handler -> handler request reqd
        | Ws handler -> handler ~upgrade:(Http_reqd.upgrade reqd) request reqd)
    | `Not_found -> Response.not_found reqd
    | `Method_not_allowed ->
        Response.method_not_allowed
          ~allow:(allowed_methods router (Request.path request))
          reqd
end
