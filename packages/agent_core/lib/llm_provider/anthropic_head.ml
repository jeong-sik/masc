let system ~cache_control (config : Provider_config.t) =
  match config.system_prompt with
  | Some prompt when not (Api_common.string_is_blank prompt) ->
    let text = Utf8_sanitize.sanitize prompt in
    if not config.cache_system_prompt
    then Some (`String text)
    else (
      let texts =
        match config.kind, config.system_prompt_cache_prefix with
        | Provider_config.Anthropic, Some prefix ->
          let prefix = Utf8_sanitize.sanitize prefix in
          let length = String.length prefix in
          (* Verify the caller's exact prefix, never infer a boundary from
             prompt wording. A sanitized matching prefix ends at a UTF-8
             boundary; an override that replaced it stays one complete block. *)
          if not (Api_common.string_is_blank prefix)
             && length < String.length text
             && String.starts_with ~prefix text
          then [ prefix; String.sub text length (String.length text - length) ]
          else [ text ]
        | Provider_config.Anthropic, None
        | ( ( Provider_config.Kimi
            | Provider_config.OpenAI_compat
            | Provider_config.Ollama
            | Provider_config.Gemini
            | Provider_config.Glm )
          , (Some _ | None) ) -> [ text ]
      in
      let block index text =
        let marker =
          match cache_control with
          | Some marker when index = 0 -> [ "cache_control", marker ]
          | Some _ | None -> []
        in
        `Assoc ([ "type", `String "text"; "text", `String text ] @ marker)
      in
      Some (`List (List.mapi block texts)))
  | Some _ | None -> None
;;

(* The Anthropic Messages API rejects a tool whose input_schema carries a
   combinator at the top level, answering the whole request with a 400:
   "tools.N.custom.input_schema: input_schema does not support oneOf, allOf,
   or anyOf at the top level". Nested uses are accepted, so this drops only
   the top level.

   masc emits one: [config/tools/tool_execute.toml] declares [[one_of]] blocks
   for "argv or command, not both", which the TOML reader renders as a
   top-level [oneOf] sitting next to [type]/[properties]. Measured 2026-09-09,
   every turn of every anthropic keeper lane failed on this alone (release
   v0.35.1/v0.35.2), making the lane unusable end to end.

   What is lost is the model's hint, not the rule. The dispatcher's
   [[params]] validation remains the authority for what a tool accepts, so a
   model that names both command and argv is answered by the tool instead of
   being told in advance. Same rationale as the OpenAI projection in
   backend_openai_serialize.ml, except Anthropic's restriction is
   provider-wide rather than model-specific, and the Kimi endpoint served
   through the same wire accepts the top level (verified live). *)
let is_combinator (key, _) = List.mem key [ "oneOf"; "anyOf"; "allOf" ]

let without_top_level_combinators schema =
  match List.filter (fun field -> not (is_combinator field)) schema with
  (* A schema that was only combinators would strip to [{}], which the API
     rejects for not being an object schema; MCP-sourced tools flow their
     input_schema through this path verbatim, so pin the type rather than
     trust every external server to carry one. *)
  | fields when not (List.mem_assoc "type" fields) -> ("type", `String "object") :: fields
  | fields -> fields
;;

let tool_for_anthropic = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (function
           | "input_schema", `Assoc schema when List.exists is_combinator schema ->
             "input_schema", `Assoc (without_top_level_combinators schema)
           | field -> field)
         fields)
  | tool -> tool
;;

let tools (config : Provider_config.t) tools =
  match config.kind with
  | Provider_config.Anthropic -> List.map tool_for_anthropic tools
  | Provider_config.Kimi
  | Provider_config.OpenAI_compat
  | Provider_config.Ollama
  | Provider_config.Gemini
  | Provider_config.Glm -> tools
;;

let is_deferred = function
  | `Assoc fields -> List.assoc_opt "defer_loading" fields = Some (`Bool true)
  | _ -> false
;;

let all_deferred tools = List.for_all is_deferred tools

let holds_marker = function
  | `Assoc fields -> List.mem_assoc "cache_control" fields
  | _ -> false
;;

let mark_last_loaded_tool ~cache_control tools =
  let rec mark = function
    | [] -> []
    | tool :: earlier when is_deferred tool -> tool :: mark earlier
    | `Assoc fields :: earlier ->
      (* The marker of the request replaces the caller's: its lifetime decides
         how the response's writes are accounted for. *)
      let fields = List.filter (fun (key, _) -> not (String.equal key "cache_control")) fields in
      `Assoc (("cache_control", cache_control) :: fields) :: earlier
    | tool :: earlier -> tool :: earlier
  in
  List.rev (mark (List.rev tools))
;;

(* This models the API's own prefix check — top-level [system] text and the
   [tools] set — not the wire bytes: parameters outside those
   ([output_config], [tool_choice], [thinking] settings, sampling, budgets)
   and [cache_control] markers are not part of the check, so hashing them
   would drop thinking the API accepts and force needless regeneration.

   The system prompt keeps the form it has on the wire: a string, or a list of
   text blocks when [cache_system_prompt] is set. The API documents a change
   of the top-level system string or blocks as invalid, and says nothing on
   whether a string and the same text as one block count as equal. Treating
   them as different drops thinking once when the option is toggled, while
   treating them as equal would send a block the API may reject with an
   unretryable 400. For the same reason splitting the prompt into two blocks
   counts as a change even when the text is identical. *)
let digested ~tools:offered config =
  let system =
    Option.map (fun system -> "system", system) (system ~cache_control:None config)
  in
  let tools =
    match offered with
    | [] -> None
    | _ :: _ -> Some ("tools", `List (tools config offered))
  in
  List.filter_map Fun.id [ system; tools ]
;;
