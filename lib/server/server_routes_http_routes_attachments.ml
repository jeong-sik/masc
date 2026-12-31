open Server_utils
open Server_auth

module Http = Http_server_eio

let upload_permission = Masc_domain.CanBroadcast
let read_permission = Masc_domain.CanReadState
let immutable_cache_control = "private, max-age=31536000, immutable"
let multipart_overhead_bytes = 64 * 1024

type delivery =
  | Dashboard
  | Shared_read

let cache_control_of delivery ~playback =
  match delivery, playback with
  | Dashboard, false -> immutable_cache_control
  | Dashboard, true | Shared_read, _ -> "private, no-store"
;;

let cors_headers_of delivery request =
  match delivery with
  | Dashboard -> admitted_cors_headers request
  | Shared_read -> []
;;

let attachment_security_headers ?(playback = false) delivery ~etag ~disposition request =
  [ "x-content-type-options", "nosniff"
  ; "content-security-policy", "default-src 'none'; sandbox"
  ; "etag", Http.Response.effective_strong_tag_value etag
  ; "cache-control", cache_control_of delivery ~playback
  ; "content-disposition", disposition
  ]
  @ cors_headers_of delivery request
;;

let not_modified_headers delivery ~playback ~etag request =
  [ "etag", Http.Response.effective_strong_tag_value etag
  ; "cache-control", cache_control_of delivery ~playback
  ; "x-content-type-options", "nosniff"
  ]
  @ cors_headers_of delivery request
;;

let has_non_ascii s =
  let len = String.length s in
  let rec loop i =
    if i >= len
    then false
    else if Char.code s.[i] >= 0x80
    then true
    else loop (i + 1)
  in
  loop 0
;;

let is_rfc5987_attr_char = function
  | 'A' .. 'Z'
  | 'a' .. 'z'
  | '0' .. '9'
  | '!' | '#' | '$' | '&' | '+' | '-' | '.' | '^' | '_' | '`' | '|' | '~' -> true
  | _ -> false
;;

let rfc5987_pct_encode s =
  let buf = Buffer.create (String.length s * 3) in
  String.iter
    (fun c ->
       if is_rfc5987_attr_char c
       then Buffer.add_char buf c
       else Buffer.add_string buf (Printf.sprintf "%%%02X" (Char.code c)))
    s;
  Buffer.contents buf
;;

let ascii_fallback_filename ~fallback_name fname =
  let buf = Buffer.create (String.length fname) in
  let prev_underscore = ref false in
  String.iter
    (fun c ->
       let code = Char.code c in
       if code >= 0x20
          && code <= 0x7e
          && c <> '"'
          && c <> '\''
          && c <> ';'
          && c <> '/'
          && c <> '\\'
       then (
         Buffer.add_char buf c;
         prev_underscore := c = '_')
       else if not !prev_underscore
       then (
         Buffer.add_char buf '_';
         prev_underscore := true))
    fname;
  let candidate = String.trim (Buffer.contents buf) in
  let stem =
    match String.rindex_opt candidate '.' with
    | Some idx -> String.sub candidate 0 idx
    | None -> candidate
  in
  let has_ascii_alnum s =
    let len = String.length s in
    let rec loop i =
      if i >= len
      then false
      else (
        match s.[i] with
        | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
        | _ -> loop (i + 1))
    in
    loop 0
  in
  if has_ascii_alnum stem then candidate else fallback_name
;;

let format_content_disposition ~download ~fallback_name fname =
  let disp = if download then "attachment" else "inline" in
  if has_non_ascii fname
  then (
    let ascii_name = ascii_fallback_filename ~fallback_name fname in
    let encoded = rfc5987_pct_encode fname in
    Printf.sprintf "%s; filename=\"%s\"; filename*=UTF-8''%s" disp ascii_name encoded)
  else Printf.sprintf "%s; filename=\"%s\"" disp fname
;;

let content_disposition_of ~download ~(meta : Attachment_store.meta) =
  let ext =
    match meta.content with
    | Attachment_store.Known mime -> Attachment_store.extension_of_mime mime
    | Attachment_store.Opaque_binary -> ".bin"
  in
  let fallback_name = meta.id ^ ext in
  let fname =
    match Option.bind meta.filename Attachment_store.sanitize_filename with
    | Some f -> f
    | None -> fallback_name
  in
  format_content_disposition ~download ~fallback_name fname
;;

let pdf_content_disposition_of
      ~download
      ~(format : Document_format.t)
      ~(meta : Attachment_store.meta)
  =
  let fallback_orig =
    meta.id ^ Attachment_store.extension_of_mime (Attachment_store.Document format)
  in
  let orig_fname =
    match Option.bind meta.filename Attachment_store.sanitize_filename with
    | Some f -> f
    | None -> fallback_orig
  in
  let pdf_fname =
    if String.ends_with ~suffix:".pdf" (String.lowercase_ascii orig_fname)
    then orig_fname
    else orig_fname ^ ".pdf"
  in
  format_content_disposition ~download ~fallback_name:(meta.id ^ ".pdf") pdf_fname
;;

(* --- Multipart/form-data parser (RFC 7578) --- *)

type multipart_file =
  { data : string
  ; filename : string option
  ; content_type : string option
  }

let unquote_param value =
  let s = String.trim value in
  let len = String.length s in
  if len >= 2 && s.[0] = '"' && s.[len - 1] = '"'
  then String.sub s 1 (len - 2)
  else s
;;

let extract_boundary content_type =
  let parts = String.split_on_char ';' content_type in
  match parts with
  | [] -> None
  | media :: params ->
    if not (String.equal (String.lowercase_ascii (String.trim media)) "multipart/form-data")
    then None
    else
      List.find_map
        (fun param ->
           match String.index_opt param '=' with
           | None -> None
           | Some eq ->
             let k = String.lowercase_ascii (String.trim (String.sub param 0 eq)) in
             if String.equal k "boundary"
             then (
               let v =
                 unquote_param
                   (String.sub param (eq + 1) (String.length param - eq - 1))
               in
               if String.equal v "" then None else Some v)
             else None)
        params
;;

let find_sub ~needle ~haystack ~from =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0
  then Some from
  else if from < 0 || from + nlen > hlen
  then None
  else (
    let rec loop i =
      if i + nlen > hlen
      then None
      else (
        let rec eq j =
          if j >= nlen
          then true
          else if haystack.[i + j] = needle.[j]
          then eq (j + 1)
          else false
        in
        if eq 0 then Some i else loop (i + 1))
    in
    loop from)
;;

let split_headers_and_body part =
  match find_sub ~needle:"\r\n\r\n" ~haystack:part ~from:0 with
  | Some i ->
    Some (String.sub part 0 i, String.sub part (i + 4) (String.length part - i - 4))
  | None ->
    (match find_sub ~needle:"\n\n" ~haystack:part ~from:0 with
     | Some i ->
       Some (String.sub part 0 i, String.sub part (i + 2) (String.length part - i - 2))
     | None -> None)
;;

let parse_part_headers raw =
  let lines =
    String.split_on_char '\n' raw
    |> List.map (fun l ->
      let len = String.length l in
      if len > 0 && l.[len - 1] = '\r' then String.sub l 0 (len - 1) else l)
  in
  List.filter_map
    (fun line ->
       match String.index_opt line ':' with
       | None -> None
       | Some idx ->
         let k = String.lowercase_ascii (String.trim (String.sub line 0 idx)) in
         let v = String.trim (String.sub line (idx + 1) (String.length line - idx - 1)) in
         Some (k, v))
    lines
;;

let parse_disposition_params value =
  let segments = String.split_on_char ';' value in
  let find_param target =
    List.find_map
      (fun seg ->
         match String.index_opt seg '=' with
         | None -> None
         | Some eq ->
           let k = String.lowercase_ascii (String.trim (String.sub seg 0 eq)) in
           if String.equal k target
           then (
             let v =
               unquote_param (String.sub seg (eq + 1) (String.length seg - eq - 1))
             in
             Some v)
           else None)
      segments
  in
  find_param "name", find_param "filename"
;;

let strip_leading_crlf s =
  if String.starts_with ~prefix:"\r\n" s
  then String.sub s 2 (String.length s - 2)
  else if String.starts_with ~prefix:"\n" s
  then String.sub s 1 (String.length s - 1)
  else s
;;

let strip_trailing_crlf s =
  let len = String.length s in
  if len >= 2 && s.[len - 2] = '\r' && s.[len - 1] = '\n'
  then String.sub s 0 (len - 2)
  else if len >= 1 && s.[len - 1] = '\n'
  then String.sub s 0 (len - 1)
  else s
;;

let parse_multipart ~boundary body =
  let delim = "--" ^ boundary in
  let delim_len = String.length delim in
  match find_sub ~needle:delim ~haystack:body ~from:0 with
  | None -> Error "multipart boundary not found in request body"
  | Some first ->
    let rec collect pos acc =
      let after = pos + delim_len in
      if after + 2 <= String.length body && String.sub body after 2 = "--"
      then Ok (List.rev acc)
      else (
        let part_start =
          if after + 2 <= String.length body && String.sub body after 2 = "\r\n"
          then after + 2
          else if after + 1 <= String.length body && body.[after] = '\n'
          then after + 1
          else after
        in
        match find_sub ~needle:delim ~haystack:body ~from:part_start with
        | None -> Error "unterminated multipart body (missing closing boundary)"
        | Some next ->
          let raw_part =
            String.sub body part_start (next - part_start) |> strip_trailing_crlf
          in
          collect next (raw_part :: acc))
    in
    (match collect first [] with
     | Error _ as err -> err
     | Ok parts ->
       let file_part = ref None in
       let explicit_filename = ref None in
       List.iter
         (fun raw_part ->
            let part = strip_leading_crlf raw_part in
            match split_headers_and_body part with
            | None -> ()
            | Some (hdr_raw, part_body) ->
              let hdrs = parse_part_headers hdr_raw in
              (match List.assoc_opt "content-disposition" hdrs with
               | None -> ()
               | Some disp ->
                 let name_opt, fname_opt = parse_disposition_params disp in
                 (match name_opt with
                  | Some "file" ->
                    let ct = List.assoc_opt "content-type" hdrs in
                    file_part := Some (part_body, fname_opt, ct)
                  | Some "filename" -> explicit_filename := Some (String.trim part_body)
                  | Some _ | None -> ())))
         parts;
       (match !file_part with
        | None -> Error "multipart/form-data request missing 'file' part"
        | Some (data, fname_opt, content_type) ->
          let filename =
            match !explicit_filename with
            | Some f when not (String.equal f "") -> Some f
            | Some _ | None -> fname_opt
          in
          Ok { data; filename; content_type }))
;;

let error_body ~(code : Server_refusal.Code.t) ~message ~extra =
  `Assoc ([ "ok", `Bool false; Server_refusal.code_field code; "error", `String message ] @ extra)
;;

let respond_err ~status ~code ~message ?(extra = []) request reqd =
  respond_json_value_with_cors ~status request reqd (error_body ~code ~message ~extra)
;;

(* An error of serving stored bytes goes out with the headers of [delivery]. *)
let respond_serve_error delivery ~status ~code ~message request reqd =
  match delivery with
  | Dashboard -> respond_err ~status ~code ~message request reqd
  | Shared_read ->
    respond_no_store_json_value
      ~cors:[]
      ~status
      request
      reqd
      (error_body ~code ~message ~extra:[])
;;

let put_error_http = function
  | Attachment_store.Empty_payload ->
    ( `Bad_request
    , Server_refusal.Code.(Attachment Empty_upload)
    , Attachment_store.put_error_to_string Empty_payload
    , [] )
  | Attachment_store.Payload_too_large { actual; maximum } as err ->
    ( `Payload_too_large
    , Server_refusal.Code.(Attachment Payload_too_large)
    , Attachment_store.put_error_to_string err
    , [ "bytes", `Int actual; "maximum_bytes", `Int maximum ] )
  | Attachment_store.Forbidden_mime _ as err ->
    ( `Unsupported_media_type
    , Server_refusal.Code.(Attachment Forbidden_mime)
    , Attachment_store.put_error_to_string err
    , [] )
  | (Attachment_store.Stored_format_conflict | Unsupported_or_unknown_format _) as err ->
    ( `Unsupported_media_type
    , Server_refusal.Code.(Attachment Unsupported_format)
    , Attachment_store.put_error_to_string err
    , [] )
  | Attachment_store.Mime_mismatch _ as err ->
    ( `Unsupported_media_type
    , Server_refusal.Code.(Attachment Mime_mismatch)
    , Attachment_store.put_error_to_string err
    , [] )
  | Attachment_store.Encrypted_document _ as err ->
    ( `Unsupported_media_type
    , Server_refusal.Code.(Attachment Encrypted_document)
    , Attachment_store.put_error_to_string err
    , [] )
  | Attachment_store.Invalid_metadata _ as err ->
    ( `Internal_server_error
    , Server_refusal.Code.(Attachment Invalid_upload_metadata)
    , Attachment_store.put_error_to_string err
    , [] )
  | Attachment_store.Invalid_keeper_name _ as err ->
    ( `Bad_request
    , Server_refusal.Code.(Attachment Invalid_keeper)
    , Attachment_store.put_error_to_string err
    , [] )
  | Attachment_store.Store_io_failed _ as err ->
    ( `Internal_server_error
    , Server_refusal.Code.(Attachment Store_io_failed)
    , Attachment_store.put_error_to_string err
    , [] )
;;

let upload_identity request =
  match Httpun.Headers.get_multi request.Httpun.Request.headers "x-masc-upload-id" with
  | [] -> Ok []
  | [ id ] ->
    (match Random_id.parse_uuid_v7 id with
     | Ok value when String.equal id value -> Ok [ "upload_id", `String value ]
     | Ok _ | Error _ -> Error ())
  | _ :: _ :: _ -> Error ()
;;

let handle_upload state request reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  let max_upload =
    max (Attachment_store.max_bytes ()) (Attachment_store.max_video_bytes ())
  in
  let declared_len =
    Option.bind (Http.Request.header request "content-length") int_of_string_opt
  in
  let content_type_hdr = Http.Request.header request "content-type" in
  let is_multipart =
    match content_type_hdr with
    | Some ct -> Option.is_some (extract_boundary ct)
    | None -> false
  in
  let read_limit =
    if is_multipart then max_upload + multipart_overhead_bytes else max_upload
  in
  let created_by =
    match dashboard_actor_resolution_for_request request with
    | Authenticated_actor actor -> Ok actor
    | Anonymous_actor_hint _ -> Error (Attachment_store.Invalid_metadata Missing_creator)
  in
  Http.Request.read_body_async_with_limit
    reqd
    ~max_bytes:read_limit
    ~on_body:(fun raw_body ->
      let received = String.length raw_body in
      match upload_identity request, declared_len with
      | Error (), _ ->
        respond_err
          ~status:`Bad_request
          ~code:Server_refusal.Code.(Attachment Invalid_upload_id)
          ~message:"send a single canonical UUIDv7 in X-Masc-Upload-Id"
          request
          reqd
      | Ok _, Some declared when declared <> received ->
        respond_err
          ~status:`Bad_request
          ~code:Server_refusal.Code.(Attachment Truncated_upload)
          ~message:"upload ended before its Content-Length"
          ~extra:[ "declared_bytes", `Int declared; "received_bytes", `Int received ]
          request
          reqd
      | Ok identity, (Some _ | None) ->
        let header_filename () =
          Option.map Uri.pct_decode (Http.Request.header request "x-filename")
        in
        let extracted =
          match content_type_hdr with
          | Some ct ->
            (match extract_boundary ct with
             | Some boundary ->
               Result.map
                 (fun (mf : multipart_file) ->
                    ( mf.data
                    , mf.content_type
                    , (match mf.filename with
                       | Some _ as f -> f
                       | None -> header_filename ()) ))
                 (parse_multipart ~boundary raw_body)
             | None -> Ok (raw_body, Some ct, header_filename ()))
          | None -> Ok (raw_body, None, header_filename ())
        in
        (match extracted with
         | Error msg ->
           respond_err
             ~status:`Bad_request
             ~code:Server_refusal.Code.(Attachment Invalid_multipart)
             ~message:msg
             request
             reqd
         | Ok (bytes, declared_mime, filename) ->
           (* Public HTTP uploads ALWAYS enforce [User_upload] + [Durable],
              ignoring any untrusted client origin/retention/keeper headers. *)
           let result =
             let open Result.Syntax in
             let* created_by = created_by in
             Systhread_host.run ~label:__FUNCTION__ (fun () ->
               let store = Attachment_store.create ~base_path in
               Attachment_store.put
                 ?declared_mime
                 ?filename
                 ~origin:Attachment_store.User_upload
                 ~created_by
                 ~retention:Attachment_store.Durable
                 store
                 ~bytes)
           in
           (match result with
            | Ok meta ->
              respond_json_value_with_cors
                ~status:`Created
                request
                reqd
                (`Assoc
                   ([ "ok", `Bool true
                    ; "data", Attachment_store.meta_to_wire_json meta
                    ] @ identity))
            | Error err ->
              let status, code, message, extra = put_error_http err in
              respond_err ~status ~code ~message ~extra request reqd)))
    ~on_error:(function
      | Http.Request.Too_large maximum ->
        respond_err
          ~status:`Payload_too_large
          ~code:Server_refusal.Code.(Attachment Payload_too_large)
          ~message:"upload exceeds attachment size limit"
          ~extra:[ "maximum_bytes", `Int maximum ]
          request
          reqd
      | Http.Request.Internal exn ->
        Log.Misc.error "attachment upload body read failed: %s" (Printexc.to_string exn);
        respond_err
          ~status:`Internal_server_error
          ~code:Server_refusal.Code.(Attachment Upload_read_failed)
          ~message:"attachment upload failed"
          request
          reqd)
;;

type fetch_query =
  { download : bool
  ; poster : bool
  ; target_format : Attachment_store.target_format
  ; max_px : int option
  }

let parse_fetch_query (request : Httpun.Request.t) =
  let uri = Uri.of_string request.target in
  let download = Server_utils.bool_query_param request "download" ~default:false in
  let poster = Server_utils.bool_query_param request "poster" ~default:false in
  let format_res =
    match Uri.get_query_param uri "format" with
    | None | Some "" -> Ok Attachment_store.Native_format
    | Some raw ->
      (match String.lowercase_ascii (String.trim raw) with
       | "png" -> Ok Attachment_store.Force_png
       | other -> Error (Printf.sprintf "unsupported format %S (supported: png)" other))
  in
  let max_px_res =
    match Uri.get_query_param uri "max_px" with
    | None | Some "" -> Ok None
    | Some raw ->
      (match int_of_string_opt (String.trim raw) with
       | Some n when n > 0 ->
         Ok (Some (Attachment_store.quantize_thumb_px n))
       | Some _ | None ->
         Error (Printf.sprintf "invalid max_px %S (expected positive integer)" raw))
  in
  match format_res, max_px_res with
  | Ok target_format, Ok max_px -> Ok { download; poster; target_format; max_px }
  | Error msg, _ | _, Error msg -> Error msg
;;

let invalid_query message =
  ( `Bad_request
  , error_body ~code:Server_refusal.Code.(Attachment Invalid_query) ~message ~extra:[] )
;;

let etag_for_query ~(meta : Attachment_store.meta) (q : fetch_query) =
  let hex = Agent_core_sha256.to_hex meta.sha256 in
  let etag =
    if q.poster
       || (Attachment_store.media_kind_of_content meta.content = Attachment_store.Video
           && q.target_format = Attachment_store.Force_png)
    then Printf.sprintf "%s-poster-%d" hex (Option.value q.max_px ~default:640)
    else
      match q.target_format, q.max_px with
      | Attachment_store.Native_format, None -> hex
      | Attachment_store.Force_png, None -> hex ^ "-png"
      | Attachment_store.Native_format, Some px -> Printf.sprintf "%s-max%d" hex px
      | Attachment_store.Force_png, Some px -> Printf.sprintf "%s-max%d-png" hex px
  in
  if (q.poster || q.target_format = Attachment_store.Force_png)
     && meta.content = Attachment_store.Known Attachment_store.Image_gif
  then etag ^ "-gif-canvas"
  else etag
;;

type byte_range_outcome =
  | No_range
  | Satisfiable of
      { start_pos : int
      ; end_pos : int
      }
  | Unsatisfiable

(* The [Range] header read with {!Attachment_range}: a header that names no
   single range of the body is [Unsatisfiable], which answers HTTP 416. *)
let parse_byte_range ~total (request : Httpun.Request.t) =
  match Http.Request.header request "range" with
  | None -> No_range
  | Some value ->
    (match Attachment_range.of_header value with
     | None -> Unsatisfiable
     | Some range ->
       (match Attachment_range.resolve ~total range with
        | Attachment_range.Satisfiable { start_pos; end_pos } ->
          Satisfiable { start_pos; end_pos }
        | Attachment_range.Unsatisfiable -> Unsatisfiable))
;;

let respond_get_error delivery request reqd err =
  match err with
  | Attachment_store.Integrity_mismatch _
  | Attachment_store.Corrupt_metadata _
  | Attachment_store.Read_failed _ ->
    Log.Misc.error "attachment read failed: %s" (Attachment_store.get_error_to_string err);
    respond_serve_error
      delivery
      ~status:`Service_unavailable
      ~code:Server_refusal.Code.(Attachment Attachment_unreadable)
      ~message:"attachment unreadable"
      request
      reqd
;;

let authorize_http_read_meta ~store ~(meta : Attachment_store.meta) =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; state } ->
    Server_auth_context.may_read_attachment ~state ~caller store meta
  | None ->
    (match meta.retention with
     | Attachment_store.Durable -> Ok true
     | Attachment_store.Ephemeral _ -> Ok false)
;;

let respond_forbidden_ephemeral delivery request reqd =
  respond_serve_error
    delivery
    ~status:`Forbidden
    ~code:Server_refusal.Code.(Attachment Forbidden_ephemeral_scope)
    ~message:"ephemeral attachment belongs to another keeper"
    request
    reqd
;;

let systhread_blocking : Attachment_store.blocking_runner =
  { Attachment_store.run_blocking = (fun f -> Systhread_host.run ~label:__FUNCTION__ f) }
;;

(* A browser may start playback with bytes=0-. Reuse the transport's
   window for both protocols. Keep the existing fixed length and never
   read the next window until the peer has accepted the preceding one. *)
let range_window = Http_h2_stream.Response_body.(slice_bytes * slices_in_h2)

let send_range ~content_type ~headers ~length reqd (first : Attachment_store.range_chunk) =
  match first.next_chunk with
  | None ->
    Http.Response.bytes ~status:`Partial_content ~content_type ~headers first.chunk_data reqd
  | Some _ ->
    let module Writer = Http_reqd.Body_writer in
    let headers = Httpun.Headers.of_list
        ([ "content-type", content_type; "content-length", string_of_int length ]
         @ Http.Response.scoped_headers () @ headers) in
    let writer = Http_reqd.respond_with_streaming reqd
        (Httpun.Response.create ~headers `Partial_content) in
    let rec send (piece : Attachment_store.range_chunk) =
      if not (Writer.is_closed writer) then begin
        Writer.write_string writer piece.chunk_data;
        match piece.next_chunk with
        | None -> Writer.close writer
        | Some read ->
          let flushed, resolve = Eio.Promise.create () in
          Writer.flush writer (Eio.Promise.resolve resolve);
          match Eio.Promise.await flushed with
          | `Closed -> ()
          | `Written when Writer.is_closed writer -> ()
          | `Written ->
            match read () with
            | Ok next -> send next
            (* The head is already committed. Abort this response without
               closing a truncated body or trying to send a second head. *)
            | Error error ->
              Http_reqd.report_exn reqd (Failure (Attachment_store.get_error_to_string error))
      end
    in
    send first
;;

let serve_loaded_meta
      ~delivery
      ~may_read
      ~extra_headers
      ~store
      ~(meta : Attachment_store.meta)
      ~query
      request
      reqd
  =
  match may_read store meta with
  | Error err -> respond_get_error delivery request reqd err
  | Ok false -> respond_forbidden_ephemeral delivery request reqd
  | Ok true ->
    let etag = etag_for_query ~meta query in
    let is_raw_native =
      (not query.poster)
      && query.target_format = Attachment_store.Native_format
      && Option.is_none query.max_px
    in
    let playback = is_raw_native && not query.download &&
      (match Attachment_store.media_kind_of_content meta.content with
       | Attachment_store.Audio | Video -> true
       | Image | Document -> false)
    in
    if Http.Response.request_holds_tag ~etag request
    then
      Http.Response.not_modified
        ~headers:(not_modified_headers delivery ~playback ~etag request @ extra_headers)
        reqd
    else (
      let opaque = Attachment_store.is_opaque_binary meta in
      let force_download = query.download || opaque in
      let disposition = content_disposition_of ~download:force_download ~meta in
      let headers =
        attachment_security_headers ~playback delivery ~etag ~disposition request @ extra_headers
      in
      let content_type = Attachment_store.served_content_type meta in
      match is_raw_native, parse_byte_range ~total:meta.bytes request with
      | true, Satisfiable { start_pos; end_pos } ->
        let slice_len = end_pos - start_pos + 1 in
        let slice_res =
          Attachment_store.get_byte_range_chunks store ~sha256:meta.sha256
            ~start:start_pos ~length:slice_len ~chunk_bytes:range_window
        in
        (match slice_res with
         | Error err -> respond_get_error delivery request reqd err
         | Ok None ->
           respond_serve_error
             delivery
             ~status:`Not_found
             ~code:Server_refusal.Code.Not_found
             ~message:"attachment blob not found"
             request
             reqd
         | Ok (Some slice) ->
           let range_headers =
             ("content-range", Printf.sprintf "bytes %d-%d/%d" start_pos end_pos meta.bytes)
             :: ("accept-ranges", "bytes")
             :: headers
           in
           send_range ~content_type ~headers:range_headers ~length:slice_len reqd slice)
      | true, Unsatisfiable ->
        let unsat_headers =
          ("content-range", Printf.sprintf "bytes */%d" meta.bytes)
          :: ("accept-ranges", "bytes")
          :: headers
        in
        Http.Response.bytes
          ~status:(`Code 416)
          ~content_type:"text/plain; charset=utf-8"
          ~headers:unsat_headers
          ""
          reqd
      | true, No_range | false, (No_range | Satisfiable _ | Unsatisfiable) ->
        let raw_res =
          Systhread_host.run ~label:"attachment-bytes" (fun () ->
            Attachment_store.get_bytes_by_sha256 store ~sha256:meta.sha256)
        in
        (match raw_res with
         | Error err -> respond_get_error delivery request reqd err
         | Ok None ->
           respond_serve_error
             delivery
             ~status:`Not_found
             ~code:Server_refusal.Code.Not_found
             ~message:"attachment blob not found"
             request
             reqd
         | Ok (Some raw_bytes) ->
           let respond_derivative deriv_res =
             match deriv_res with
             | Ok (out_mime, out_bytes) ->
               Http.Response.bytes ~content_type:out_mime ~headers out_bytes reqd
             | Error (Attachment_store.Not_an_image _ as err) ->
               respond_serve_error
                 delivery
                 ~status:(`Code 422)
                 ~code:Server_refusal.Code.(Attachment Not_an_image)
                 ~message:(Attachment_store.derivative_error_to_string err)
                 request
                 reqd
             | Error (Attachment_store.Invalid_max_px _ as err) ->
               respond_serve_error
                 delivery
                 ~status:`Bad_request
                 ~code:Server_refusal.Code.(Attachment Invalid_max_px)
                 ~message:(Attachment_store.derivative_error_to_string err)
                 request
                 reqd
             | Error (Attachment_store.Transform_failed _ as err) ->
               Log.Misc.error
                 "attachment transform failed id=%s: %s"
                 meta.id
                 (Attachment_store.derivative_error_to_string err);
               respond_serve_error
                 delivery
                 ~status:`Internal_server_error
                 ~code:Server_refusal.Code.(Attachment Transform_failed)
                 ~message:"image transform failed"
                 request
                 reqd
           in
           if query.poster
           then
             (match Attachment_store.media_kind_of_content meta.content with
              | Attachment_store.Video ->
                respond_derivative
                  (Attachment_store.get_video_poster
                     ~blocking:systhread_blocking
                     ?max_px:query.max_px
                     store
                     ~meta
                     ~raw_bytes)
              | Attachment_store.Image ->
                respond_derivative
                  (Attachment_store.get_image_derivative
                     ~blocking:systhread_blocking
                     ?max_px:query.max_px
                     ~target_format:Attachment_store.Force_png
                     store
                     ~meta
                     ~raw_bytes)
              | Attachment_store.Audio | Attachment_store.Document ->
                respond_derivative
                  (Error
                     (Attachment_store.Not_an_image
                        (Attachment_store.mime_type_of_content meta.content))))
           else
             (match query.target_format, query.max_px with
              | Attachment_store.Native_format, None ->
                let ok_headers = ("accept-ranges", "bytes") :: headers in
                Http.Response.bytes ~content_type ~headers:ok_headers raw_bytes reqd
              | (Attachment_store.Force_png as target_format), max_px
              | (Attachment_store.Native_format as target_format), (Some _ as max_px) ->
                (* Disk I/O (cache checks, temp files, thumb save) is offloaded via
                   [systhread_blocking], while [Process_eio] runs directly on this
                   Eio fiber so [Eio.Switch.run] succeeds once [Process_eio.init] is
                   active. *)
                respond_derivative
                  (Attachment_store.get_image_derivative
                     ~blocking:systhread_blocking
                     ?max_px
                     ~target_format
                     store
                     ~meta
                     ~raw_bytes))))
;;

let serve_attachment_by_sha256 ~base_path ~sha256 request reqd =
  let handled = ref true in
  Server_auth_gate_wrappers.with_human_member
    reqd
    ~on_member:(fun caller authz_state ->
      let store = Attachment_store.create ~base_path in
      let meta_res =
        Systhread_host.run ~label:__FUNCTION__ (fun () ->
          Attachment_store.get_meta_by_sha256 store ~sha256)
      in
      match meta_res with
      | Ok None -> handled := false
      | Error err -> respond_get_error Dashboard request reqd err
      | Ok (Some meta) ->
        (match parse_fetch_query request with
         | Error msg ->
           let status, body = invalid_query msg in
           respond_json_value_with_cors ~status request reqd body
         | Ok query ->
           let may_read =
             Server_auth_context.may_read_attachment ~state:authz_state ~caller
           in
           serve_loaded_meta
             ~delivery:Dashboard
             ~may_read
             ~extra_headers:[ "vary", "Cookie"; "vary", "Authorization" ]
             ~store
             ~meta
             ~query
             request
             reqd));
  !handled
;;

(* --- Document rendition HTTP routes (RFC §3.4) --------------------------- *)

let rendition_cache_control = "private, no-cache"

let rendition_security_headers ~extra_headers request =
  [ "x-content-type-options", "nosniff"
  ; "content-security-policy", "default-src 'none'; sandbox"
  ]
  @ admitted_cors_headers request
  @ extra_headers
;;

let respond_rendition_not_modified ~etag ~extra_headers request reqd =
  let headers =
    ("etag", Http.Response.effective_strong_tag_value etag)
    :: ("cache-control", rendition_cache_control)
    :: rendition_security_headers ~extra_headers request
  in
  Http.Response.not_modified ~headers reqd
;;

let respond_rendition_json ~status ~cache_control ?etag ~extra_headers request reqd body =
  let etag_headers =
    match etag with
    | Some tag -> [ "etag", Http.Response.effective_strong_tag_value tag ]
    | None -> []
  in
  let headers =
    etag_headers
    @ [ "cache-control", cache_control ]
    @ rendition_security_headers ~extra_headers request
  in
  Http.Response.bytes
    ~status
    ~content_type:Http.Response.json_content_type
    ~headers
    (Yojson.Safe.to_string body)
    reqd
;;

let respond_rendition_err
      ~status
      ?(cache_control = "no-store")
      ~code
      ~message
      ?(extra = [])
      ~extra_headers
      request
      reqd
  =
  respond_rendition_json
    ~status
    ~cache_control
    ~extra_headers
    request
    reqd
    (error_body ~code ~message ~extra)
;;

let document_format_of_meta (meta : Attachment_store.meta) : Document_format.t option =
  match meta.content with
  | Attachment_store.Known (Attachment_store.Document fmt) -> Some fmt
  | Attachment_store.Known
      ( Attachment_store.Text _
      | Attachment_store.Image_png
      | Attachment_store.Image_jpeg
      | Attachment_store.Image_webp
      | Attachment_store.Image_gif
      | Attachment_store.Audio_mpeg
      | Attachment_store.Audio_wav
      | Attachment_store.Audio_ogg
      | Attachment_store.Audio_midi
      | Attachment_store.Audio_mp4
      | Attachment_store.Audio_webm
      | Attachment_store.Video_mp4
      | Attachment_store.Video_webm
      | Attachment_store.Video_quicktime )
  | Attachment_store.Opaque_binary -> None
;;

let refusal_message = function
  | Document_renderer.Corrupt { evidence } ->
    if String.equal (String.trim evidence) ""
    then "document appears corrupt and could not be rendered"
    else "document appears corrupt: " ^ evidence
  | Document_renderer.Empty_document -> "document contains no renderable pages"
  | Document_renderer.Output_too_large { bytes } ->
    Printf.sprintf "rendered document output (%d bytes) exceeds maximum limit" bytes
;;

let unavailable_message = function
  | Document_renderer.Engine_unreachable (Lane_addon_lifecycle.Unreachable detail) ->
    "container engine unreachable: " ^ detail
  | Document_renderer.Engine_unreachable (Lane_addon_lifecycle.Identity_unreadable detail) ->
    "container engine identity unreadable: " ^ detail
  | Document_renderer.Image_missing ->
    "document renderer image is not installed; run `masc document-renderer-setup`"
  | Document_renderer.Spawn_failed detail -> "document renderer spawn failed: " ^ detail
  | Document_renderer.Timed_out -> "document rendering timed out"
  | Document_renderer.Output_invalid detail ->
    "document renderer returned invalid output: " ^ detail
  | Document_renderer.Cancelled -> "document rendering was cancelled"
;;

let respond_rendition_get_error ~extra_headers request reqd err =
  match err with
  | Attachment_store.Integrity_mismatch _
  | Attachment_store.Corrupt_metadata _
  | Attachment_store.Read_failed _ ->
    Log.Misc.error "attachment read failed: %s" (Attachment_store.get_error_to_string err);
    respond_rendition_err
      ~status:`Service_unavailable
      ~code:Server_refusal.Code.(Attachment Attachment_unreadable)
      ~message:"attachment unreadable"
      ~extra_headers
      request
      reqd
;;

let with_loaded_document
      ~may_read
      ~extra_headers
      ~base_path
      ~raw_id
      request
      reqd
      k
  =
  match Attachment_store.parse_id raw_id with
  | Error msg ->
    respond_rendition_err
      ~status:`Bad_request
      ~code:Server_refusal.Code.(Attachment Invalid_id)
      ~message:msg
      ~extra_headers
      request
      reqd
  | Ok sha256 ->
    let store = Attachment_store.create ~base_path in
    let meta_res =
      Systhread_host.run ~label:"attachment-document-meta" (fun () ->
        Attachment_store.get_meta_by_sha256 store ~sha256)
    in
    (match meta_res with
     | Error err -> respond_rendition_get_error ~extra_headers request reqd err
     | Ok None ->
       respond_rendition_err
         ~status:`Not_found
         ~code:Server_refusal.Code.Not_found
         ~message:"attachment not found"
         ~extra_headers
         request
         reqd
     | Ok (Some meta) ->
       match may_read store meta with
       | Error err -> respond_rendition_get_error ~extra_headers request reqd err
       | Ok false ->
         respond_rendition_err
           ~status:`Forbidden
           ~code:Server_refusal.Code.(Attachment Forbidden_ephemeral_scope)
           ~message:"ephemeral attachment belongs to another keeper"
           ~extra_headers
           request
           reqd
       | Ok true ->
         match document_format_of_meta meta with
         | None ->
           respond_rendition_err
             ~status:`Unsupported_media_type
             ~code:Server_refusal.Code.(Attachment Not_a_document)
             ~message:"attachment is not a supported document format"
             ~extra_headers
             request
             reqd
         | Some format ->
           let raw_res =
             Systhread_host.run ~label:"attachment-document-bytes" (fun () ->
               Attachment_store.get_bytes_by_sha256 store ~sha256:meta.sha256)
           in
           (match raw_res with
            | Error err -> respond_rendition_get_error ~extra_headers request reqd err
            | Ok None ->
              respond_rendition_err
                ~status:`Not_found
                ~code:Server_refusal.Code.Not_found
                ~message:"attachment blob not found"
                ~extra_headers
                request
                reqd
            | Ok (Some source_bytes) ->
              k ~store ~meta ~format ~source_bytes))
;;

let resolve_once (runner : Document_renderer.runner) =
  let cached = ref None in
  let resolve () =
    match !cached with
    | Some res -> res
    | None ->
      let res = runner.resolve_renderer () in
      cached := Some res;
      res
  in
  resolve, { runner with Document_renderer.resolve_renderer = resolve }
;;

let serve_document_rendition
      ?runner
      ~may_read
      ~extra_headers
      ~base_path
      ~raw_id
      request
      reqd
  =
  with_loaded_document
    ~may_read
    ~extra_headers
    ~base_path
    ~raw_id
    request
    reqd
    (fun ~store:_ ~meta ~format ~source_bytes ->
       let effective_runner =
         match runner with
         | Some r -> r
         | None -> Document_renderer.default_docker_runner ()
       in
       let resolve_cached, wrapped_runner = resolve_once effective_runner in
       let outcome =
         Document_renderer.ensure_rendition
           ~runner:wrapped_runner
           ~base_path
           ~source_sha256:meta.sha256
           ~format
           ~source_bytes
           ()
       in
       let body =
         `Assoc [ "ok", `Bool true; "data", Document_renderer.outcome_to_json outcome ]
       in
       match outcome with
       | Document_renderer.Rendered r ->
         let body_str = Yojson.Safe.to_string body in
         let content_digest = Agent_core_sha256.digest_string body_str in
         let etag =
           Document_renderer.rendition_etag ~renderer:r.renderer ~content_digest
         in
         if Http.Response.request_holds_tag ~etag request
         then respond_rendition_not_modified ~etag ~extra_headers request reqd
         else
           Http.Response.bytes
             ~status:`OK
             ~content_type:Http.Response.json_content_type
             ~headers:
               (("etag", Http.Response.effective_strong_tag_value etag)
                :: ("cache-control", rendition_cache_control)
                :: rendition_security_headers ~extra_headers request)
             body_str
             reqd
       | Document_renderer.Refused _ ->
         let body_str = Yojson.Safe.to_string body in
         let etag_opt =
           match resolve_cached () with
           | Ok renderer ->
             let content_digest = Agent_core_sha256.digest_string body_str in
             Some (Document_renderer.rendition_etag ~renderer ~content_digest)
           | Error _ -> None
         in
         (match etag_opt with
          | Some etag when Http.Response.request_holds_tag ~etag request ->
            respond_rendition_not_modified ~etag ~extra_headers request reqd
          | Some etag ->
            Http.Response.bytes
              ~status:`OK
              ~content_type:Http.Response.json_content_type
              ~headers:
                (("etag", Http.Response.effective_strong_tag_value etag)
                 :: ("cache-control", rendition_cache_control)
                 :: rendition_security_headers ~extra_headers request)
              body_str
              reqd
          | None ->
            Http.Response.bytes
              ~status:`OK
              ~content_type:Http.Response.json_content_type
              ~headers:
                (("cache-control", rendition_cache_control)
                 :: rendition_security_headers ~extra_headers request)
              body_str
              reqd)
       | Document_renderer.Unavailable _ ->
         respond_rendition_json
           ~status:`OK
           ~cache_control:"no-store"
           ~extra_headers
           request
           reqd
           body)
;;

let parse_page_index raw =
  match int_of_string_opt raw with
  | Some n when n >= 1 && String.equal (string_of_int n) raw -> Ok n
  | Some _ | None ->
    Error (Printf.sprintf "invalid page number %S (expected positive integer)" raw)
;;

let parse_max_px_query (request : Httpun.Request.t) =
  let uri = Uri.of_string request.target in
  match Uri.get_query_param uri "max_px" with
  | None | Some "" -> Ok None
  | Some raw ->
    (match int_of_string_opt (String.trim raw) with
     | Some n when n > 0 -> Ok (Some (Attachment_store.quantize_thumb_px n))
     | Some _ | None ->
       Error (Printf.sprintf "invalid max_px %S (expected positive integer)" raw))
;;

let parse_download_flag request =
  Server_utils.bool_query_param request "download" ~default:false
;;

let serve_document_page
      ?runner
      ~may_read
      ~extra_headers
      ~base_path
      ~raw_id
      ~raw_page
      request
      reqd
  =
  match parse_page_index raw_page with
  | Error msg ->
    respond_rendition_err
      ~status:`Bad_request
      ~code:Server_refusal.Code.(Attachment Invalid_page_number)
      ~message:msg
      ~extra_headers
      request
      reqd
  | Ok page ->
    (match parse_max_px_query request with
     | Error msg ->
       respond_rendition_err
         ~status:`Bad_request
         ~code:Server_refusal.Code.(Attachment Invalid_query)
         ~message:msg
         ~extra_headers
         request
         reqd
     | Ok max_px ->
       with_loaded_document
         ~may_read
         ~extra_headers
         ~base_path
         ~raw_id
         request
         reqd
         (fun ~store ~meta ~format ~source_bytes ->
            match
              Document_renderer.get_page_png
                ?runner
                ~base_path
                ~source_sha256:meta.sha256
                ~format
                ~source_bytes
                ~page
                ()
            with
            | Error (Document_renderer.Page_out_of_range { page; page_count }) ->
              respond_rendition_err
                ~status:`Not_found
                ~cache_control:rendition_cache_control
                ~code:Server_refusal.Code.(Attachment Page_out_of_range)
                ~message:
                  (Printf.sprintf
                     "page %d is out of range (document has %d pages)"
                     page
                     page_count)
                ~extra:[ "page", `Int page; "page_count", `Int page_count ]
                ~extra_headers
                request
                reqd
            | Error (Document_renderer.Page_refused refusal) ->
              respond_rendition_err
                ~status:(`Code 422)
                ~cache_control:rendition_cache_control
                ~code:Server_refusal.Code.(Draft Document_refused)
                ~message:(refusal_message refusal)
                ~extra:[ "refusal", Document_renderer.refusal_to_json refusal ]
                ~extra_headers
                request
                reqd
            | Error (Document_renderer.Page_unavailable unavailable) ->
              respond_rendition_err
                ~status:`Service_unavailable
                ~cache_control:"no-store"
                ~code:Server_refusal.Code.(Attachment Document_renderer_unavailable)
                ~message:(unavailable_message unavailable)
                ~extra:[ "unavailable", Document_renderer.unavailable_to_json unavailable ]
                ~extra_headers
                request
                reqd
            | Ok (png_bytes, png_sha256, renderer) ->
              let derived =
                match max_px with
                | None -> Ok ("image/png", png_bytes, png_sha256)
                | Some px ->
                  (match
                     Document_renderer.page_scaled_cache_path
                       ~base_path
                       ~source_sha256:meta.sha256
                       ~renderer
                       ~page
                       ~max_px:px
                   with
                   | Error msg -> Error (Attachment_store.Transform_failed msg)
                   | Ok cache_path ->
                     (match
                        Attachment_store.resize_png_to_cache_path
                          ~blocking:systhread_blocking
                          ~max_px:px
                          store
                          ~cache_path
                          ~png_bytes
                      with
                      | Ok out_bytes ->
                        let digest =
                          if String.equal out_bytes png_bytes
                          then png_sha256
                          else Agent_core_sha256.digest_string out_bytes
                        in
                        Ok ("image/png", out_bytes, digest)
                      | Error err -> Error err))
              in
              (match derived with
               | Error (Attachment_store.Not_an_image _ as err) ->
                 respond_rendition_err
                   ~status:(`Code 422)
                   ~code:Server_refusal.Code.(Attachment Not_an_image)
                   ~message:(Attachment_store.derivative_error_to_string err)
                   ~extra_headers
                   request
                   reqd
               | Error (Attachment_store.Invalid_max_px _ as err) ->
                 respond_rendition_err
                   ~status:`Bad_request
                   ~code:Server_refusal.Code.(Attachment Invalid_max_px)
                   ~message:(Attachment_store.derivative_error_to_string err)
                   ~extra_headers
                   request
                   reqd
               | Error (Attachment_store.Transform_failed _ as err) ->
                 Log.Misc.error
                   "document page downscale failed id=%s page=%d: %s"
                   meta.id
                   page
                   (Attachment_store.derivative_error_to_string err);
                 respond_rendition_err
                   ~status:`Internal_server_error
                   ~code:Server_refusal.Code.(Attachment Transform_failed)
                   ~message:"page image transform failed"
                   ~extra_headers
                   request
                   reqd
               | Ok (out_mime, out_bytes, content_digest) ->
                 let etag =
                   Document_renderer.rendition_etag ~renderer ~content_digest
                 in
                 if Http.Response.request_holds_tag ~etag request
                 then respond_rendition_not_modified ~etag ~extra_headers request reqd
                 else (
                   let disposition =
                     Printf.sprintf "inline; filename=\"page-%d.png\"" page
                   in
                   let headers =
                     ("etag", Http.Response.effective_strong_tag_value etag)
                     :: ("cache-control", rendition_cache_control)
                     :: ("content-disposition", disposition)
                     :: rendition_security_headers ~extra_headers request
                   in
                   Http.Response.bytes
                     ~status:`OK
                     ~content_type:out_mime
                     ~headers
                     out_bytes
                     reqd))))
;;

let serve_document_pdf
      ?runner
      ~may_read
      ~extra_headers
      ~base_path
      ~raw_id
      request
      reqd
  =
  let download = parse_download_flag request in
  with_loaded_document
    ~may_read
    ~extra_headers
    ~base_path
    ~raw_id
    request
    reqd
    (fun ~store:_ ~meta ~format ~source_bytes ->
       match
         Document_renderer.get_rendition_pdf
           ?runner
           ~base_path
           ~source_sha256:meta.sha256
           ~format
           ~source_bytes
           ()
       with
       | Error (Document_renderer.Pdf_refused refusal) ->
         respond_rendition_err
           ~status:(`Code 422)
           ~cache_control:rendition_cache_control
           ~code:Server_refusal.Code.(Draft Document_refused)
           ~message:(refusal_message refusal)
           ~extra:[ "refusal", Document_renderer.refusal_to_json refusal ]
           ~extra_headers
           request
           reqd
       | Error (Document_renderer.Pdf_unavailable unavailable) ->
         respond_rendition_err
           ~status:`Service_unavailable
           ~cache_control:"no-store"
           ~code:Server_refusal.Code.(Attachment Document_renderer_unavailable)
           ~message:(unavailable_message unavailable)
           ~extra:[ "unavailable", Document_renderer.unavailable_to_json unavailable ]
           ~extra_headers
           request
           reqd
       | Ok (pdf_bytes, pdf_sha256, renderer) ->
         let etag =
           Document_renderer.rendition_etag ~renderer ~content_digest:pdf_sha256
         in
         if Http.Response.request_holds_tag ~etag request
         then respond_rendition_not_modified ~etag ~extra_headers request reqd
         else (
           let disposition = pdf_content_disposition_of ~download ~format ~meta in
           let headers =
             ("etag", Http.Response.effective_strong_tag_value etag)
             :: ("cache-control", rendition_cache_control)
             :: ("content-disposition", disposition)
             :: rendition_security_headers ~extra_headers request
           in
           Http.Response.bytes
             ~status:`OK
             ~content_type:"application/pdf"
             ~headers
             pdf_bytes
             reqd))
;;

let serve_document_text
      ?runner
      ~may_read
      ~extra_headers
      ~base_path
      ~raw_id
      request
      reqd
  =
  with_loaded_document
    ~may_read
    ~extra_headers
    ~base_path
    ~raw_id
    request
    reqd
    (fun ~store:_ ~meta ~format ~source_bytes ->
       match
         Document_renderer.get_extracted_text
           ?runner
           ~base_path
           ~source_sha256:meta.sha256
           ~format
           ~source_bytes
           ()
       with
       | Error Document_renderer.Pdf_uses_builtin_reader ->
         respond_rendition_err
           ~status:`Not_found
           ~cache_control:rendition_cache_control
           ~code:Server_refusal.Code.(Attachment Pdf_text_not_served)
           ~message:
             "PDF text is read through the builtin PDF reader, not the rendition text route"
           ~extra_headers
           request
           reqd
       | Error (Document_renderer.Text_refused refusal) ->
         respond_rendition_err
           ~status:(`Code 422)
           ~cache_control:rendition_cache_control
           ~code:Server_refusal.Code.(Draft Document_refused)
           ~message:(refusal_message refusal)
           ~extra:[ "refusal", Document_renderer.refusal_to_json refusal ]
           ~extra_headers
           request
           reqd
       | Error (Document_renderer.Text_unavailable unavailable) ->
         respond_rendition_err
           ~status:`Service_unavailable
           ~cache_control:"no-store"
           ~code:Server_refusal.Code.(Attachment Document_renderer_unavailable)
           ~message:(unavailable_message unavailable)
           ~extra:[ "unavailable", Document_renderer.unavailable_to_json unavailable ]
           ~extra_headers
           request
           reqd
       | Ok (text_md, text_sha256, renderer) ->
         let etag =
           Document_renderer.rendition_etag ~renderer ~content_digest:text_sha256
         in
         if Http.Response.request_holds_tag ~etag request
         then respond_rendition_not_modified ~etag ~extra_headers request reqd
         else (
           let headers =
             ("etag", Http.Response.effective_strong_tag_value etag)
             :: ("cache-control", rendition_cache_control)
             :: rendition_security_headers ~extra_headers request
           in
           Http.Response.bytes
             ~status:`OK
             ~content_type:"text/markdown; charset=utf-8"
             ~headers
             text_md
             reqd))
;;

let serve_get_subpath_with_runner ?runner ~may_read ~extra_headers ~base_path request reqd =
  let path = Http.Request.path request in
  match extract_path_param ~prefix:Attachment_store.url_prefix path with
  | None ->
    respond_err
      ~status:`Bad_request
      ~code:Server_refusal.Code.(Attachment Missing_id)
      ~message:"attachment id required"
      request
      reqd
  | Some suffix ->
    (match String.split_on_char '/' suffix with
     | [ "limits" ] ->
       respond_json_value_with_cors
         ~status:`OK
         request
         reqd
         (`Assoc
            [ "ok", `Bool true
            ; ( "data"
              , `Assoc
                  [ "max_bytes", `Int (Attachment_store.max_bytes ())
                  ; "max_video_bytes", `Int (Attachment_store.max_video_bytes ())
                  ] )
            ])
     | [ raw_id; "meta" ] ->
       (match Attachment_store.parse_id raw_id with
        | Error msg ->
          respond_err
            ~status:`Bad_request
            ~code:Server_refusal.Code.(Attachment Invalid_id)
            ~message:msg
            request
            reqd
        | Ok sha256 ->
          let store = Attachment_store.create ~base_path in
          let meta_res =
            Systhread_host.run ~label:"attachment-meta-by-sha256" (fun () ->
              Attachment_store.get_meta_by_sha256 store ~sha256)
          in
          (match meta_res with
           | Error err -> respond_get_error Dashboard request reqd err
           | Ok None ->
             respond_err
               ~status:`Not_found
               ~code:Server_refusal.Code.Not_found
               ~message:"attachment not found"
               request
               reqd
           | Ok (Some meta) ->
             match may_read store meta with
             | Error err -> respond_get_error Dashboard request reqd err
             | Ok false -> respond_forbidden_ephemeral Dashboard request reqd
             | Ok true ->
               respond_json_value_with_cors
                 ~status:`OK
                 request
                 reqd
                 (`Assoc
                    [ "ok", `Bool true
                    ; "data", Attachment_store.meta_to_wire_json meta
                    ])))
     | [ raw_id; "rendition" ] ->
       serve_document_rendition
         ?runner
         ~may_read
         ~extra_headers
         ~base_path
         ~raw_id
         request
         reqd
     | [ raw_id; "pages"; raw_page ] ->
       serve_document_page
         ?runner
         ~may_read
         ~extra_headers
         ~base_path
         ~raw_id
         ~raw_page
         request
         reqd
     | [ raw_id; "rendition.pdf" ] ->
       serve_document_pdf
         ?runner
         ~may_read
         ~extra_headers
         ~base_path
         ~raw_id
         request
         reqd
     | [ raw_id; "text" ] ->
       serve_document_text
         ?runner
         ~may_read
         ~extra_headers
         ~base_path
         ~raw_id
         request
         reqd
     | [ raw_id ] ->
       (match Attachment_store.parse_id raw_id with
        | Error msg ->
          respond_err
            ~status:`Bad_request
            ~code:Server_refusal.Code.(Attachment Invalid_id)
            ~message:msg
            request
            reqd
        | Ok sha256 ->
          (match parse_fetch_query request with
           | Error msg ->
             let status, body = invalid_query msg in
             respond_json_value_with_cors ~status request reqd body
           | Ok query ->
             let store = Attachment_store.create ~base_path in
             let meta_res =
               Systhread_host.run ~label:"attachment-fetch-meta" (fun () ->
                 Attachment_store.get_meta_by_sha256 store ~sha256)
             in
             (match meta_res with
              | Error err -> respond_get_error Dashboard request reqd err
              | Ok None ->
                respond_err
                  ~status:`Not_found
                  ~code:Server_refusal.Code.Not_found
                  ~message:"attachment not found"
                  request
                  reqd
              | Ok (Some meta) ->
                serve_loaded_meta
                  ~delivery:Dashboard
                  ~may_read
                  ~extra_headers
                  ~store
                  ~meta
                  ~query
                  request
                  reqd)))
     | _ ->
       respond_err
         ~status:`Not_found
         ~code:Server_refusal.Code.Not_found
         ~message:"unknown attachment route"
         request
         reqd)
;;

let serve_get_subpath ~may_read ~extra_headers ~base_path request reqd =
  serve_get_subpath_with_runner ~may_read ~extra_headers ~base_path request reqd
;;

let handle_get_subpath state request reqd =
  let base_path = (Mcp_server.workspace_config state).base_path in
  Server_auth_gate_wrappers.with_human_member
    reqd
    ~on_member:(fun caller authz_state ->
      let may_read = Server_auth_context.may_read_attachment ~state:authz_state ~caller in
      serve_get_subpath
        ~may_read
        ~extra_headers:[ "vary", "Cookie"; "vary", "Authorization" ]
        ~base_path
        request
        reqd)
;;

let add_routes router =
  router
  |> Server_route.post
       (Server_route.Permission upload_permission)
       "/api/v1/attachments"
       handle_upload
  |> Server_route.prefix_get
       (Server_route.Permission read_permission)
       Attachment_store.url_prefix
       handle_get_subpath
;;
