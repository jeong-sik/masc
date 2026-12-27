(* See gemini_wire.mli for module rationale. *)

open Types
open Result.Syntax
module Json = Gemini_json

type gemini_terminal_reason =
  | Gemini_candidate_finish_reason of string
  | Gemini_prompt_block_reason of string

type gemini_chunk =
  { gem_model : string option
  ; gem_parts : Gemini_part.t list
  ; gem_finish_reason : gemini_terminal_reason option
  ; gem_usage : api_usage option
  ; gem_reasoning_tokens : int option
  ; gem_tool_use_prompt_tokens : int option
  ; gem_total_token_mismatch : (int * int) option
  }

type gemini_unsupported_response = Gemini_multiple_candidates of { count : int }

type gemini_sse_parse_result =
  | Gemini_chunk of gemini_chunk
  | Gemini_provider_error of
      { message : string
      ; error_type : string option
      ; provider_status : Types.provider_status option
      ; report : Types.provider_report
      ; raw : string
      }
  | Gemini_unsupported_part of
      { part : Gemini_part.unsupported
      ; raw : string
      }
  | Gemini_unsupported_response of
      { response : gemini_unsupported_response
      ; raw : string
      }
  | Gemini_parse_failed of
      { reason : string
      ; raw : string
      }

let gemini_unsupported_response_wire_name = function
  | Gemini_multiple_candidates _ -> "candidates"
;;

type refusal =
  | Malformed of string
  | Unsupported_part of Gemini_part.unsupported
  | Unsupported_response of gemini_unsupported_response

let malformed read = Result.map_error (fun reason -> Malformed reason) read

(* The one candidate and why it ended, or why the prompt was blocked. A blocked
   prompt has no candidate. *)
let read_candidate payload =
  let* candidates =
    malformed (Json.(optional list) ~path:"gemini" "candidates" payload)
  in
  match Option.value candidates ~default:[] with
  | [ candidate ] ->
    let path = "gemini.candidates[0]" in
    let* candidate = malformed (Json.object_ ~path candidate) in
    let+ finish_reason = malformed (Json.(optional text) ~path "finishReason" candidate) in
    ( candidate
    , (match finish_reason with
       | None | Some "" -> None
       | Some reason -> Some (Gemini_candidate_finish_reason reason)) )
  | _ :: _ as candidates ->
    Error
      (Unsupported_response
         (Gemini_multiple_candidates { count = List.length candidates }))
  | [] ->
    let* feedback =
      malformed (Json.(required object_) ~path:"gemini" "promptFeedback" payload)
    in
    let+ reason =
      malformed
        (Json.(required filled_text) ~path:"gemini.promptFeedback" "blockReason" feedback)
    in
    [], Some (Gemini_prompt_block_reason reason)
;;

(* The JSON of each part. Only the chunk that ends the answer may leave its
   content out. *)
let part_values ~ended candidate =
  let member read ~path key fields =
    if ended
    then Json.optional read ~path key fields
    else Result.map Option.some (Json.required read ~path key fields)
  in
  let path = "gemini.candidates[0]" in
  let* content = member Json.object_ ~path "content" candidate in
  let+ parts =
    match content with
    | None -> Ok None
    | Some content -> member Json.list ~path:(path ^ ".content") "parts" content
  in
  Option.value parts ~default:[]
;;

(* A malformed part is reported even when a part of an unsupported kind comes
   before it. *)
let read_parts values =
  let rec read position parts unsupported = function
    | [] ->
      (match unsupported with
       | None -> Ok (List.rev parts)
       | Some kind -> Error (Unsupported_part kind))
    | value :: rest ->
      let* part = malformed (Gemini_part.read ~position value) in
      (match part with
       | Gemini_part.Part part -> read (position + 1) (part :: parts) unsupported rest
       | Gemini_part.Unsupported kind ->
         let first = if Option.is_some unsupported then unsupported else Some kind in
         read (position + 1) parts first rest)
  in
  read 0 [] None values
;;

(* Usage is cumulative, and a later report may hold only some of the counts.
   What is carried on is the counts as Gemini sent them, before
   {!Gemini_usage.billed} adds them up, so an update cannot add thoughts or
   tool prompts twice. *)
let read_usage ~(previous : Gemini_usage.t) payload =
  let* report = Json.(optional object_) ~path:"gemini" "usageMetadata" payload in
  match report with
  | None -> Ok None
  | Some report ->
    let count read key = Json.optional read ~path:"gemini.usageMetadata" key report in
    let* prompt = count Json.clamped_count "promptTokenCount" in
    let* candidates = count Json.clamped_count "candidatesTokenCount" in
    let* thoughts = count Json.natural "thoughtsTokenCount" in
    let* cached = count Json.clamped_count "cachedContentTokenCount" in
    let* reported = count Json.natural "totalTokenCount" in
    let+ tool_prompt = count Json.natural "toolUsePromptTokenCount" in
    let latest count before = if Option.is_some count then count else before in
    let usage : Gemini_usage.t =
      { prompt = Option.value prompt ~default:previous.prompt
      ; candidates = Option.value candidates ~default:previous.candidates
      ; cached = Option.value cached ~default:previous.cached
      ; thoughts = latest thoughts previous.thoughts
      ; tool_prompt = latest tool_prompt previous.tool_prompt
      }
    in
    Some (usage, Gemini_usage.total_mismatch usage ~reported)
;;

(* The chunk, and the counts so far when it reports any. *)
let read_payload ~previous json =
  let* payload = malformed (Json.object_ ~path:"gemini_sse_payload" json) in
  let* gem_model =
    malformed (Json.(optional text) ~path:"gemini" "modelVersion" payload)
  in
  let* candidate, gem_finish_reason = read_candidate payload in
  let* values =
    malformed (part_values ~ended:(Option.is_some gem_finish_reason) candidate)
  in
  let* gem_parts = read_parts values in
  let+ report = malformed (read_usage ~previous payload) in
  let usage = Option.map fst report in
  let extra (count : Gemini_usage.t -> int option) = Option.bind usage count in
  ( { gem_model
    ; gem_parts
    ; gem_finish_reason
    ; gem_usage = Option.map Gemini_usage.billed usage
    ; gem_reasoning_tokens = extra (fun usage -> usage.thoughts)
    ; gem_tool_use_prompt_tokens = extra (fun usage -> usage.tool_prompt)
    ; gem_total_token_mismatch = Option.bind report snd
    }
  , usage )
;;

let gemini_provider_error_of_json ~raw json =
  Option.map
    (fun (envelope : Openai_error_envelope.t) ->
      Gemini_provider_error
        { message = envelope.message
        ; error_type = envelope.error_type
        ; provider_status = envelope.provider_status
        ; report = envelope.report
        ; raw
        })
    (Option.bind
       (Json_util.assoc_member_opt "error" json)
       Openai_error_envelope.of_error_value)
;;

let parse_frame ~previous ~on_usage raw =
  match Json_util.from_string_bounded_exn raw with
  | exception Yojson.Json_error message ->
    Gemini_parse_failed { raw; reason = "json_error: " ^ message }
  | exception Invalid_argument message ->
    Gemini_parse_failed { raw; reason = "json_invalid_argument: " ^ message }
  | json ->
    (match gemini_provider_error_of_json ~raw json with
     | Some provider_error -> provider_error
     | None ->
       (match read_payload ~previous json with
        | Ok (chunk, usage) ->
          Option.iter (on_usage json) usage;
          Gemini_chunk chunk
        | Error (Malformed reason) -> Gemini_parse_failed { raw; reason }
        | Error (Unsupported_part part) -> Gemini_unsupported_part { raw; part }
        | Error (Unsupported_response response) ->
          Gemini_unsupported_response { raw; response }))
;;

let parse_gemini_sse_chunk raw =
  parse_frame ~previous:Gemini_usage.none ~on_usage:(fun _json _usage -> ()) raw
;;

let stream_parser ~on_usage_json =
  let so_far = ref Gemini_usage.none in
  let on_usage json usage =
    so_far := usage;
    on_usage_json json
  in
  fun raw -> parse_frame ~previous:!so_far ~on_usage raw
;;
