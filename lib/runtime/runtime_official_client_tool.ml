type terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

let host_stop_failed = function
  | Terminal_tool_boundary { outcome = Terminal_failed _; _ } -> true
  | Terminal_tool_boundary
      { outcome = Terminal_completed | Durable_stimulus_deferred; _ } -> false
;;

let prefer_host_stop ~previous stop =
  let rank = function
    | Terminal_tool_boundary { outcome = Terminal_failed _; _ } -> 2
    | Terminal_tool_boundary { outcome = Terminal_completed; _ } -> 1
    | Terminal_tool_boundary { outcome = Durable_stimulus_deferred; _ } -> 0
  in
  if rank stop > rank previous then stop else previous
;;

type dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type loading =
  | Upfront
  | On_demand

type result_bound =
  | Bounded_bytes of int
  | Unbounded

type dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : loading
  ; result_bound : result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Agent_core.Tool.effect_contract
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

let dynamic_tool_bytes tools =
  List.fold_left
    (fun acc tool ->
       acc
       + String.length tool.name
       + String.length tool.description
       + String.length (Yojson.Safe.to_string tool.input_schema))
    0
    tools
;;

let upfront_tools tools =
  List.filter
    (fun tool ->
       match tool.loading with
       | Upfront -> true
       | On_demand -> false)
    tools
;;

(* Wire schemas: Codex DynamicToolCallOutputContentItem (inputText/inputImage),
   MCP ImageContent (image/data/mimeType). Both consume the same typed producer
   result; neither may silently turn a non-text result into successful prose. *)
type content_transport = Codex | Mcp

(* The media types an official-client image item accepts. Both transports
   close on the same set: the Codex app-server item and the Claude Code MCP
   ImageContent. [validate_image_inputs] reads it from here so a turn image and
   a tool-result image are never judged by two lists that drift apart. *)
let official_client_image_media_types =
  [ "image/png"; "image/jpeg"; "image/gif"; "image/webp" ]
;;

(* Reads the whole image twice: once for a newline, once to decode it. One
   megabyte of Base64 costs about 10 ms, so what calls this below runs on the
   pool. *)
let validate_base64_image_data data =
  if String.trim data = "" then Error "must not be empty"
  else if String.exists (fun c -> c = '\n' || c = '\r') data then Error "must not contain newlines"
  else match Base64.decode data with
    | Ok _ -> Ok ()
    | Error _ -> Error "must contain valid Base64 data"
;;

type image_input =
  { media_type : string
  ; base64_data : string
  }

(* Fail closed before the client starts. A malformed image reaches the provider
   as a 400, or comes back as a turn rejection, several seconds later with the
   turn already started and the error attributed to the model or the thread
   rather than to the caller that built the image. *)
let validate_image_input ~where image =
  if not (List.mem image.media_type official_client_image_media_types)
  then
    Error
      (Printf.sprintf
         "%s.media_type %S is not one of %s"
         where
         image.media_type
         (String.concat ", " official_client_image_media_types))
  else (
    match validate_base64_image_data image.base64_data with
    | Error detail -> Error (where ^ ".base64_data " ^ detail)
    | Ok () -> Ok ())
;;

(* A caller cancelled during the check still gets its answer: the tool whose
   result is checked has already run, and what records that comes after. *)
let check_on_pool ~name check = Domain_pool_ref.submit_cpu_to_end_or_inline ~name check

let validate_image_inputs images =
  let rec loop index = function
    | [] -> Ok ()
    | image :: rest ->
      (match validate_image_input ~where:(Printf.sprintf "images[%d]" index) image with
       | Error _ as error -> error
       | Ok () -> loop (index + 1) rest)
  in
  match images with
  | [] -> Ok ()
  | _ :: _ -> check_on_pool ~name:__FUNCTION__ (fun () -> loop 0 images)
;;

(* Both transports send the fallback as one item, even when it is empty.
   An explicit list, including an empty one, already is the payload. *)
let visible_blocks ~content ~content_blocks =
  match content_blocks with
  | None -> [ Llm_provider.Types.Text content ]
  | Some blocks -> blocks
;;

let project_content_in_place transport ~content ~content_blocks =
  let blocks = visible_blocks ~content ~content_blocks in
  (* [Api_common.content_block_to_json] sanitizes every Text it serializes, so
     a block that reaches a provider through the canonical path can never carry
     invalid UTF-8. This path writes the client's JSON itself; without the same
     call a tool could emit bytes the app-server or MCP client refuses to parse
     after the tool has already run. *)
  let text value =
    let value = Llm_provider.Utf8_sanitize.sanitize value in
    match transport with
    | Codex -> `Assoc ["type", `String "inputText"; "text", `String value]
    | Mcp -> `Assoc ["type", `String "text"; "text", `String value]
  in
  let unsupported kind = Error ("official-client tool result cannot deliver " ^ kind) in
  let malformed detail = Error ("official-client tool result image " ^ detail) in
  (* Fail closed on this side of the process boundary. The producer has already
     run, so a payload the app-server or the MCP client rejects comes back as a
     turn failure seconds later, attributed to the thread rather than to the
     tool that built it -- and with the tool's effect already applied. The
     initial-image path refuses the same shapes before dispatch; a tool result
     is model input too. *)
  let base64_payload ~media_type data =
    match validate_base64_image_data data with
    | Ok () -> Ok (media_type,data)
    | Error detail -> malformed ("base64 data " ^ detail)
  in
  let checked_base64 ~media_type data =
    if not (List.mem media_type official_client_image_media_types)
    then
      malformed
        (Printf.sprintf
           "media type %S is not one of %s"
           media_type
           (String.concat ", " official_client_image_media_types))
    else base64_payload ~media_type data
  in
  let project = function
    | Llm_provider.Types.Text value -> Ok (text value)
    | Llm_provider.Types.Image {media_type; source} ->
      (match transport, source with
       | Codex, Llm_provider.Types.Base64 data ->
         Result.map
           (fun (media_type, data) -> `Assoc
              ["type", `String "inputImage";
               "imageUrl", `String ("data:" ^ media_type ^ ";base64," ^ data)])
           (checked_base64 ~media_type data)
       | Codex, Url url -> Ok (`Assoc ["type", `String "inputImage"; "imageUrl", `String url])
       (* MCP's own ImageContent leaves the media-type set open, but the client
          behind this transport does not: Claude Code refuses anything outside
          the shared set before it spawns. Letting a tool result through here
          would reach the provider in a format the initial-image path already
          rejects, and fail the turn after the tool ran. *)
       | Mcp, Llm_provider.Types.Base64 data ->
         Result.map
           (fun (media_type, data) -> `Assoc
              ["type", `String "image"; "mimeType", `String media_type;
               "data", `String data])
           (checked_base64 ~media_type data)
       | (Codex | Mcp), File_id _ -> unsupported "file-id image content"
       | Mcp, Url _ -> unsupported "URL image content over MCP")
    | Llm_provider.Types.Audio _ -> unsupported "audio content"
    | Llm_provider.Types.Document _ -> unsupported "document content"
    | Llm_provider.Types.Thinking _
    | Llm_provider.Types.ReasoningDetails _
    | Llm_provider.Types.RedactedThinking _ -> unsupported "reasoning content as a tool result"
    | Llm_provider.Types.ToolReference _ as block ->
      Ok (Llm_provider.Api_common.content_block_to_json block)
    | Llm_provider.Types.ToolUse _
    | Llm_provider.Types.ToolResult _ -> unsupported "nested tool-call content"
  in
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | block :: rest ->
      match project block with
      | Error detail -> Error detail
      | Ok item -> loop (item :: acc) rest
  in
  loop [] blocks

let project_content transport ~content ~content_blocks =
  check_on_pool ~name:__FUNCTION__ (fun () ->
    project_content_in_place transport ~content ~content_blocks)
;;

let codex_content_items = project_content Codex
let mcp_content = project_content Mcp

let mcp_tool_result_content ~success ~content ~content_blocks =
  match mcp_content ~content ~content_blocks with
  | Ok items -> items, not success
  | Error detail ->
    ( [ `Assoc [ "type", `String "text"; "text", `String detail ]
      ; `Assoc [ "type", `String "text"; "text", `String (Llm_provider.Utf8_sanitize.sanitize content) ]
      ]
    , true )

(* The fallback and the projected items can differ. Allow room for the
   larger text representation when placing a notice within the text budget. *)
let result_text_bytes (result : dynamic_tool_result) =
  let length s = String.length (Llm_provider.Utf8_sanitize.sanitize s) in
  let original = length result.content in
  match result.content_blocks with
  | None -> original
  | Some items ->
    let add n (block : Llm_provider.Types.content_block) =
      match block with
      | Text value -> n + length value
      | Image _ | Audio _ | Document _ | Thinking _ | ReasoningDetails _
      | RedactedThinking _ | ToolUse _ | ToolReference _ | ToolResult _ -> n
    in
    max original (List.fold_left add 0 items)
;;

let append_host_text (result : dynamic_tool_result) ~text ~limit ~on_response_sent =
  (* Sanitized here for the reason [response_observer] states: it binds an
     observer only for text that needs no repair, and text that reaches the
     client repaired would leave the original result's observer unbound. The
     limit is judged on the sanitized text because repair can make it longer. *)
  let text = Llm_provider.Utf8_sanitize.sanitize text in
  let fits =
    match limit with
    | Unbounded -> true
    | Bounded_bytes bytes -> result_text_bytes result + String.length text <= bytes
  in
  if not fits
  then None
  else
    let blocks = visible_blocks ~content:result.content ~content_blocks:result.content_blocks in
    Some
      { result with
        content_blocks = Some (blocks @ [ Llm_provider.Types.Text text ])
      ; on_response_sent =
          Some
            (fun () ->
              Option.iter (fun observe -> observe ()) result.on_response_sent;
              on_response_sent ())
      }

let response_observer transport (result : dynamic_tool_result) =
  match result.on_response_sent with
  | None -> None
  | Some observer ->
    let text_is_valid () = match result.content_blocks with
      | None -> String_util.is_valid_utf8 result.content
      | Some blocks -> List.for_all (function
          | Llm_provider.Types.Text text -> String_util.is_valid_utf8 text
          | Llm_provider.Types.Image _ | Audio _ | Document _ | Thinking _
          | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolReference _ | ToolResult _ -> true) blocks in
    let sent_as_it_is =
      check_on_pool ~name:__FUNCTION__ (fun () ->
        text_is_valid ()
        && Result.is_ok
             (project_content_in_place transport ~content:result.content
                ~content_blocks:result.content_blocks))
    in
    if sent_as_it_is then Some observer else None

let notify_response_sent observer =
  Option.iter (fun observer ->
    try observer () with exn ->
      if Keeper_operator_interrupt.is_operator_interrupt exn then raise exn;
      Llm_provider.Reserved_exn.reraise_if_reserved exn;
      Log.Runtime_agent.warn "official-client response observer failed after write: %s"
        (Printexc.to_string exn)) observer
