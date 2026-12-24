(* A JSON answer prepared once and sent to many requests, on either transport.
   The body, its validator and its encodings are fixed when it is prepared, so a
   repeat read neither serializes, hashes nor compresses. *)

module Http = Http_server_eio

type prepared_http =
  { etag : string
  ; encoded : Http_response_payload.prepared
  }

let prepare_json_string raw =
  { etag = Http.Response.weak_etag_value raw
  ; encoded = Http_response_payload.prepare raw
  }

let prepare_json json = prepare_json_string (Yojson.Safe.to_string json)

let respond_prepared ?(extra_headers = []) ~request reqd { etag; encoded } =
  let accept_encoding =
    match request.Httpun.Request.meth, Httpun.Headers.get request.headers "if-none-match" with
    | (`GET | `HEAD), Some tag when Http.Response.client_tag_matches ~etag ~client_tag:tag ->
      (* json_lazy will send 304. Avoid forcing the first gzip for an empty response. *)
      None
    | _ ->
      Http_response_payload.accept_encoding_fields
        (Httpun.Headers.get_multi request.headers "accept-encoding")
  in
  let body, encoding_headers =
    Http_response_payload.select_prepared ~accept_encoding encoded
  in
  Http.Response.json_lazy ~compress:false ~request ~etag
    ~extra_headers:(encoding_headers @ extra_headers) (fun () -> body) reqd

let respond_prepared_status ~status ?(extra_headers = []) ~request reqd { etag = _; encoded } =
  let accept_encoding =
    Http_response_payload.accept_encoding_fields
      (Httpun.Headers.get_multi request.Httpun.Request.headers "accept-encoding")
  in
  let body, encoding_headers =
    Http_response_payload.select_prepared ~accept_encoding encoded
  in
  Http.Response.json ~status ~compress:false
    ~extra_headers:(encoding_headers @ extra_headers) ~request body reqd
