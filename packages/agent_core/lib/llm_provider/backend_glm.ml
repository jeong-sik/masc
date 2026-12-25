(** ZhipuAI Glm native backend.

    Openai wire format with Glm-specific extensions:
    - thinking control parameter with type=enabled; [clear_thinking] only when
      the row declares [preserve_thinking]
    - [reasoning_content] in response message and streaming delta
    - String error codes (e.g., ["1305"])
    - Temperature range 0-1 (not 0-2)

    Ref: docs.z.ai/api-reference/llm/chat-completion

    @since 0.83.0 *)

open Types

type request_artifact = Yojson.Safe.t Request_artifact_internal.t

let request_json = Request_artifact_internal.payload
let request_payload artifact = Yojson.Safe.to_string (request_json artifact)
let request_output_token_receipt = Request_artifact_internal.output_token_receipt

type glm_error_class =
  | Glm_quota_exceeded
  | Glm_rate_limited
  | Glm_auth_error
  | Glm_server_error
  | Glm_invalid_request
  | Glm_context_overflow

type glm_error_origin =
  | Provider_response
  | Response_parse

type glm_error =
  { code : string option
  ; message : string
  ; error_class : glm_error_class option
  ; origin : glm_error_origin
  }

(** Classify Glm errors only by the provider's documented code field.
    Code tables are declared in [packages/agent_core/vendor_errors.toml] under
    the [glm] section and loaded via {!Vendor_error_catalog.classify_glm_code}. *)
let classify_glm_error ~code : glm_error_class option =
  match Vendor_error_catalog.classify_glm_code code with
  | Some Vendor_error_catalog.Glm_auth_error -> Some Glm_auth_error
  | Some Vendor_error_catalog.Glm_rate_limited -> Some Glm_rate_limited
  | Some Vendor_error_catalog.Glm_quota_exceeded -> Some Glm_quota_exceeded
  | Some Vendor_error_catalog.Glm_server_error -> Some Glm_server_error
  | Some Vendor_error_catalog.Glm_invalid_request -> Some Glm_invalid_request
  | Some Vendor_error_catalog.Glm_context_overflow -> Some Glm_context_overflow
  | None -> None
;;

let http_code_of_glm_error_class = function
  | Glm_quota_exceeded -> 429
  | Glm_rate_limited -> 429
  | Glm_auth_error -> 401
  | Glm_server_error -> 500
  | Glm_invalid_request -> 400
  | Glm_context_overflow -> 400
;;

exception Glm_api_error of glm_error

(* ── Request building ────────────────────────────── *)

let without_field name fields =
  List.filter (fun (key, _) -> not (String.equal key name)) fields
;;

let replace_or_append_field name value fields =
  let rec loop acc replaced = function
    | [] -> if replaced then List.rev acc else List.rev ((name, value) :: acc)
    | (key, _) :: rest when String.equal key name ->
      let acc = if replaced then acc else (name, value) :: acc in
      loop acc true rest
    | field :: rest -> loop (field :: acc) replaced rest
  in
  loop [] false fields
;;

let normalize_tool_choice_fields ~(tool_choice : Types.tool_choice option) fields =
  match tool_choice with
  | Some (Auto | Any) -> replace_or_append_field "tool_choice" (`String "auto") fields
  | Some (Tool _ | None_) | None -> without_field "tool_choice" fields
;;

let build_request_artifact
      ?(stream = false)
      ~(config : Provider_config.t)
      ~(messages : message list)
      ?(tools : Yojson.Safe.t list = [])
      ()
  =
  (* Edit the OpenAI builder's tree. The bytes are written once, by
     {!Complete_common}, after any streaming fields join this tree. *)
  let base_artifact =
    Backend_openai_request.build_request_artifact
      ~stream
      ~config
      ~messages
      ~tools
      ()
  in
  let payload =
    match Backend_openai_request.request_json base_artifact with
    | `Assoc fields ->
      (* GLM thinking-control fields are emitted by the shared
       [Reasoning_dialect.request_control_fields] path inside the OpenAI
       request builder. Keep Backend_glm limited to GLM-only post-processing
       that is not a thinking builder: Z.AI's [tool_choice=auto] normalization
       and [tool_stream]. *)
      let fields = normalize_tool_choice_fields ~tool_choice:config.tool_choice fields in
      let fields =
        (* GLM streams tool-call arguments incrementally only when both
         [stream] and [tool_stream] are set; [config.tool_stream] defaults
         false, so a streaming request carrying tools would otherwise buffer
         tool args. Default [tool_stream] on when tools are present
         (Agent Core contract). *)
        if stream && (config.tool_stream || tools <> [])
        then ("tool_stream", `Bool true) :: fields
        else fields
      in
      `Assoc fields
    | (`List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null) as other ->
      other
  in
  Request_artifact_internal.create
    ~payload
    ~output_token_receipt:
      (Backend_openai_request.request_output_token_receipt base_artifact)
;;

let build_request ?stream ~config ~messages ?tools () =
  build_request_artifact ?stream ~config ~messages ?tools () |> request_payload
;;

(* ── Response parsing ────────────────────────────── *)

(** Glm error responses use string error codes:
    [{"error":{"code":"1305","message":"..."}}]
    Standard Openai uses numeric HTTP codes. *)
let check_glm_error_json (json : Yojson.Safe.t) : glm_error option =
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "error" fields with
     | None | Some `Null | Some (`Assoc []) -> None
     | Some (`String message) ->
       Some { code = None; message; error_class = None; origin = Provider_response }
     | Some (`Assoc err_fields as err) ->
       let code =
         match List.assoc_opt "code" err_fields with
         | Some (`String s) -> Some s
         | Some (`Int n) -> Some (string_of_int n)
         | Some (`Assoc _ | `List _ | `Intlit _ | `Float _ | `Bool _ | `Null) | None ->
           None
       in
       let message =
         match List.assoc_opt "message" err_fields with
         | Some (`String s) -> s
         | Some (`Assoc _ | `List _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null)
         | None -> Yojson.Safe.to_string err
       in
       let error_class =
         Option.bind code (fun code -> classify_glm_error ~code)
       in
       Some { code; message; error_class; origin = Provider_response }
     | Some ((`List _ | `Int _ | `Intlit _ | `Float _ | `Bool _) as err) ->
       Some
         { code = None
         ; message = Yojson.Safe.to_string err
         ; error_class = None
         ; origin = Provider_response
         })
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None
;;

let check_glm_error body : glm_error option =
  try check_glm_error_json (Json_util.from_string_bounded_exn body) with
  | Yojson.Json_error _ -> None
;;

(* The one rule both completion seams (sync and stream) read a GLM error
   envelope by. A class that names a typed failure is promoted while the
   provider identity is still known; every other class keeps the HTTP path.
   A context overflow carries no token limit in the envelope. Arrears, an
   exhausted package, an expired plan or a spent usage window (1113,
   1308-1311, 1313, 1314, 1316-1321) take the hard-quota route. The usage
   window codes state their reset only inside the message prose, which is not
   parsed; the failure carries only the wait the response stated elsewhere
   ([retry_after]), and the provider's declared usage read dates the reset. *)
let provider_failure_of_glm_error ~retry_after (error : glm_error)
  : Http_error.http_error option
  =
  match error.error_class with
  | Some Glm_context_overflow ->
    Some
      (Http_error.ProviderFailure
         { kind = Http_error.Context_overflow { limit = None }; message = error.message })
  | Some Glm_quota_exceeded ->
    Some
      (Http_error.ProviderFailure
         { kind = Http_error.Hard_quota { retry_after }
         ; message =
             (match error.code with
              | Some code -> Printf.sprintf "Glm error %s: %s" code error.message
              | None -> error.message)
         })
  | Some (Glm_rate_limited | Glm_auth_error | Glm_server_error | Glm_invalid_request)
  | None -> None
;;

(** Extract reasoning_content from Glm response and prepend as Thinking block.
    Glm returns reasoning in [message.reasoning_content] alongside [message.content]. *)
let extract_reasoning_content_json (resp : api_response) (json : Yojson.Safe.t)
  : api_response
  =
  try
    let open Yojson.Safe.Util in
    let choices = json |> member "choices" in
    match choices with
    | `List (choice :: _) ->
      let msg = choice |> member "message" in
      let reasoning = msg |> member "reasoning_content" |> to_string_option in
      (match reasoning with
       | Some r when String.trim r <> "" ->
         (match resp.content with
          | Thinking { content; _ } :: _ when String.equal content r -> resp
          | (Text _ | (ReasoningDetails _ | (RedactedThinking _ | (ToolUse _ | (ToolResult _ | (ToolReference _ | (Image _ | (Document _ | Audio _))))))))::_
          | [] | Thinking _::_ -> let thinking_block = Thinking { signature = None; content = r } in
            { resp with content = thinking_block :: resp.content })
       | Some _ | None -> resp)
    | `List [] | `Assoc _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
      resp
  with
  | Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> resp
;;

let glm_parse_error message =
  Glm_api_error
    { code = None
    ; message
    ; error_class = None
    ; origin = Response_parse
    }
;;

let parse_response_with_json
      ?(content_inline_reasoning = Capabilities.No_content_inline_reasoning)
      body
  : (Yojson.Safe.t * api_response, Backend_openai_parse.parse_error) result
  =
  (* Parse the body once; a malformed body raises glm_parse_error (matching
     the prior path where check_glm_error swallowed the parse error as None
     and then parse_openai_response_result re-raised it). The consumers below
     all traverse this same [json] instead of each re-parsing the body string
     -- was 3 full Yojson.Safe.from_string of the response per turn.

     agent-core boundary P1#2: return the typed parse outcome instead of collapsing an
     [Empty_completion] into a stop_reason-less [glm_parse_error]. Preserving
     the typed empty completion lets [Complete_sync]'s Glm_chat seam route it
     through [Http_error.empty_completion_error ~stop_reason] exactly like the
     sibling Openai_chat seam, so an overflow empty turn reaches
     [Retry.verdict_of_empty_completion] as [ContextWindowExceeded] rather
     than provider-parse-failure (the #2659/#2696 classifier was previously
     unreachable on the GLM path). Malformed JSON and GLM provider errors
     ([check_glm_error_json]) still raise [Glm_api_error]. *)
  let json =
    try Json_util.from_string_bounded_exn body with
    | Yojson.Json_error msg -> raise (glm_parse_error msg)
  in
  match check_glm_error_json json with
  | Some err -> raise (Glm_api_error err)
  | None ->
    (try
       match
         Backend_openai_parse.parse_openai_response_result_json
           ~content_inline_reasoning
           json
       with
       | Ok resp -> Ok (json, extract_reasoning_content_json resp json)
       | Error _ as typed -> typed
     with
     | Yojson.Safe.Util.Type_error (msg, _) -> raise (glm_parse_error msg)
     | Yojson.Safe.Util.Undefined (msg, _) -> raise (glm_parse_error msg))
;;

let parse_response_result ?content_inline_reasoning body =
  parse_response_with_json ?content_inline_reasoning body |> Result.map snd
;;
