module Http = Masc_http_client

open Result.Syntax

type transport =
  { resolve : Uri.t -> (Eio.Net.Ipaddr.v4v6 list, Outbound_address.host_refusal) result
  ; send :
      resolved_addresses:Eio.Net.Ipaddr.v4v6 list ->
      max_body_bytes:int ->
      S3_sigv4.signed_request ->
      (Http.response, Http.failure) result
  ; now : unit -> Ptime.t option
  }

let http_method_of_s3 : S3_sigv4.http_method -> Http.Pool.http_method = function
  | S3_sigv4.GET -> `GET
  | S3_sigv4.PUT -> `PUT
  | S3_sigv4.HEAD -> `HEAD
  | S3_sigv4.DELETE -> `DELETE
;;

let default_timeout_sec = 30.0
let max_probe_body_bytes = 65_536
let max_list_page_body_bytes = 4 * 1024 * 1024
let max_list_pages = 20

let default_transport =
  { resolve =
      (fun uri ->
        match Eio_context.get_net_opt () with
        | None -> Error (Outbound_address.Resolver_failed "server network context unavailable")
        | Some net -> Outbound_address.resolve_allowed_host ~net uri)
  ; send =
      (fun ~resolved_addresses ~max_body_bytes (req : S3_sigv4.signed_request) ->
        match Eio_context.get_clock_opt () with
        | None -> Error Http.Pool_unavailable
        | Some clock ->
            let method_ = http_method_of_s3 req.method_ in
            let body =
              match req.method_ with
              | S3_sigv4.PUT -> Some req.body
              | S3_sigv4.GET | S3_sigv4.HEAD | S3_sigv4.DELETE -> None
            in
            (* Omit explicit Host so Piaf emits :authority on HTTP/2 (avoiding
               RFC 9113 PROTOCOL_ERROR on Cloudflare R2) and Pool.ensure_host_header
               handles non-default ports on HTTP/1.1. *)
            let headers =
              List.filter
                (fun (k, _) -> not (String.equal (String.lowercase_ascii k) "host"))
                req.headers
            in
            Http.request ~clock ~timeout_sec:default_timeout_sec
              ~max_body_bytes ~resolved_addresses ~path_encoding:`Unreserved
              ~method_ ~url:req.url
              ~headers ?body ())
  ; now = (fun () -> Ptime.of_float_s (Time_compat.now ()))
  }
;;

let transport_key : transport Eio.Fiber.key = Eio.Fiber.create_key ()

let current_transport () =
  match Eio.Fiber.get transport_key with
  | Some t -> t
  | None -> default_transport
;;

let with_transport t f = Eio.Fiber.with_binding transport_key t f

type probe_error =
  | Endpoint_refused of string
  | Auth_failed
  | Bucket_not_found
  | Connection_failed of string

type transfer_error =
  | Not_found
  | Too_large
  | Different_file
  | Publication_uncertain
  | Unavailable

type listing =
  { files : (string * int) list
  ; directories : string list
  ; unavailable : string list
  }

type put_receipt =
  { name : string
  ; bytes : int
  ; sha256 : string
  }

type dispatch_error =
  | Clock_invalid
  | Host_refused of Outbound_address.host_refusal
  | Empty_addresses
  | Transport_failure of Http.failure

let dispatch ~max_body_bytes build_request =
  let transport = current_transport () in
  match transport.now () with
  | None -> Error Clock_invalid
  | Some now ->
      let req = build_request ~now in
      match transport.resolve (Uri.of_string req.S3_sigv4.url) with
      | Error refusal ->
          (* Reads, writes and listings report only that the storage is
             unavailable, so the reason is kept here. *)
          Log.Keeper.warn "object storage endpoint not used: %s"
            (Outbound_address.host_refusal_to_string refusal);
          Error (Host_refused refusal)
      | Ok [] -> Error Empty_addresses
      | Ok resolved_addresses ->
          (match transport.send ~resolved_addresses ~max_body_bytes req with
           | Ok response -> Ok response
           | Error failure -> Error (Transport_failure failure))
;;

let probe_error_of_dispatch = function
  | Clock_invalid -> Connection_failed "system clock unavailable"
  | Empty_addresses -> Connection_failed "destination resolved to no admitted addresses"
  | Host_refused (Outbound_address.Resolver_failed detail) ->
      Connection_failed ("DNS resolution failed: " ^ detail)
  | Host_refused
      (Outbound_address.Refused_address (Public_address.Own_addresses_unread _ as unread)) ->
      Connection_failed (Public_address.refusal_to_string unread)
  | Host_refused
      ((Outbound_address.Missing_host | Local_host_name | No_address
       | Refused_address
           Public_address.(
             ( Loopback | Unspecified | Private_network | Shared_address_space
             | Link_local | Multicast | Reserved | This_computer | Attached_network ))
       | Non_ip_address) as refusal) ->
      Endpoint_refused (Outbound_address.host_refusal_to_string refusal)
  | Transport_failure Http.Pool_unavailable ->
      Connection_failed "HTTP client unavailable"
  | Transport_failure (Http.Request_failed reason) ->
      (match reason with
       | Http.Pool.Connect_failed _ -> Connection_failed "TCP/TLS connection could not be established"
       | Connect_held_back _ -> Connection_failed "connection temporarily held back after recent failure"
       | Timed_out _ | Idle_timed_out _ -> Connection_failed "request timed out"
       | Body_limit_exceeded { status; _ } ->
           Connection_failed (Printf.sprintf "unexpected oversized response (HTTP %d)" status)
       | Exchange_failed _ -> Connection_failed "HTTP exchange interrupted"
       | Invalid_request _ -> Connection_failed "HTTP client rejected request")
;;

let probe_error_of_http_status status body =
  let parsed_code =
    Option.map (fun (e : S3_sigv4.s3_error) -> e.code) (S3_sigv4.parse_error body)
  in
  match parsed_code with
  | Some ("InvalidAccessKeyId" | "SignatureDoesNotMatch" | "AccessDenied" | "AuthorizationHeaderMalformed") ->
      Auth_failed
  | Some "NoSuchBucket" -> Bucket_not_found
  | Some code -> Connection_failed (Printf.sprintf "HTTP %d (%s)" status code)
  | None ->
      if status = 401 || status = 403 then Auth_failed
      else if status = 404 then Bucket_not_found
      else Connection_failed (Printf.sprintf "HTTP %d" status)
;;

let probe ~config ~credentials () =
  let prefix = S3_sigv4.directory_prefix config ~directory:[] in
  match
    dispatch ~max_body_bytes:max_probe_body_bytes (fun ~now ->
      S3_sigv4.build_list_objects_v2
        ~now ~config ~credentials ~prefix ~delimiter:"/" ~max_keys:1 ())
  with
  | Error err -> Error (probe_error_of_dispatch err)
  | Ok resp when resp.status = 200 ->
      (match S3_sigv4.parse_list_objects_v2 resp.body with
       | Ok _ -> Ok ()
       | Error _ -> Error (Connection_failed "endpoint returned HTTP 200 without a valid S3 ListBucketResult XML response"))
  | Ok resp -> Error (probe_error_of_http_status resp.status resp.body)
;;

let strip_prefix ~prefix s =
  if prefix = "" then Some s
  else if String.starts_with ~prefix s then
    Some (String.sub s (String.length prefix) (String.length s - String.length prefix))
  else None
;;

let list_directory ~config ~credentials ~directory ~max_bytes ~valid_leaf () =
  let dir_prefix = S3_sigv4.directory_prefix config ~directory in
  let seen_tokens = Hashtbl.create 8 in
  let files_tbl = Hashtbl.create 32 in
  let dirs_tbl = Hashtbl.create 16 in
  let unavail_tbl = Hashtbl.create 16 in
  let rec fetch_page page continuation_token =
    if page > max_list_pages then Error Unavailable
    else
      match
        dispatch ~max_body_bytes:max_list_page_body_bytes (fun ~now ->
          S3_sigv4.build_list_objects_v2
            ~now ~config ~credentials ~prefix:dir_prefix ~delimiter:"/"
            ~max_keys:1000 ?continuation_token ())
      with
      | Error _ -> Error Unavailable
      | Ok resp when resp.status <> 200 -> Error Unavailable
      | Ok resp ->
          (match S3_sigv4.parse_list_objects_v2 resp.body with
           | Error _ -> Error Unavailable
           | Ok parsed ->
               List.iter (fun (entry : S3_sigv4.list_entry) ->
                 match strip_prefix ~prefix:dir_prefix entry.key with
                 | None | Some "" -> ()
                 | Some rel ->
                     if not (String.contains rel '/') && valid_leaf rel then (
                       if entry.size <= max_bytes then (
                         Hashtbl.remove unavail_tbl rel;
                         Hashtbl.replace files_tbl rel entry.size)
                       else (
                         Hashtbl.remove files_tbl rel;
                         Hashtbl.replace unavail_tbl rel ())))
                 parsed.objects;
               List.iter (fun raw_prefix ->
                 match strip_prefix ~prefix:dir_prefix raw_prefix with
                 | None | Some "" -> ()
                 | Some rel ->
                     let name =
                       if String.ends_with ~suffix:"/" rel
                       then String.sub rel 0 (String.length rel - 1)
                       else rel
                     in
                     if name <> "" && not (String.contains name '/') && valid_leaf name then
                       Hashtbl.replace dirs_tbl name ())
                 parsed.common_prefixes;
               if not parsed.is_truncated then Ok ()
               else
                 match parsed.next_continuation_token with
                 | None -> Error Unavailable
                 | Some tok ->
                     if Hashtbl.mem seen_tokens tok then Error Unavailable
                     else (
                       Hashtbl.add seen_tokens tok ();
                       fetch_page (page + 1) (Some tok)))
  in
  let* () = fetch_page 1 None in
  let files =
    Hashtbl.fold (fun k v acc -> (k, v) :: acc) files_tbl []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
  in
  let directories =
    Hashtbl.fold (fun k () acc -> k :: acc) dirs_tbl []
    |> List.sort String.compare
  in
  let unavailable =
    Hashtbl.fold (fun k () acc -> k :: acc) unavail_tbl []
    |> List.sort String.compare
  in
  Ok { files; directories; unavailable }
;;

let get_object ~config ~credentials ~directory ~name ~max_bytes () =
  if max_bytes < 0 then Error Too_large
  else
    let key = S3_sigv4.object_key config ~directory ~name in
    let limit = if max_bytes >= max_int - 1 then max_int else max_bytes + 1 in
    match
      dispatch ~max_body_bytes:limit (fun ~now ->
        S3_sigv4.build_get_object ~now ~config ~credentials ~key ())
    with
    | Ok resp when resp.status = 200 ->
        if String.length resp.body > max_bytes then Error Too_large
        else Ok resp.body
    | Ok resp when resp.status = 404 -> Error Not_found
    | Ok _ -> Error Unavailable
    | Error (Transport_failure (Http.Request_failed (Http.Pool.Body_limit_exceeded { status = 200; _ }))) ->
        Error Too_large
    | Error (Transport_failure (Http.Request_failed (Http.Pool.Body_limit_exceeded { status = 404; _ }))) ->
        Error Not_found
    | Error
        (Clock_invalid
        | Host_refused _
        | Empty_addresses
        | Transport_failure
            (Http.Pool_unavailable
            | Http.Request_failed
                (Http.Pool.Connect_failed _
                | Connect_held_back _
                | Timed_out _
                | Idle_timed_out _
                | Body_limit_exceeded _
                | Exchange_failed _
                | Invalid_request _))) ->
        Error Unavailable
;;

let make_receipt ~name ~content =
  { name
  ; bytes = String.length content
  ; sha256 = Digestif.SHA256.(to_hex (digest_string content))
  }
;;

let put_object_exclusive ~config ~credentials ~directory ~name ~content () =
  let key = S3_sigv4.object_key config ~directory ~name in
  match
    dispatch ~max_body_bytes:max_probe_body_bytes (fun ~now ->
      S3_sigv4.build_put_object_exclusive ~now ~config ~credentials ~key ~body:content ())
  with
  | Ok resp when resp.status = 200 || resp.status = 201 ->
      Ok (make_receipt ~name ~content)
  | Ok resp when resp.status = 412 || resp.status = 409 ->
      (* Conditional create refused because the key already exists.
         Verify whether the existing object has identical bytes. *)
      (match get_object ~config ~credentials ~directory ~name ~max_bytes:(String.length content) () with
       | Ok existing when String.equal existing content -> Ok (make_receipt ~name ~content)
       | Ok _ | Error Too_large -> Error Different_file
       | Error (Not_found | Unavailable | Different_file | Publication_uncertain) ->
           Error Unavailable)
  | Ok _ -> Error Unavailable
  | Error (Transport_failure (Http.Request_failed (Http.Pool.Body_limit_exceeded { status; _ })))
    when status = 200 || status = 201 ->
      Ok (make_receipt ~name ~content)
  | Error (Transport_failure (Http.Request_failed (Http.Pool.Timed_out _ | Idle_timed_out _ | Exchange_failed _))) ->
      Error Publication_uncertain
  | Error (Clock_invalid | Host_refused _ | Empty_addresses
          | Transport_failure (Http.Pool_unavailable
            | Http.Request_failed (Http.Pool.Connect_failed _ | Connect_held_back _
                                  | Body_limit_exceeded _ | Invalid_request _))) ->
      Error Unavailable
;;
