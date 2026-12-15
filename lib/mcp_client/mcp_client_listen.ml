module Wire = Mcp_transport_protocol
module Method = Mcp_protocol.Notifications
type filter = Wire.subscription_filter
type capabilities = { lists : filter; individual : bool }
let none = { lists = Wire.empty_subscription_filter; individual = false }

let field key = function
  | `Assoc fields ->
    (match List.filter_map (fun (k,v) -> if String.equal key k then Some v else None) fields with
     | [value] -> Some value
     | [] | _ :: _ :: _ -> None)
  | _ -> None

let offered result =
  let open Option.Syntax in
  let flag category name =
    (let* caps = field "capabilities" result in
     let* kind = field category caps in
     field name kind) = Some (`Bool true) in
  let changes kind = flag kind "listChanged" in
  { lists = { Wire.tools_list_changed = changes "tools"
            ; prompts_list_changed = changes "prompts"
            ; resources_list_changed = changes "resources"
            ; resource_subscriptions = [] }
  ; individual = flag "resources" "subscribe" }

let select caps ~resources =
  if caps.individual then
    { caps.lists with resource_subscriptions = List.sort_uniq String.compare resources }
  else caps.lists

type event =
  | Acknowledged of filter
  | Tools_changed
  | Prompts_changed
  | Resources_changed
  | Resource_updated of string

type ending =
  | Unsupported
  | Refused of int
  | Invalid_stream
  | Frame_too_large
  | Disconnected
  | Cancelled
  | Completed
  | Stopped

type transport = {
  stream :
    url:string ->
    headers:(string * string) list ->
    body:string ->
    on_response:(status:int -> headers:(string * string) list -> unit) ->
    on_chunk:(string -> unit) ->
    unit;
}

let http ~clock ~idle_timeout_sec =
  let stream ~url ~headers ~body ~on_response ~on_chunk =
    (* Headers decide whether to read at all. In particular, never buffer an
       error body or forward a peer's error message to an operator. *)
    ignore (Masc_http_client.request_stream ~retention:Masc_http_client.Pool.Discard_body
      ~clock ~idle_timeout_sec ~method_:`POST ~url ~headers ~body ~on_response ~on_chunk ())
  in
  { stream }

let subset ~(requested : filter) (agreed : filter) =
  (not agreed.tools_list_changed || requested.tools_list_changed)
  && (not agreed.prompts_list_changed || requested.prompts_list_changed)
  && (not agreed.resources_list_changed || requested.resources_list_changed)
  && List.compare_lengths agreed.resource_subscriptions requested.resource_subscriptions <= 0
  && List.compare_lengths agreed.resource_subscriptions
       (List.sort_uniq String.compare agreed.resource_subscriptions) = 0
  && List.for_all (fun uri -> List.mem uri requested.resource_subscriptions) agreed.resource_subscriptions

type phase = Opening | Live of filter | Closing

let run ~transport ~max_frame_bytes ~url ~headers ~body ~id ~requested ~on_closing ~on_event =
  let exception Stop in
  let ended = ref None in
  let stop reason = ended := Some reason; raise Stop in
  let require condition = if not condition then stop Invalid_stream in
  let decoder = Sse_wire.create_bounded_decoder ~max_frame_bytes in
  let started = ref false and phase = ref Opening in
  let on_response ~status ~headers =
    require (not !started);
    if status <> 200 then stop (Refused status);
    require (Wire.Http_negotiation.response_media headers = Some Event_stream);
    started := true
  in
  let expected = Result.get_ok (Wire.request_id_of_yojson (`Int id)) in
  let matches kind obj =
    match field kind obj with
    | None -> false
    | Some raw ->
      (match Wire.request_id_of_yojson raw with
       | Error _ -> false
       | Ok other -> Wire.request_id_equal expected other)
  in
  let get key obj = match field key obj with Some value -> value | None -> stop Invalid_stream in
  let tagged obj = matches Wire.subscription_id_meta_key (get "_meta" obj) in
  let emit event = if not (on_event event) then stop Stopped in
  let notification name params =
    require (tagged params);
    match !phase with
    | Opening ->
      require (String.equal name Wire.subscription_acknowledged);
      (match Wire.validate_subscription_filter_params (Some params) with
       | Error _ -> stop Invalid_stream
       | Ok agreed ->
         require (subset ~requested agreed);
         if agreed = Wire.empty_subscription_filter then stop Unsupported;
         phase := Live agreed;
         emit (Acknowledged agreed))
    | Closing -> stop Invalid_stream
    | Live agreed ->
      if name = Method.tools_list_changed && agreed.tools_list_changed then emit Tools_changed
      else if name = Method.resources_list_changed && agreed.resources_list_changed then emit Resources_changed
      else if name = Method.prompts_list_changed && agreed.prompts_list_changed then emit Prompts_changed
      else if name = Method.resources_updated then
        (match field "uri" params with
         | Some (`String uri) when List.mem uri agreed.resource_subscriptions -> emit (Resource_updated uri)
         | _ -> stop Invalid_stream)
      else if name = Method.cancelled && matches "requestId" params then (
        phase := Closing;
        on_closing ())
      else stop Invalid_stream
  in
  let receive (frame : Sse_wire.frame) =
    if frame.data <> "" then (
      require (String.is_valid_utf_8 frame.data);
      let json =
        try Yojson.Safe.from_string frame.data with Yojson.Json_error _ | Stack_overflow -> stop Invalid_stream in
      require (Wire.is_jsonrpc_v2 json && Wire.has_unique_jsonrpc_fields json && not (Wire.has_field "error" json));
      match field "method" json with
      | Some (`String name) ->
        require (not (Wire.has_field "id" json || Wire.has_field "result" json));
        notification name (get "params" json)
      | Some _ -> stop Invalid_stream
      | None ->
        require (!phase <> Opening && matches "id" json && not (Wire.has_field "params" json));
        let result = get "result" json in
        require (tagged result && field "resultType" result = Some (`String "complete"));
        stop Completed)
  in
  let on_chunk data =
    require (!started);
    if !ended <> None then raise Stop;
    try Sse_wire.iter decoder ~on_frame:receive data
    with Sse_wire.Frame_too_large -> stop Frame_too_large
  in
  (* A transport may wrap a consumer exception in an I/O error. Keep the
     exact terminal observation even when that occurs. *)
  (try transport.stream ~url ~headers ~body ~on_response ~on_chunk with Stop -> ());
  match !ended, !phase with
  | Some reason, _ -> reason
  | None, Closing -> Cancelled
  | None, (Opening | Live _) -> Disconnected
