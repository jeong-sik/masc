module S = Mcp_protocol.Mcp_types

let text ?structured ?meta ~is_error text : S.tool_result =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = meta }

(* Generic_client issues integer ids. The sign makes min_int the widest.
   Stdio_transport writes compact JSON followed by a newline. *)
let widest_host_id = min_int

let bytes ?(id = Mcp_protocol.Jsonrpc.Int widest_host_id) result =
  let line = Mcp_protocol.Jsonrpc.make_response_json
    ~id ~result:(S.tool_result_to_yojson result) in
  String.length (Yojson.Safe.to_string line) + 1

let structured_overhead =
  let payload = `Null in
  let result : S.tool_result =
    { content = []; is_error = Some false; structured_content = Some payload; _meta = None } in
  bytes result - String.length (Yojson.Safe.to_string payload)

let structured_payload_limit ~max_reply_bytes = max_reply_bytes - structured_overhead

let lane_prefix ~instance_id = instance_id ^ "/"
let observation_prefix ~instance_id seq = lane_prefix ~instance_id ^ string_of_int seq ^ "/"

(* The worker line and the retained observation are separate size limits.
   A quoted instance id adds its escaped size to each occurrence. *)
let observation_bytes ~instance_id ~seq ~encoded_bytes ~related_ids rows =
  let ( let* ) = Result.bind in
  let add left right =
    if left > Int64.sub Int64.max_int right
    then Error "namespaced observation size overflow"
    else Ok (Int64.add left right) in
  let escaped_bytes value =
    Int64.of_int (String.length (Yojson.Safe.to_string (`String value)) - 2) in
  let lane = escaped_bytes (lane_prefix ~instance_id) in
  let prefix = escaped_bytes (observation_prefix ~instance_id seq) in
  List.fold_left (fun total row ->
    let* total = total in
    let* total = add total lane in
    let* total = add total prefix in
    List.fold_left (fun total _ -> let* total = total in add total prefix)
      (Ok total) (related_ids row))
    (Ok (Int64.of_int encoded_bytes)) rows
