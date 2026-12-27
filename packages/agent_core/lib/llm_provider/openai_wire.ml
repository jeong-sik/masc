(* See openai_wire.mli for module rationale. *)

open Types

(* Wire shape of streamed tool-call arguments. [Args_fragment] is an incremental
   string chunk that the accumulator appends; [Args_complete] is a whole
   JSON-value snapshot serialized in a single delta, which replaces the block
   buffer so a provider that re-emits the same snapshot does not concatenate it
   into invalid JSON. Each codec and the completed ToolUse boundary validate
   the value shape they allow. *)
type tool_call_arguments =
  | Args_fragment of string
  | Args_complete of string

type openai_tool_call_delta =
  { tc_index : int
  ; tc_id : string option
  ; tc_name : string option
  ; tc_arguments : tool_call_arguments option
  }

type openai_reasoning_details_delta =
  { delta_reasoning_content : string option
  ; delta_details : reasoning_detail list
  }

type openai_chunk_parse_error =
  { reason : string
  ; raw : string
  }

type openai_chunk =
  { chunk_id : string
  ; chunk_model : string
  ; delta_content : string option
  ; delta_refusal : bool
  ; delta_reasoning : string option
  ; delta_reasoning_details : openai_reasoning_details_delta option
  ; delta_tool_calls : openai_tool_call_delta list
  ; delta_images : (string * media_source) list
  ; finish_reason : string option
  ; chunk_usage : delta_usage option
  ; chunk_timings : inference_timings option
  ; chunk_upstream_provider : string option
  }

type openai_sse_parse_result =
  | Openai_chunk of openai_chunk
  | Openai_done
  | Openai_empty
  | Openai_provider_error of
      { message : string
      ; error_type : string option
      ; provider_status : Types.provider_status option
      ; report : Types.provider_report
      ; raw : string
      }
  | Openai_parse_failed of openai_chunk_parse_error
  | Openai_undeclared_reasoning_member of
      { declared : string
      ; member : string
      ; raw : string
      }

(* OpenAI-compatible / GLM / Kimi streams terminate with this
   literal SSE payload (the bare token after [data: ]), not a JSON object. SSOT
   for the sentinel shared by the chunk parser and the Responses reader in
   [Streaming]. *)
let openai_done_sentinel = "[DONE]"

(* Every item, or the error of the first one that does not parse. *)
let parse_items parse items =
  let open Result.Syntax in
  let rec loop index parsed = function
    | [] -> Ok (List.rev parsed)
    | item :: rest ->
      let* item = parse index item in
      loop (index + 1) (item :: parsed) rest
  in
  loop 0 [] items
;;

(* ── Reasoning ─────────────────────────────────────────── *)

type delta_reasoning =
  { text : string option
  ; details : openai_reasoning_details_delta option
  }

(* Why a delta's reasoning cannot be used. *)
type reasoning_refusal =
  | Malformed_reasoning of string
  | Undeclared_member of
      { declared : string
      ; member : string
      }

let parse_stream_reasoning_detail index = function
  | `Assoc fields as raw ->
    let text =
      match List.assoc_opt "text" fields with
      | Some (`String "") -> None
      | Some (`String s) -> Some s
      | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
      | None -> None
    in
    Ok { raw; text }
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    Error (Printf.sprintf "malformed_delta_reasoning_details:index:%d:not_object" index)
;;

let parse_stream_reasoning_details = function
  | None -> Ok None
  | Some `Null -> Ok None
  | Some (`List []) -> Ok None
  | Some (`List details) ->
    Result.map Option.some (parse_items parse_stream_reasoning_detail details)
  | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
    Error "malformed_delta_reasoning_details:not_list"
;;

(* One streamed reasoning slice is a piece of a longer text, so a slice of
   only spaces or a newline is that text's spacing: GLM-5.3 on z.ai sends 16
   of its 148 [reasoning_content] slices as [" "] or ["\n"] (wire capture
   manual-20260910-glm5.3-zai). Dropping them glues the words and paragraphs
   around them. Only [""] carries nothing. *)
let reasoning_slice delta field =
  match Json_util.assoc_member_opt field delta with
  | None | Some (`Null | `String "") -> Ok None
  | Some (`String slice) -> Ok (Some slice)
  | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
    Error
      (Malformed_reasoning
         (Printf.sprintf "malformed_delta_reasoning_field:%s:not_string" field))
;;

let has_text = function
  | Some slice -> not (Api_common.string_is_blank slice)
  | None -> false
;;

(* The two members OpenAI-compatible chat deltas carry readable reasoning
   under: the DeepSeek-direct [reasoning_content] and the OpenRouter /
   ollama.com [reasoning]. A catalog row declares one of them, or both when
   its endpoint routes one model to upstreams that spell it differently, and
   the parser reads only what the row declared; a chunk whose text rides a
   member the row did not declare is a misdeclared row, not a second place to
   look. *)
let documented_reasoning_members = [ "reasoning_content"; "reasoning" ]

(* A documented member outside [declared] that carries non-blank text on
   this delta, if any. *)
let undeclared_reasoning_member ~declared delta =
  List.find_opt
    (fun member ->
       (not (List.exists (String.equal member) declared))
       &&
       match reasoning_slice delta member with
       | Ok slice -> has_text slice
       | Error _ -> false)
    documented_reasoning_members
;;

(* Read the members the catalog row declares, in its order. The next one is
   read only while none before it holds text, so one slice is never read twice
   and a malformed later member never fails a delta whose text is already
   found.

   A delta may hold no text under any of them. Text under a documented member
   the row did not declare then means that the row is wrong: reading it
   silently is what kept the row wrong (F111). Otherwise the first spacing is
   this stream's own slice. *)
let read_declared_members ~declared delta =
  let open Result.Syntax in
  let rec read spacing = function
    | member :: rest ->
      let* slice = reasoning_slice delta member in
      if has_text slice
      then Ok slice
      else read (if Option.is_some spacing then spacing else slice) rest
    | [] ->
      (match undeclared_reasoning_member ~declared delta with
       | None -> Ok spacing
       | Some member ->
         let separator = String.make 1 Capability_vocab.reasoning_streaming_field_separator in
         Error (Undeclared_member { declared = String.concat separator declared; member }))
  in
  read None declared
;;

(* The declared member carries the readable text and the sibling
   [reasoning_details] carries the typed item. A model can send one without the
   other: OpenRouter's gpt-5.5 streams [reasoning: null] with the encrypted
   item in [reasoning_details] (live probe 2026-09-10), while minimax-m3
   streams [reasoning_content] text with a mirrored text detail. Reading only
   one member drops the other model's reasoning entirely. *)
let read_text_and_details field delta =
  let open Result.Syntax in
  let* text = reasoning_slice delta field in
  let* details =
    parse_stream_reasoning_details (Json_util.assoc_member_opt "reasoning_details" delta)
    |> Result.map_error (fun reason -> Malformed_reasoning reason)
  in
  match text, details with
  | None, None -> Ok None
  | Some _, None | _, Some _ ->
    Ok
      (Some
         { delta_reasoning_content = text; delta_details = Option.value details ~default:[] })
;;

let read_reasoning (streaming : Reasoning_dialect.streaming_reasoning) delta =
  let as_text = Result.map (fun text -> { text; details = None }) in
  match streaming with
  | No_streaming_reasoning | Template_parser -> Ok { text = None; details = None }
  | Delta_field field -> read_declared_members ~declared:[ field ] delta |> as_text
  | Delta_field_either { replayed; also_read } ->
    read_declared_members ~declared:[ replayed; also_read ] delta |> as_text
  | Delta_field_and_details field ->
    read_text_and_details field delta
    |> Result.map (fun details -> { text = None; details })
;;

(* ── Tool calls ────────────────────────────────────────── *)

let parse_optional_delta_string ~position ~field json =
  match Json_util.assoc_member_opt field json with
  | None | Some `Null -> Ok None
  | Some (`String value) when not (Api_common.string_is_blank value) -> Ok (Some value)
  | Some (`String _) -> Ok None
  | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
    Error
      (Printf.sprintf
         "malformed_delta_tool_call:position:%d:%s_not_string"
         position
         field)
;;

let parse_delta_tool_call_type ~position json =
  match Json_util.assoc_member_opt "type" json with
  | None | Some `Null | Some (`String "function") -> Ok ()
  | Some (`String _) ->
    Error
      (Printf.sprintf "malformed_delta_tool_call:position:%d:unsupported_type" position)
  | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
    Error
      (Printf.sprintf "malformed_delta_tool_call:position:%d:type_not_string" position)
;;

let parse_delta_tool_call_index ~position json =
  match Json_util.assoc_member_opt "index" json with
  | Some (`Int index) when index >= 0 -> Ok index
  | Some (`Intlit raw) ->
    (match int_of_string_opt raw with
     | Some index when index >= 0 -> Ok index
     | Some _ | None ->
       Error
         (Printf.sprintf
            "malformed_delta_tool_call:position:%d:index_not_nonnegative_integer"
            position))
  | None | Some `Null ->
    Error (Printf.sprintf "malformed_delta_tool_call:position:%d:missing_index" position)
  | Some (`Assoc _ | `List _ | `String _ | `Float _ | `Bool _ | `Int _) ->
    Error
      (Printf.sprintf
         "malformed_delta_tool_call:position:%d:index_not_nonnegative_integer"
         position)
;;

(* Some explicitly OpenAI-compatible servers send the arguments as a complete
   JSON value rather than the wire string fragment. This is a structural wire
   variant, not a provider/model-name inference: the complete value replaces
   the accumulator buffer instead of being concatenated. A value that is not an
   object is still the model's argument text; the stream assembly judges it
   the way it judges a fragment that does not parse, so one call with such
   arguments does not fail the stream. *)
let parse_delta_tool_call_arguments function_json =
  match Json_util.assoc_member_opt "arguments" function_json with
  | None | Some `Null -> Ok None
  | Some (`String arguments) -> Ok (Some (Args_fragment arguments))
  | Some arguments ->
    (match Tool_call_input.validate_object arguments with
     | Ok (arguments, _dropped) -> Ok (Some (Args_complete (Yojson.Safe.to_string arguments)))
     | Error (Tool_call_input.Invalid_json _ | Tool_call_input.Not_object) ->
       Ok (Some (Args_complete (Yojson.Safe.to_string arguments))))
;;

let parse_openai_delta_tool_call position = function
  | `Assoc _ as tool_call ->
    let open Result.Syntax in
    let* tc_index = parse_delta_tool_call_index ~position tool_call in
    let* () = parse_delta_tool_call_type ~position tool_call in
    let* tc_id = parse_optional_delta_string ~position ~field:"id" tool_call in
    let* tc_name, tc_arguments =
      match Json_util.assoc_member_opt "function" tool_call with
      | None | Some `Null -> Ok (None, None)
      | Some (`Assoc _ as function_json) ->
        let* tc_name =
          parse_optional_delta_string ~position ~field:"name" function_json
        in
        let* tc_arguments = parse_delta_tool_call_arguments function_json in
        Ok (tc_name, tc_arguments)
      | Some (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
        Error
          (Printf.sprintf
             "malformed_delta_tool_call:position:%d:function_not_object"
             position)
    in
    Ok { tc_index; tc_id; tc_name; tc_arguments }
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    Error (Printf.sprintf "malformed_delta_tool_call:position:%d:not_object" position)
;;

let parse_openai_delta_tool_calls delta =
  match Json_util.assoc_member_opt "tool_calls" delta with
  | None | Some `Null -> Ok []
  | Some (`List calls) -> parse_items parse_openai_delta_tool_call calls
  | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
    Error "malformed_delta_tool_calls:not_list"
;;

(* ── Errors ────────────────────────────────────────────── *)

let openai_provider_error_of_envelope ~raw (envelope : Openai_error_envelope.t) =
  Openai_provider_error
    { message = envelope.message
    ; error_type = envelope.error_type
    ; provider_status = envelope.provider_status
    ; report = envelope.report
    ; raw
    }
;;

let openai_provider_error_of_json ~raw json =
  Option.map
    (openai_provider_error_of_envelope ~raw)
    (Option.bind
       (Json_util.assoc_member_opt "error" json)
       Openai_error_envelope.of_error_value)
;;

let choice_finished_with_provider_error choice =
  match Json_util.assoc_member_opt "finish_reason" choice with
  | Some (`String finish_reason) -> Stop_reason_wire.is_provider_error_finish finish_reason
  | None | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) ->
    false
;;

(* A choice that finished with [error] is the provider failing, whether or not
   the chunk also carries the error object: OpenRouter's streaming reference
   puts it at the top level (read first, by [openai_provider_error_of_json]),
   its API overview declares it on the choice, and a chunk may carry neither.
   None of them is a stop reason. *)
let openai_choice_provider_error ~raw choice =
  openai_provider_error_of_envelope
    ~raw
    (Openai_error_envelope.of_errored_choice choice)
;;

let openai_parse_failed ~raw reason = Openai_parse_failed { reason; raw }

(* ── Chunk ─────────────────────────────────────────────── *)

(* The visible text of [delta.content] and the reasoning inside it. Streaming
   answers from chunk-list models (mistral-large-4, recorded live 2026-11-06,
   #49352) carry the whole answer inside delta.content as chunk objects:
   thinking fragments under thinking[].text and the visible text in text
   chunks, with no plain-string delta at all. Split by member shape, the same
   structural read the non-streaming parser uses. *)
let read_content (content : Yojson.Safe.t) =
  let unless_empty = function
    | "" -> None
    | text -> Some text
  in
  match content with
  | `String text -> Some text, None
  | `List _ ->
    ( unless_empty (Backend_openai_parse.text_content_of_openai_content content)
    , unless_empty (Backend_openai_parse.chunk_list_thinking_of_openai_content content) )
  | `Assoc _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None, None
;;

let upstream_provider json =
  match Json_util.assoc_member_opt "provider" json with
  | Some (`String name) when not (Api_common.string_is_blank name) -> Some name
  | Some (`String _ | `Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
  | None -> None
;;

(* Fill [chunk] from its first choice. [delta.tool_calls] is one atomic
   protocol batch: one malformed member rejects the whole chunk, so no valid
   sibling can be executed after a malformed sibling was silently discarded. *)
let read_choice ~raw ~streaming_reasoning ~chunk choice =
  let open Yojson.Safe.Util in
  let open Result.Syntax in
  let refuse reason = openai_parse_failed ~raw reason in
  let delta = member "delta" choice in
  let content = member "content" delta in
  let delta_content, content_reasoning = read_content content in
  let* reasoning =
    read_reasoning streaming_reasoning delta
    |> Result.map_error (function
      | Malformed_reasoning reason -> refuse reason
      | Undeclared_member { declared; member } ->
        Openai_undeclared_reasoning_member { declared; member; raw })
  in
  let* delta_refusal =
    Stop_reason_wire.refusal_of_json (member "refusal" delta)
    |> Result.map_error (fun () ->
      refuse "malformed_openai_sse_payload:refusal_not_string")
  in
  let* delta_tool_calls =
    parse_openai_delta_tool_calls delta |> Result.map_error refuse
  in
  Ok
    { chunk with
      delta_content
    ; delta_refusal
    ; delta_reasoning =
        (* The two sources never meet on one wire today. If they ever do, both
           texts belong to the trace, the declared member first. *)
        (match content_reasoning with
         | None -> reasoning.text
         | Some inside -> Some (Option.value reasoning.text ~default:"" ^ inside))
    ; delta_reasoning_details = reasoning.details
    ; delta_tool_calls
    ; delta_images =
        Backend_openai_parse.image_sources_of_openai_json (member "images" delta)
        @ Backend_openai_parse.image_sources_of_openai_json content
    ; finish_reason = member "finish_reason" choice |> to_string_option
    }
;;

let read_payload ~raw ~after_message_stop ~observe_timings ~streaming_reasoning json =
  (* [usage] is top-level, not under a choice, so it is read even for the final
     [choices=[]] usage chunk. *)
  let chunk =
    { chunk_id = Cli_common_json.member_str "id" json
    ; chunk_model = Cli_common_json.member_str "model" json
    ; delta_content = None
    ; delta_refusal = false
    ; delta_reasoning = None
    ; delta_reasoning_details = None
    ; delta_tool_calls = []
    ; delta_images = []
    ; finish_reason = None
    ; chunk_usage = Backend_openai_parse.delta_usage_of_openai_stream_json json
    ; chunk_timings = Provider_http_codec.Timing.chat json
    ; chunk_upstream_provider = upstream_provider json
    }
  in
  Option.iter observe_timings chunk.chunk_timings;
  match Json_util.assoc_member_opt "choices" json with
  | Some (`List []) ->
    (* The observers already have the metadata. Without a reported counter or a
       choice there is no message event to make. *)
    if
      Option.is_none chunk.chunk_usage
      || after_message_stop
      || Provider_http_codec.Token_usage.chat_metadata_only json
    then Openai_empty
    else Openai_chunk chunk
  | Some (`List (choice :: _)) when choice_finished_with_provider_error choice ->
    openai_choice_provider_error ~raw choice
  | Some (`List (choice :: _)) ->
    (match read_choice ~raw ~streaming_reasoning ~chunk choice with
     | Ok chunk -> Openai_chunk chunk
     | Error refusal -> refusal)
  | None | Some `Null ->
    openai_parse_failed ~raw "malformed_openai_sse_payload:missing_choices"
  | Some (`Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _) ->
    openai_parse_failed ~raw "malformed_openai_sse_payload:choices_not_list"
;;

let parse_openai_sse_chunk
      ?(after_message_stop = false)
      ?(on_payload = ignore)
      ?(on_timings = ignore)
      ~streaming_reasoning
      raw
  =
  if String.equal raw openai_done_sentinel
  then Openai_done
  else (
    match Json_util.from_string_bounded_exn raw with
    | exception Yojson.Json_error message ->
      openai_parse_failed ~raw ("json_error: " ^ message)
    | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
      openai_parse_failed ~raw "malformed_openai_sse_payload:not_object"
    | `Assoc _ as json ->
      (match openai_provider_error_of_json ~raw json with
       | Some provider_error -> provider_error
       | None
         when after_message_stop
              && not (Provider_http_codec.Token_usage.chat_metadata_only json) ->
         (* Check the envelope before either observer can replace the
            completed response's evidence with a conflicting reading. *)
         openai_parse_failed ~raw "message_after_message_stop"
       | None ->
         (try
            on_payload json;
            read_payload
              ~raw
              ~after_message_stop
              ~observe_timings:on_timings
              ~streaming_reasoning
              json
          with
          | Yojson.Safe.Util.Type_error (message, _) ->
            openai_parse_failed ~raw ("type_error: " ^ message)
          | Yojson.Safe.Util.Undefined (message, _) ->
            openai_parse_failed ~raw ("undefined: " ^ message)
          | Invalid_argument message ->
            openai_parse_failed ~raw ("invalid_argument: " ^ message))))
;;
