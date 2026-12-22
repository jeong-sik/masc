(* See responses_stream.mli for module rationale. *)

open Types
open Openai_stream_state

let responses_member_string_opt key json =
  let open Yojson.Safe.Util in
  json |> member key |> to_string_option
;;

let responses_member_int_opt key json =
  match Json_util.assoc_member_opt key json with
  | Some (`Int n) -> Some (Json_util.clamp_non_negative n)
  | Some (`Intlit s) ->
    Option.map Json_util.clamp_non_negative (int_of_string_opt s)
  | Some (`Null | `Bool _ | `Float _ | `String _ | `Assoc _ | `List _) | None -> None
;;

let responses_member_int_default key json =
  responses_member_int_opt key json |> Option.value ~default:0
;;

let responses_usage_of_response response =
  let open Yojson.Safe.Util in
  match response |> member "usage" with
  | `Assoc _ as usage ->
    let input_tokens = responses_member_int_default "input_tokens" usage in
    let output_tokens = responses_member_int_default "output_tokens" usage in
    let cache_creation_input_tokens, cache_read_input_tokens =
      match usage |> member "input_tokens_details" with
      | `Assoc _ as details ->
        ( responses_member_int_default "cache_write_tokens" details
        , responses_member_int_default "cached_tokens" details )
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> 0, 0
    in
    Some
      { input_tokens
      ; output_tokens
      ; cache_creation_input_tokens
      ; cache_read_input_tokens
      ; cost_usd = None
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let cache_write_breakdown_of_usage usage =
  let open Yojson.Safe.Util in
  (* [input_tokens_details] is optional: a usage object without it, or with
     it null, reports no cache write breakdown. [member] on a non-object
     raises, so the details object is matched before it is read. *)
  let ttl_details =
    match usage |> member "input_tokens_details" with
    | `Assoc _ as input_details -> input_details |> member "cache_write_tokens_details"
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> `Null
  in
  match ttl_details with
  | `Assoc _ as details ->
    let default_tokens = responses_member_int_opt "ttl_30m_tokens" details in
    let extended_tokens = responses_member_int_opt "ttl_12h_tokens" details in
    (match default_tokens, extended_tokens with
     | None, None -> None
     | Some _, _ | _, Some _ ->
       Some
         { Types.provider_default_input_tokens = Option.value default_tokens ~default:0
         ; one_hour_input_tokens = 0
         ; twelve_hour_input_tokens = Option.value extended_tokens ~default:0
         })
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let responses_delta_usage_of_response response : Types.delta_usage option =
  let open Yojson.Safe.Util in
  match response |> member "usage" with
  | `Assoc _ as usage ->
    let input_tokens = responses_member_int_opt "input_tokens" usage in
    let output_tokens = responses_member_int_opt "output_tokens" usage in
    let cache_creation_input_tokens, cache_read_input_tokens =
      match usage |> member "input_tokens_details" with
      | `Assoc _ as details ->
        ( responses_member_int_opt "cache_write_tokens" details
        , responses_member_int_opt "cached_tokens" details )
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None, None
    in
    let reasoning_tokens =
      match usage |> member "output_tokens_details" with
      | `Assoc _ as details -> responses_member_int_opt "reasoning_tokens" details
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
    in
    Some
      { input_tokens
      ; output_tokens
      ; cache_creation_input_tokens
      ; cache_read_input_tokens
      ; cost_usd = None
      ; reasoning_tokens
      ; cache_write_lifetime = None
      ; gateway_spend = None
      ; cache_write_breakdown = cache_write_breakdown_of_usage usage
      }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let responses_output_has_function_call response =
  let open Yojson.Safe.Util in
  match response |> member "output" with
  | `List items ->
    List.exists
      (fun item ->
         match responses_member_string_opt "type" item with
         | Some ("function_call" | "custom_tool_call") -> true
         | Some _ | None -> false)
      items
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> false
;;

let responses_incomplete_reason_opt response =
  let open Yojson.Safe.Util in
  match response |> member "incomplete_details" with
  | `Assoc _ as details -> responses_member_string_opt "reason" details
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let responses_incomplete_reason response =
  responses_incomplete_reason_opt response |> Option.value ~default:"incomplete"
;;

let responses_failed_message response =
  let open Yojson.Safe.Util in
  match response |> member "error" with
  | `Assoc _ as err -> responses_member_string_opt "message" err
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let responses_stop_reason_of_response response =
  Responses_stop_reason.of_status
    ~status:(responses_member_string_opt "status" response)
    ~incomplete_reason:(responses_incomplete_reason_opt response)
    ~failed_message:(responses_failed_message response)
    ~has_tool_calls:(responses_output_has_function_call response)
  |> Option.map
       (Stop_reason_wire.with_refusal
          ~has_refusal:(Responses_stop_reason.has_refusal response))
;;

let responses_error_message json =
  let open Yojson.Safe.Util in
  match json |> member "error" with
  | `Assoc _ as err ->
    responses_member_string_opt "message" err |> Option.value ~default:"Responses error"
  | `String message -> message
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ ->
    responses_member_string_opt "message" json |> Option.value ~default:"Responses error"
;;

let responses_error_type json =
  let open Yojson.Safe.Util in
  match json |> member "error" with
  | `Assoc _ as err ->
    (match responses_member_string_opt "type" err with
     | Some _ as t -> t
     | None -> responses_member_string_opt "code" err)
  | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ ->
    responses_member_string_opt "code" json
;;

let responses_fresh_block state =
  let index = state.next_block_index in
  state.next_block_index <- index + 1;
  index
;;

let responses_ensure_thinking_block state emit ~output_index =
  (match state.thinking_state with
   | Not_thinking -> state.thinking_state <- Thinking_started (Unix.gettimeofday ())
   | Thinking_started _ | Thinking_done -> ());
  match Hashtbl.find_opt state.responses_thinking_blocks output_index with
  | Some index -> index
  | None ->
    let index = responses_fresh_block state in
    Hashtbl.add state.responses_thinking_blocks output_index index;
    emit (ContentBlockStart
      {index;content_type="thinking";tool_id=None;tool_name=None});
    index
;;

let responses_ensure_text_block state emit ~output_index ~content_index =
  let key = output_index, content_index in
  match Hashtbl.find_opt state.responses_text_blocks key with
  | Some index -> index
  | None ->
    let index = responses_fresh_block state in
    Hashtbl.add state.responses_text_blocks key index;
    emit (ContentBlockStart {index;content_type="text";tool_id=None;tool_name=None});
    index
;;

let responses_tool_id_of_item item = responses_member_string_opt "call_id" item

let responses_ensure_tool_block state emit ~output_index ~tool_id ~tool_name =
  let resolution, start =
    resolve_tool_block
      state
      ~protocol:"openai_responses"
      ~wire_index:output_index
      ~provider_tool_id:tool_id
      ~tool_name
      ~index_policy:Next_available
      ~idless_semantics:Continue_by_wire_index
  in
  Option.iter emit start;
  match resolution with
  | Tool_block_resolved { block_index; _ } -> Some block_index
  | Tool_block_rejected error ->
    emit error;
    None
;;

let responses_assert_output_kind state emit output_index incoming =
    let effective = match Hashtbl.find_opt state.responses_output_kinds output_index, incoming with
      | None, (Response_replay.Message _ | Reasoning | Function_call | Image_generation as kind) -> Some kind
      | Some (Response_replay.Message previous), Response_replay.Message phase ->
        if phase=Response_replay.Absent then Some (Response_replay.Message previous)
        else if previous=Response_replay.Absent || previous=phase then Some incoming
        else None
      | Some Response_replay.Reasoning, Response_replay.Reasoning
      | Some Response_replay.Function_call, Response_replay.Function_call
      | Some Response_replay.Image_generation, Response_replay.Image_generation -> Some incoming
      | Some Response_replay.Reasoning, (Response_replay.Message _ | Function_call | Image_generation)
      | Some Response_replay.Function_call, (Response_replay.Message _ | Reasoning | Image_generation)
      | Some Response_replay.Image_generation, (Response_replay.Message _ | Reasoning | Function_call)
      | Some (Response_replay.Message _), (Reasoning | Function_call | Image_generation) -> None in
    match effective with
    | Some kind -> Hashtbl.replace state.responses_output_kinds output_index kind; Some kind
    | None -> emit(SSEParseFailed{raw="";reason="responses_replay:conflicting_item_kind_or_phase"});None
;;

(* Finalize an [image_generation_call] output item once per [output_index].
   Repeated delivery (e.g. [image_generation_call.completed] followed by
   [output_item.done] and [response.completed]) must not emit a second
   [MediaDelta] on the same block, which would concatenate two complete images
   into invalid base64. *)
let responses_emit_image_block state emit ~output_index ~media_type ~b64 =
  match responses_assert_output_kind state emit output_index Response_replay.Image_generation with
  | None -> ()
  | Some kind ->
    let index =
      match Hashtbl.find_opt state.responses_image_blocks output_index with
      | Some existing -> existing
      | None ->
        let index = responses_fresh_block state in
        Hashtbl.replace state.responses_image_blocks output_index index;
        emit
          (ContentBlockStart
             { index; content_type = "image"; tool_id = None; tool_name = None });
        emit
          (ContentBlockDelta
             { index; delta = MediaDelta { media_type; source = Base64 b64 } });
        emit (ContentBlockStop { index });
        index
    in
    Hashtbl.replace state.responses_output_groups output_index (kind, [ index ])
;;

(* The operator-facing error string is built from a failure record's [raw] and
   is then clipped to 256 bytes by [Secret_redactor.redacted_excerpt], so the
   record is capped here instead: two long [rs_...] ids must not push the
   second digest out of the line that says which two deliveries disagreed. *)
let responses_bounded_raw text =
  if String.length text <= 240
  then text
  else Agent_core_strings.utf8_prefix ~max_bytes:237 text ^ "..."
;;

let responses_accept_output_identity state emit output_index = function
  | None -> true
  | Some id when Api_common.string_is_blank id -> true
  | Some id ->
    (match Hashtbl.find_opt state.responses_output_ids output_index with
     | None -> Hashtbl.add state.responses_output_ids output_index id;true
     | Some previous when String.equal previous id -> true
     | Some previous ->
       emit(SSEParseFailed
         { raw=responses_bounded_raw
             (Printf.sprintf "idx=%d stored_id=%S incoming_id=%S"
                output_index previous id)
         ; reason="responses_replay:conflicting_output_item_identity" });
       false)
;;

(* A done frame names its item's place with the event's [output_index]; the
   terminal [output] array only orders the items. When the two disagree -- an
   item absent from the array, a reordered echo -- the array position would
   compare one item against another item's stored state. The non-blank [id] is
   the identity both paths agree on, so it wins whenever the first capture
   recorded it. Positions stay the fallback for id-less items. *)
let responses_index_of_item_id state id =
  (* An id recorded under two indices is malformed input, but the answer must
     not depend on hash bucket order: the lowest index wins. *)
  Hashtbl.fold
    (fun index recorded found ->
       if not (String.equal recorded id) then found
       else
         match found with
         | Some previous -> Some (Int.min previous index)
         | None -> Some index)
    state.responses_output_ids None
;;

(* A failure record needs the frame's identity, not its payload: the type, the
   id, the byte length and a digest prefix locate the item afterwards without
   copying prompt text, reasoning text or ciphertext into the diagnostic. *)
let responses_wire_item_digest ~output_index item =
  let json = Yojson.Safe.to_string item in
  let digest = Agent_core_sha256.(to_hex (digest_string json)) in
  let id = match responses_member_string_opt "id" item with
    | Some value when String.length value <= 12 -> value
    | Some value -> String.sub value 0 12 ^ "~"
    | None -> "<none>" in
  responses_bounded_raw
    (Printf.sprintf "idx=%d type=%s id=%s bytes=%d sha=%s"
       output_index
       (Option.value (responses_member_string_opt "type" item) ~default:"<none>")
       id (String.length json) (String.sub digest 0 16))
;;

(* The terminal array is captured under the index each item is known by, never
   the slot it happens to occupy: an echo that reorders items, or drops a
   leading one, must not hand two items the same index. An item whose id was
   never recorded (a text item that only ever arrived as deltas, an id-less
   done frame) keeps its order and takes the lowest index no identified item
   claims, so the two rules cannot collide inside one array. Items are then
   captured in ascending index order, which keeps block indices monotonic. *)
let responses_terminal_output_keys state items =
  let resolved =
    List.map
      (fun item ->
         match responses_member_string_opt "id" item with
         | Some id when not (Api_common.string_is_blank id) ->
           responses_index_of_item_id state id
         | Some _ | None -> None)
      items
  in
  let claimed = Hashtbl.create 16 in
  List.iter
    (function Some index -> Hashtbl.replace claimed index () | None -> ())
    resolved;
  let next_free = ref 0 in
  let take_free () =
    let rec walk () =
      let index = !next_free in
      incr next_free;
      if Hashtbl.mem claimed index then walk () else index
    in
    walk ()
  in
  List.map (function Some index -> index | None -> take_free ()) resolved
;;

(* The stored item is described, never quoted: the record keeps the two sides
   distinguishable (id, ciphertext digest prefix, byte length) without the
   ciphertext, the prompt or the reasoning text. *)
let responses_reasoning_update ?(describe_incoming=(fun () -> "none")) state emit ~output_index apply =
  let previous=Hashtbl.find_opt state.responses_reasoning output_index
    |> Option.value ~default:Responses_reasoning_stream.empty in
  match apply previous with
  | Error reason ->
    emit(SSEParseFailed
      { raw=responses_bounded_raw
          (Printf.sprintf "idx=%d stored{%s} incoming{%s}"
             output_index (Responses_reasoning_stream.describe previous) (describe_incoming ()))
      ; reason })
  | Ok(next,update) ->
    Hashtbl.replace state.responses_reasoning output_index next;
    (match update with
     | Responses_reasoning_stream.Unchanged -> ()
     | Append text ->
       let index=responses_ensure_thinking_block state emit ~output_index in
       emit(ContentBlockDelta{index;delta=ThinkingDelta text})
     | Replace text ->
       let index=responses_ensure_thinking_block state emit ~output_index in
       emit(ContentBlockDelta{index;delta=ThinkingSnapshot text})
     | Redact raw ->
       (match Hashtbl.find_opt state.responses_thinking_blocks output_index with
        | Some index -> emit(ContentBlockDelta{index;delta=RedactedThinkingSnapshot raw})
        | None ->
          let index=responses_fresh_block state in
          Hashtbl.add state.responses_thinking_blocks output_index index;
          emit(ContentBlockStart{index;content_type="redacted_thinking";tool_id=Some raw;tool_name=None})));
    Option.iter(fun index->Hashtbl.replace state.responses_output_groups output_index
      (Response_replay.Reasoning,[index]))
      (Hashtbl.find_opt state.responses_thinking_blocks output_index)
;;

let responses_capture_output_item ?(drop_function_call=false) state emit ~output_index item =
  let open Yojson.Safe.Util in
  let capture kind indices =
    Hashtbl.replace state.responses_output_groups output_index (kind, indices)
  in
  let assert_kind incoming = responses_assert_output_kind state emit output_index incoming in
  let identity_matches=responses_accept_output_identity state emit output_index
    (responses_member_string_opt "id" item) in
  if not identity_matches then ()
  else match responses_member_string_opt "type" item with
  | Some "message" ->
    let phase = match item with
      | `Assoc fields -> Response_replay.phase_of_fields fields
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Error "responses_replay:message_not_object" in
    (match phase with
     | Error reason -> emit (SSEParseFailed {raw="";reason})
     | Ok phase ->
       (match assert_kind (Response_replay.Message phase) with
        | None -> ()
        | Some kind ->
       let indices = match item |> member "content" with
         | `List parts -> List.mapi (fun content_index part -> content_index,part) parts
           |> List.filter_map (fun (content_index,part) ->
             match responses_member_string_opt "type" part,
                   responses_member_string_opt "text" part with
             | Some ("output_text" | "text"), Some text ->
               let index = responses_ensure_text_block state emit ~output_index ~content_index in
               emit (ContentBlockDelta {index;delta=TextSnapshot text});Some index
             | _ -> None)
         | `String text ->
           let index = responses_ensure_text_block state emit ~output_index ~content_index:0 in
           emit (ContentBlockDelta {index;delta=TextSnapshot text});[index]
         | `Null | `Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ -> [] in
       capture kind indices))
  | Some "reasoning" ->
    (match assert_kind Response_replay.Reasoning with
     | None -> ()
     | Some kind ->
    (match Responses_reasoning.decode item with
     | Error reason ->
       emit(SSEParseFailed{raw=responses_wire_item_digest ~output_index item;reason})
     | Ok incoming ->
       responses_reasoning_update
         ~describe_incoming:(fun ()->Responses_reasoning.describe incoming)
         state emit ~output_index
         (fun previous->Responses_reasoning_stream.item previous incoming));
    capture kind (Option.to_list(Hashtbl.find_opt state.responses_thinking_blocks output_index)))
  | Some "function_call" ->
    (match assert_kind Response_replay.Function_call with
     | None -> ()
     | Some kind ->
       if drop_function_call || responses_member_string_opt "status" item = Some "incomplete"
       then
         (* A cut-off call is never completed from its terminal snapshot. The
            accumulator's existing incomplete policy discards any held block. *)
         let indices = match Hashtbl.find_opt state.tool_block_indices output_index with
           | Some (Tool_index_single index) -> [index]
           | Some (Tool_index_ambiguous _) | None -> [] in
         capture kind indices
       else
         let item_for_decode, wire_tool_id =
           match responses_tool_id_of_item item with
           | Some id when not (Api_common.string_is_blank id) -> item, Some id
           | Some _ | None ->
             (match Hashtbl.find_opt state.tool_block_indices output_index with
              | Some (Tool_index_single block_index) ->
                (match Hashtbl.find_opt state.tool_block_identities block_index with
                 | Some { id; origin = Agent_core_allocated } ->
                   (match item with
                    | `Assoc fields ->
                      `Assoc (("call_id", `String id) :: List.remove_assoc "call_id" fields), None
                    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
                      item, None)
                 | Some { origin = Provider_supplied; _ } | None -> item, None)
              | Some (Tool_index_ambiguous _) | None -> item, None)
         in
         (match Responses_function_call.decode item_for_decode with
          | Error _ -> emit(SSEParseFailed{raw="";reason="responses_replay:malformed_function_call"})
          | Ok call ->
            let index = responses_ensure_tool_block state emit ~output_index
              ~tool_id:wire_tool_id ~tool_name:(Some call.name) in
            Option.iter (fun index ->
              emit(ContentBlockDelta{index;delta=InputJsonSnapshot call.arguments})) index;
            capture kind (Option.to_list index)))
  | Some "image_generation_call" ->
    let item_incomplete =
      drop_function_call
      ||
      match responses_member_string_opt "status" item with
      | Some ("incomplete" | "in_progress" | "generating" | "failed") -> true
      | Some _ | None -> false
    in
    if item_incomplete
    then ()
    else (
      let payload_res =
        match responses_member_string_opt "result" item with
        | Some data when not (Api_common.string_is_blank data) ->
          let format_hint = responses_member_string_opt "output_format" item in
          (match Api_common.resolve_image_output_media_type ?format_hint ~base64_data:data () with
           | Ok media_type -> Ok (Some (media_type, data))
           | Error reason -> Error reason)
        | Some _ | None -> Ok None
      in
      match payload_res with
      | Error reason ->
        emit (SSEParseFailed { raw = ""; reason = "responses_image_generation:" ^ reason })
      | Ok (Some (media_type, b64)) ->
        responses_emit_image_block state emit ~output_index ~media_type ~b64
      | Ok None ->
        (match Hashtbl.find_opt state.responses_image_blocks output_index with
         | Some index -> capture Response_replay.Image_generation [ index ]
         | None -> ()))
  | Some "custom_tool_call" ->
    (* Preserve only an already assembled legacy stream block. This codec has
       no custom-input admission contract and cannot synthesize one here. *)
    (match Hashtbl.find_opt state.tool_block_indices output_index with
     | Some (Tool_index_single index) -> capture Response_replay.Function_call [index]
     | Some (Tool_index_ambiguous _) | None -> ())
  | Some _ | None -> ()
;;

let responses_capture_terminal_outputs state emit response =
  let open Yojson.Safe.Util in
  let drop_function_call = responses_member_string_opt "status" response = Some "incomplete" in
  (match response |> member "output" with
   | `List items ->
     Hashtbl.clear state.responses_output_groups;
     (* Capture in output-index order, not array order: content blocks are
        allocated as they are captured and the replay groups name them by that
        allocation order, so a reordered echo would otherwise put a later
        item's block before an earlier one's. *)
     items
     |> List.map2 (fun output_index item -> output_index,item) (responses_terminal_output_keys state items)
     |> List.stable_sort (fun (left,_) (right,_) -> Int.compare left right)
     |> List.iter (fun (output_index,item) ->
       responses_capture_output_item ~drop_function_call state emit ~output_index item)
   | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> ());
  let explicit_output=match response |> member "output" with `List _->true
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ -> false in
  if Hashtbl.length state.responses_output_groups > 0
     || (explicit_output && Hashtbl.length state.responses_thinking_blocks > 0) then
    emit (ResponsesOutputItems
      (Hashtbl.fold (fun index group acc -> (index,group)::acc) state.responses_output_groups []
       |> List.sort (fun (left,_) (right,_) -> Int.compare left right)
       |> List.map snd))
;;

let responses_sse_to_events ?on_model_json ?on_usage_json ?on_terminal
    (state : openai_stream_state) event_type data_str
  : sse_event list * Telemetry_event.t option
  =
  (* The Responses API delivers its terminal status via a [response.completed]
     event before this trailing sentinel, so [DONE] needs no synthesized
     terminal here -- the accumulator already has a stop_reason. *)
  if String.equal data_str Openai_wire.openai_done_sentinel
  then [], None
  else (
    (* Decode through the shared total boundary (#2620): a valid-JSON
       non-object frame raises Util.Type_error out of [member], which a
       Json_error-only guard would let escape the parser (agent-core boundary). *)
    let decode json =
      let open Yojson.Safe.Util in
      let evt_type =
        match event_type with
        | Some t when String.trim t <> "" -> t
        | Some _ | None -> Cli_common_json.member_str "type" json
      in
      let events = ref [] in
      let emit evt = events := evt :: !events in
      let parse_failed reason = emit (SSEParseFailed { raw = data_str; reason }) in
      let observe_model response = Option.iter (fun observe -> observe response) on_model_json in
      let observe_progress expected =
        match on_model_json, state.responses_response_id with
        | None, _ | Some _, None -> ()
        | Some _, (Some _ as prior_id) ->
          (match Responses_lifecycle.event_response ~event:evt_type ~prior_id json with
           | Ok (response, observed, _) when observed.status = expected -> observe_model response
           | Ok _ | Error _ -> ())
      in
      let observe_usage response =
        observe_model response;
        Option.iter (fun observe -> observe response) on_usage_json
      in
      let emit_terminal response =
        observe_usage response;
        emit
          (MessageDelta
             { stop_reason =
                 responses_stop_reason_of_response response
                 |> Option.map (Stop_reason_wire.with_refusal ~has_refusal:state.refusal_seen)
             ; usage = responses_delta_usage_of_response response
             });
        emit MessageStop
      in
      let emit_failure response =
        emit (SSEError
          { message = responses_error_message response
          ; error_type = responses_error_type response
          ; provider_status = None
          ; report = Types.Provider_stated
          ; raw = data_str })
      in
      let with_terminal expected emit_response =
        let prior_id = state.responses_response_id in
        match Responses_lifecycle.event_response ~event:evt_type ~prior_id json with
        | Error reason -> parse_failed reason
        | Ok (_, observed, _) when observed.status <> expected ->
          parse_failed "malformed_responses_lifecycle:event_status"
        | Ok (response, observed, named) ->
          (match on_terminal with
           | None -> emit_response response
           | Some settle when named && Option.is_some prior_id && Responses_lifecycle.terminal observed ->
             settle data_str;
             emit_response response
           | Some _ -> parse_failed "malformed_responses_lifecycle:unidentified_shared_terminal")
      in
      (match evt_type with
       | "response.created" ->
         (match Responses_lifecycle.created_id ~prior_id:state.responses_response_id json with
          | Error reason -> parse_failed reason
          | Ok id ->
            state.responses_response_id <- id;
            let response = json |> member "response" in
            observe_usage response;
            emit (MessageStart { id = Option.value ~default:"" id
              ; model = Cli_common_json.member_str "model" response
              ; usage = responses_usage_of_response response }))
       | "response.output_text.delta" ->
         (match responses_member_string_opt "delta" json with
          | Some delta when delta <> "" ->
            let output_index = responses_member_int_default "output_index" json in
            if responses_accept_output_identity state emit output_index
                 (responses_member_string_opt "item_id" json) then (
              let content_index = responses_member_int_default "content_index" json in
              let index = responses_ensure_text_block state emit ~output_index ~content_index in
              emit (ContentBlockDelta { index; delta = TextDelta delta }))
          | Some _ | None -> ())
       | "response.refusal.delta" | "response.refusal.done" ->
         state.refusal_seen <- true
       | "response.output_text.done" ->
         (match responses_member_string_opt "text" json with
          | Some text ->
            let output_index=responses_member_int_default "output_index" json in
            if responses_accept_output_identity state emit output_index
                 (responses_member_string_opt "item_id" json) then (
              let content_index=responses_member_int_default "content_index" json in
              let index=responses_ensure_text_block state emit ~output_index ~content_index in
              emit(ContentBlockDelta {index;delta=TextSnapshot text}))
          | None -> ())
       | ("response.reasoning_summary_text.delta" | "response.reasoning_text.delta"
         | "response.reasoning_summary_text.done" | "response.reasoning_text.done") as event ->
         let channel,part_field,is_delta=match event with
           | "response.reasoning_text.delta" -> Responses_reasoning.Full,"content_index",true
           | "response.reasoning_text.done" -> Full,"content_index",false
           | "response.reasoning_summary_text.delta" -> Summary,"summary_index",true
           | _ -> Summary,"summary_index",false in
         let output_index=responses_member_int_default "output_index" json in
         if responses_accept_output_identity state emit output_index
             (responses_member_string_opt "item_id" json) then
           (match responses_assert_output_kind state emit output_index Response_replay.Reasoning with
            | None -> ()
            | Some _ ->
              match responses_member_string_opt (if is_delta then "delta" else "text") json with
              | None -> ()
              | Some text ->
                let part=responses_member_int_default part_field json in
                responses_reasoning_update
                  ~describe_incoming:(fun () ->
                    Printf.sprintf "%s part=%d bytes=%d"
                      (if is_delta then "delta" else "part_done") part (String.length text))
                  state emit ~output_index (fun previous->
                  if is_delta then Responses_reasoning_stream.delta previous ~channel ~part text
                  else Responses_reasoning_stream.part_done previous ~channel ~part text))
       | "response.output_item.added" ->
         let output_index = responses_member_int_default "output_index" json in
         let item = json |> member "item" in
         if responses_accept_output_identity state emit output_index
              (responses_member_string_opt "id" item) then
           (match responses_member_string_opt "type" item with
            | Some ("function_call" | "custom_tool_call") ->
              let (_ : int option) =
                responses_ensure_tool_block
                  state
                  emit
                  ~output_index
                  ~tool_id:(responses_tool_id_of_item item)
                  ~tool_name:(responses_member_string_opt "name" item)
              in
              ()
            | Some _ | None -> ())
       | "response.output_item.done" ->
         let output_index=responses_member_int_default "output_index" json in
         responses_capture_output_item state emit ~output_index (json |> member "item")
       | "response.function_call_arguments.delta" ->
         (match responses_member_string_opt "delta" json with
          | Some delta when delta <> "" ->
            let output_index = responses_member_int_default "output_index" json in
            if responses_accept_output_identity state emit output_index
                 (responses_member_string_opt "item_id" json) then (
              let index =
                responses_ensure_tool_block
                  state
                  emit
                  ~output_index
                    (* [call_id] is the function-call identity on every official
                     arguments event. [item_id] identifies only the output item
                     and is never substituted for it. *)
                  ~tool_id:(responses_member_string_opt "call_id" json)
                  ~tool_name:None
              in
              (match index with
               | Some index ->
                 emit (ContentBlockDelta { index; delta = InputJsonDelta delta })
               | None -> ()))
          | Some _ | None -> ())
       | "response.completed" ->
         with_terminal Responses_stop_reason.Completed (fun response ->
           responses_capture_terminal_outputs state emit response;
           emit_terminal response)
       | "response.incomplete" ->
         with_terminal Responses_stop_reason.Incomplete (fun response ->
           responses_capture_terminal_outputs state emit response;
           emit (StreamIncomplete { reason = responses_incomplete_reason response });
           emit_terminal response)
       | "response.failed" ->
         if Responses_lifecycle.standalone_failure json then emit_failure json
         else with_terminal Responses_stop_reason.Failed emit_failure
       | "error" ->
         emit
           (SSEError
              { message = responses_error_message json
              ; error_type = responses_error_type json
              ; provider_status = None
              ; report = Types.Provider_stated
              ; raw = data_str
              })
       | "response.image_generation_call.partial_image" ->
         (* Partial previews are never promoted into final [Image] content
            blocks (especially on [response.incomplete]); still validate item
            identity and explicit [output_format] fail-closed. *)
         let output_index = responses_member_int_default "output_index" json in
         if responses_accept_output_identity state emit output_index
              (responses_member_string_opt "item_id" json)
         then (
           match responses_member_string_opt "partial_image_b64" json with
           | Some b64 when not (Api_common.string_is_blank b64) ->
             let format_hint = responses_member_string_opt "output_format" json in
             (match
                Api_common.resolve_image_output_media_type ?format_hint ~base64_data:b64 ()
              with
              | Ok _ -> ()
              | Error reason ->
                emit
                  (SSEParseFailed
                     { raw = data_str; reason = "responses_image_generation:" ^ reason }))
           | Some _ | None -> ())
       | "response.image_generation_call.completed" ->
         let output_index = responses_member_int_default "output_index" json in
         if responses_accept_output_identity state emit output_index
              (responses_member_string_opt "item_id" json)
         then (
           let direct_b64 =
             match responses_member_string_opt "result" json with
             | Some s when not (Api_common.string_is_blank s) -> Some s
             | Some _ | None ->
               (match responses_member_string_opt "image_base64" json with
                | Some s when not (Api_common.string_is_blank s) -> Some s
                | Some _ | None -> None)
           in
           match direct_b64 with
           | Some b64 ->
             let format_hint = responses_member_string_opt "output_format" json in
             (match
                Api_common.resolve_image_output_media_type ?format_hint ~base64_data:b64 ()
              with
              | Ok media_type ->
                responses_emit_image_block state emit ~output_index ~media_type ~b64
              | Error reason ->
                emit
                  (SSEParseFailed
                     { raw = data_str; reason = "responses_image_generation:" ^ reason }))
           | None -> ())
       | "response.prompt_progress" ->
         (match responses_member_string_opt "response_id" json,
                Json_util.assoc_member_opt "processed_tokens" json,
                Json_util.assoc_member_opt "total_tokens" json with
          | Some response_id, Some (`Int processed_tokens), Some (`Int total_tokens)
            when Option.equal String.equal state.responses_response_id (Some response_id)
                 && processed_tokens >= 0 && processed_tokens <= total_tokens
                 && total_tokens > 0 ->
            emit (PromptProgress (Processing_prompt { response_id; processed_tokens; total_tokens }))
          | _ -> ())
       | "response.in_progress" -> observe_progress Responses_stop_reason.In_progress
       | "response.queued" -> observe_progress Responses_stop_reason.Queued
       | "response.generation_progress"
       | "response.image_generation_call.in_progress"
       | "response.image_generation_call.generating"
       | "response.content_part.added"
       | "response.content_part.done"
       | "response.function_call_arguments.done"
       | "response.reasoning_summary_part.added"
       | "response.reasoning_summary_part.done" -> ()
       | other -> emit (SSEUnknownEventType { event_type = other; raw = data_str }));
      List.rev !events, None
    in
    match Json_util.decode_json_with decode data_str with
    | Ok result -> result
    | Error reason -> [ SSEParseFailed { raw = data_str; reason } ], None)
;;
