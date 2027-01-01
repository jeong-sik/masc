type part =
  | Text of string
  | Other of Yojson.Safe.t

type content =
  | Scalar of string
  | Parts of part list

type answered =
  | Tool_call_id of string
  | Tool_name of string

type t =
  | System of string
  | User of
      { content : content
      ; images : string list
      }
  | Assistant of
      { content : content option
      ; reasoning : (string * Yojson.Safe.t) list
      ; tool_calls : Yojson.Safe.t list
      }
  | Tool of
      { answers : answered
      ; text : string
      ; images : string list
      }

(* ── Chat templates that own the first system message ──── *)

let quoted text = Yojson.Safe.to_string (`String text)

let quote_text = function
  | Scalar text -> Scalar (quoted text)
  | Parts parts ->
    Parts
      (List.map
         (function
           | Text text -> Text (quoted text)
           | Other _ as media -> media)
         parts)
;;

let enclose_tool_response = function
  | Scalar text -> Scalar ("<tool_response>\n" ^ text ^ "\n</tool_response>")
  | Parts parts -> Parts ((Text "<tool_response>" :: parts) @ [ Text "</tool_response>" ])
;;

let within_template (policy : Message_origin_lowering.policy) ~(origin : Types.message_origin) content =
  match policy with
  | Preserve_positions | Omit_historical_system_context | Turn_scoped_system_context -> content
  | Initial_system_native_tools | Initial_system_tool_response_media ->
    (match origin with
     | Conversation | Outside_context -> quote_text content
     | Tool_result_followup -> enclose_tool_response content
     | System_context | Historical_system_context | Recovery_instruction | Agent_instruction ->
       content)
;;

type system_placement = No_prompt | Separate | Combined

let place_system_prompt (policy : Message_origin_lowering.policy) prompt messages =
  match prompt with
  | None -> messages, No_prompt
  | Some prompt when Api_common.string_is_blank prompt -> messages, No_prompt
  | Some prompt ->
    let prompt = Utf8_sanitize.sanitize prompt in
    (match policy, messages with
     | (Initial_system_native_tools | Initial_system_tool_response_media), System first :: rest ->
       System (prompt ^ "\n\n" ^ first) :: rest, Combined
     | ( (Initial_system_native_tools | Initial_system_tool_response_media)
       , ([] | (User _ | Assistant _ | Tool _) :: _) )
     | (Preserve_positions | Omit_historical_system_context | Turn_scoped_system_context), _ ->
       System prompt :: messages, Separate)
;;

let with_system_prompt policy prompt messages =
  fst (place_system_prompt policy prompt messages)
;;

(* ── JSON ──────────────────────────────────────────────── *)

let text_fields text = [ "type", `String "text"; "text", `String text ]

let part_to_json = function
  | Text text -> `Assoc (text_fields text)
  | Other json -> json
;;

let content_to_json = function
  | Scalar text -> `String text
  | Parts parts -> `List (List.map part_to_json parts)
;;

let content_of = function
  | System text | Tool { text; _ } -> Some (Scalar text)
  | User { content; _ } -> Some content
  | Assistant { content; _ } -> content
;;

let list_field name = function
  | [] -> []
  | values -> [ name, `List values ]
;;

let image_field images = list_field "images" (List.map (fun data -> `String data) images)

let answered_field = function
  | Tool_call_id id -> "tool_call_id", `String id
  | Tool_name name -> "tool_name", `String name
;;

let with_content message content : Yojson.Safe.t =
  let role name = "role", `String name in
  let content = "content", content in
  `Assoc
    (match message with
     | System _ -> [ role "system"; content ]
     | User { images; content = _ } -> role "user" :: content :: image_field images
     | Assistant { reasoning; tool_calls; content = _ } ->
       list_field "tool_calls" tool_calls @ reasoning @ [ role "assistant"; content ]
     | Tool { answers; images; text = _ } ->
       role "tool" :: answered_field answers :: content :: image_field images)
;;

let to_json message =
  with_content message (Option.fold ~none:`Null ~some:content_to_json (content_of message))
;;

(* ── Prompt cache ──────────────────────────────────────── *)

type cache_mark =
  | Cache_control of Yojson.Safe.t
  | Explicit_breakpoint

let mark_field = function
  | Cache_control value -> "cache_control", value
  | Explicit_breakpoint -> "prompt_cache_breakpoint", `Assoc [ "mode", `String "explicit" ]
;;

let may_carry mark message =
  match mark, message with
  | Explicit_breakpoint, Assistant _ -> false
  | Explicit_breakpoint, (System _ | User _ | Tool _)
  | Cache_control _, (System _ | User _ | Assistant _ | Tool _) -> true
;;

(* Write a list as JSON with the mark on the last item that [marked] can mark. *)
let mark_last_item ~marked ~plain items =
  let rec from_the_end after = function
    | [] -> None
    | item :: before ->
      (match marked item with
       | Some json -> Some (List.rev_append (List.map plain before) (json :: after))
       | None -> from_the_end (plain item :: after) before)
  in
  from_the_end [] (List.rev items)
;;

let marked_text mark text =
  if Api_common.string_is_blank text
  then None
  else Some (`Assoc (text_fields text @ [ mark_field mark ]))
;;

let marked_part mark = function
  | Text text -> marked_text mark text
  | Other _ -> None
;;

let marked_content mark = function
  | Scalar text -> Option.map (fun part -> [ part ]) (marked_text mark text)
  | Parts parts -> mark_last_item ~marked:(marked_part mark) ~plain:part_to_json parts
;;

let marked_message mark message =
  if may_carry mark message
  then
    Option.bind (content_of message) (marked_content mark)
    |> Option.map (fun parts -> with_content message (`List parts))
  else None
;;

let mark_last mark messages =
  mark_last_item ~marked:(marked_message mark) ~plain:to_json messages
;;
