module Receipt = Runtime_sample_receipt
module Sample = Runtime_token_sample
module Http = Masc_http_client

type outcome =
  | Executed of bool
  | Previously_submitted of Receipt.t
  | Interrupted of { receipt : Receipt.t; reason : string }

type stream = Awaiting_manifest | Receiving_rows | Ended of bool | Invalid

let parse_receipt id body =
  try Receipt.of_json ~expected:id (Yojson.Safe.from_string body)
  with Yojson.Json_error _ -> Error "The workspace returned an unreadable sample receipt."

let refusal (response : Http.response) =
  let reason =
    try match Yojson.Safe.from_string response.body with
      | `Assoc fields -> (match List.assoc_opt "error" fields with Some (`String detail) -> " " ^ detail | _ -> "")
      | _ -> ""
    with Yojson.Json_error _ -> "" in
  Printf.sprintf "The workspace returned HTTP %d for the sample.%s" response.status reason

let submit ~request_id ~request ~emit ~post ~lookup =
  let ( let* ) = Result.bind in
  let matching_receipt body =
    let* receipt = parse_receipt request_id body in
    if Receipt.matches_input receipt (Sample.input_digest request) then Ok receipt
    else Error "The workspace returned a receipt for different sample input." in
  let recover reason =
    match Result.bind (lookup request_id) matching_receipt with
    | Ok receipt -> Ok (Interrupted { receipt; reason })
    | Error detail -> Error (Printf.sprintf "%s Receipt lookup failed. %s" reason detail) in
  let decoder = Sse_wire.create_decoder () in
  let stream = ref Awaiting_manifest in
  let run_id = `String (Receipt.id_to_string request_id) in
  let exception Invalid_sample_stream in
  let invalid () = stream := Invalid; raise Invalid_sample_stream in
  let receive chunk =
    List.iter (fun (name, (frame : Sse_wire.frame)) ->
      let data = try Yojson.Safe.from_string frame.data with Yojson.Json_error _ -> invalid () in
      match name, data with
      | Some "sample", (`Assoc fields as row) when List.assoc_opt "run_id" fields = Some run_id ->
        (match !stream, List.assoc_opt "kind" fields, List.assoc_opt "status" fields with
         | Awaiting_manifest, Some (`String "manifest"), None -> stream := Receiving_rows
         | Receiving_rows, None, Some (`String _) -> ()
         | (Awaiting_manifest | Receiving_rows | Ended _ | Invalid), _, _ -> invalid ());
        emit row
      | Some "finished", `Bool success ->
        (match !stream with
         | Receiving_rows -> stream := Ended success
         | Awaiting_manifest | Ended _ | Invalid -> invalid ())
      | _ -> invalid ())
      (Sse_wire.feed_named decoder chunk) in
  let invalid_stream = Error "The workspace server returned an invalid sample stream." in
  let stream_end reason =
    match !stream with
    | Ended success -> Ok (Executed success)
    | Awaiting_manifest | Receiving_rows -> recover reason
    | Invalid -> invalid_stream in
  try
    let body = Yojson.Safe.to_string (Sample.to_json ~request_id request) in
    match post ~body ~on_chunk:receive with
    | Ok (Http.Pool.Streamed _) -> stream_end "The sample stream ended before its final event."
    | Ok (Buffered { status = 303; body; _ }) ->
      Result.map (fun receipt -> Previously_submitted receipt) (matching_receipt body)
    | Ok (Buffered response) when response.status >= 500 && response.status < 600 ->
      recover (refusal response)
    | Ok (Buffered response) -> Error (refusal response)
    | Error (Http.Request_failed (Exchange_failed _ | Timed_out _ | Idle_timed_out _ | Body_limit_exceeded _) as failure) ->
      stream_end (Http.failure_to_string failure)
    | Error ((Http.Pool_unavailable | Request_failed (Connect_failed _ | Connect_held_back _ | Invalid_request _)) as failure) ->
      Error (Http.failure_to_string failure)
  with Invalid_sample_stream -> invalid_stream
