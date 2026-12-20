open Types

type policy =
  | Preserve_positions
  | Omit_historical_system_context
  | Turn_scoped_system_context
  | Initial_system_native_tools
  | Initial_system_tool_response_media

type error =
  | Unsupported_codec
  | Missing_caller_query
  | Invalid_control_role of { message_index : int; role : Types.role }
  | Non_text_control of { message_index : int }
  | Invalid_system_frame
  | Invalid_user_frame
  | Context_must_follow_user of { message_index : int }
  | Context_must_precede_assistant of { message_index : int }
[@@deriving show]

let error_to_string = function
  | Unsupported_codec -> "declared control lowering is unsupported by this request codec"
  | Missing_caller_query -> "initial-system template requires an actual caller query"
  | Invalid_control_role {message_index; role} ->
    Printf.sprintf "control at history index %d has invalid role %s"
      message_index (Types.role_to_string role)
  | Non_text_control {message_index} ->
    Printf.sprintf "control at history index %d is not representable as system text"
      message_index
  | Invalid_system_frame -> "initial system frame must have scalar text content"
  | Invalid_user_frame -> "user message has invalid wire content"
  | Context_must_follow_user {message_index} ->
    Printf.sprintf "turn-scoped context at history index %d must follow a user/tool-result span" message_index
  | Context_must_precede_assistant {message_index} ->
    Printf.sprintf "turn-scoped context at history index %d must precede an assistant or end the request" message_index
;;

(* An Anthropic turn leaves its context in the history as
   [Historical_system_context] (Pipeline stores it for that kind only), and an
   Anthropic request sends the row back in place so its prefix only grows.
   Every other provider sends only the current context (RFC-AC-041 section
   3.2), so a lane switch does not resend each past Anthropic turn's context. *)
let preserve_policy = function
  | Provider_config.Anthropic -> Preserve_positions
  | Provider_config.(Kimi | OpenAI_compat | Ollama | Gemini | Glm) -> Omit_historical_system_context
;;

let policy_for_provider_config (config : Provider_config.t) =
  let declared =
    match Provider_config.capabilities_for_config_model config with
    | Some {Capabilities.reasoning_replay_override=Force_initial_system_latest_user_turn_tool_calls;_} -> `Initial
    | Some {Capabilities.reasoning_replay_override=Force_turn_scoped_system_context_preserve_always;_} -> `Turn_scoped
    | Some {Capabilities.reasoning_replay_override=
        (Default_reasoning_replay | Force_preserve_responses_text | Force_no_replay | Force_drop_without_tool_preserve_with_tool
         | Force_latest_user_turn_tool_calls | Force_preserve_always | Force_preserve_with_request_tools);_}
    | None -> `Preserve
  in
  match declared, Provider_http_codec.of_config config with
  | `Preserve, _ -> Ok (preserve_policy config.kind)
  | `Initial, (Openai_chat | Glm_chat) -> Ok Initial_system_tool_response_media
  | `Initial, Ollama_chat -> Ok Initial_system_native_tools
  | `Turn_scoped, Anthropic_messages -> Ok Turn_scoped_system_context
  | `Initial, (Anthropic_messages | Gemini_generate_content | Openai_responses)
  | `Turn_scoped, (Openai_chat | Glm_chat | Ollama_chat | Gemini_generate_content | Openai_responses) ->
    Error Unsupported_codec
;;

type 'source lowered = { messages : 'source Types.message_with list; source_indices : int list }
type t = Types.media_source lowered

(* Only an ordinary caller User opens the semantic query boundary. The wire
   adapter must preserve this boundary when it lowers control messages. *)
let is_caller_query (message : _ Types.message_with) =
  match message.role, message.origin with
  | User, Conversation -> true
  | (System | Assistant | Tool), _
  | User, (System_context | Historical_system_context | Recovery_instruction
          | Tool_result_followup | Agent_instruction | Outside_context) -> false
;;

let text_content ~message_index content =
  let rec collect texts = function
    | [] -> Ok (String.concat "\n" (List.rev texts))
    | Text text :: rest -> collect (text :: texts) rest
    | (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
      | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _) :: _ ->
      Error (Non_text_control {message_index})
  in
  collect [] content
;;

let historical_outside_context_metadata_key = "agent_core.historical_outside_context"

let mark_historical_outside_context metadata =
  (historical_outside_context_metadata_key, `Bool true)
  :: List.filter
       (fun (key, _) -> not (String.equal key historical_outside_context_metadata_key))
       metadata
;;

let is_historical_outside_context (message : _ Types.message_with) =
  match List.assoc_opt historical_outside_context_metadata_key message.metadata with
  | Some (`Bool true) -> true
  | Some (`Bool false | `Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
  | None -> false
;;

let is_turn_scoped_context policy (message : _ Types.message_with) =
  match policy, message.origin with
  | Turn_scoped_system_context, System_context -> true
  | Turn_scoped_system_context, Historical_system_context ->
    not (is_historical_outside_context message)
  | Turn_scoped_system_context,
    (Conversation | Recovery_instruction | Tool_result_followup | Agent_instruction | Outside_context)
  | (Preserve_positions | Omit_historical_system_context | Initial_system_native_tools
    | Initial_system_tool_response_media), _ -> false
;;

type native_role = Native_user | Native_assistant | Native_system

let native_role policy (message : _ Types.message_with) =
  if is_turn_scoped_context policy message then Native_system
  else match message.role with Assistant -> Native_assistant | User | System | Tool -> Native_user
;;

let anthropic_message_header policy message =
  match native_role policy message with
  | Native_system -> ["role",`String "system"; "clear_at",`String "next_user_message"]
  | Native_user -> ["role",`String "user"]
  | Native_assistant -> ["role",`String "assistant"]
;;

let indexed messages = List.mapi (fun index message -> index, message) messages

(* Each validation error refers to the input occurrence, even when one
   or more earlier context groups have expired. *)
let validate_placement policy ~(message_of : _ -> _ Types.message_with) rows =
  match policy with
  | Preserve_positions | Omit_historical_system_context | Initial_system_native_tools
  | Initial_system_tool_response_media -> Ok ()
  | Turn_scoped_system_context ->
    let context row = is_turn_scoped_context policy (message_of row) in
    let rec group = function
      | (message_index, row) :: rest when context row ->
        let message = message_of row in
        (match message.role, message.content with
         | (Assistant | Tool), _ -> Error (Invalid_control_role {message_index; role=message.role})
         | (User | System), [] -> Error (Non_text_control {message_index})
         | (User | System), _ :: _ ->
           Result.bind (text_content ~message_index message.content) (fun _ -> group rest))
      | rest -> Ok rest
    in
    let rec loop previous = function
      | [] -> Ok ()
      | ((message_index, row) :: _ as run) when context row ->
        (match previous with
         | Some Native_user ->
           Result.bind (group run) (function
             | [] -> Ok ()
             | (_, next) :: _ as remaining ->
               (match native_role policy (message_of next) with
                | Native_assistant -> loop (Some Native_system) remaining
                | Native_user | Native_system -> Error (Context_must_precede_assistant {message_index})))
         | None | Some (Native_assistant | Native_system) -> Error (Context_must_follow_user {message_index}))
      | (_, row) :: rest -> loop (Some (native_role policy (message_of row))) rest
    in
    loop None rows
;;

let validate_turn_scoped_contexts policy messages =
  match policy with
  | Turn_scoped_system_context -> validate_placement policy ~message_of:Fun.id (indexed messages)
  | Preserve_positions | Omit_historical_system_context | Initial_system_native_tools
  | Initial_system_tool_response_media -> Ok ()
;;

(* A turn-scoped context row is current only inside its own turn: after the
   user span that opened the turn and before the assistant response that
   answers it. The wire's own [clear_at = next_user_message] states this
   scope, so a row the composition cannot place that way is spent — a later
   user message already cleared it — and a request drops it instead of
   refusing, because a refused request repeats identically on every retry
   and stops the lane (#49549). A group the wire can carry keeps its place
   and its prefix. Placement is read from native roles, so a group followed
   by a tool-result span is as spent as one followed by a fresh caller. *)
let keep_placed_turn_scoped_contexts policy ~message_of messages =
  let rows = indexed messages in
  let message_of (_, row) = message_of row in
  match policy with
  | Preserve_positions | Omit_historical_system_context | Initial_system_native_tools
  | Initial_system_tool_response_media -> rows
  | Turn_scoped_system_context ->
    let context row = is_turn_scoped_context policy (message_of row) in
    let rec loop kept_rev previous = function
      | [] -> List.rev kept_rev
      | row :: rest when context row ->
        let rec group run = function
          | next :: more when context next -> group (next :: run) more
          | remaining -> run, remaining
        in
        let run_rev, remaining = group [row] rest in
        let answered = match remaining with
          | [] -> true
          | next :: _ -> native_role policy (message_of next) = Native_assistant
        in
        if answered && previous = Some Native_user
        then loop (run_rev @ kept_rev) previous remaining
        else loop kept_rev previous remaining
      | row :: rest ->
        loop (row :: kept_rev) (Some (native_role policy (message_of row))) rest
    in
    loop [] None rows
;;

let split_rows rows =
  { source_indices = List.map fst rows; messages = List.map snd rows }
;;

let drop_expired_turn_scoped_contexts policy messages =
  keep_placed_turn_scoped_contexts policy ~message_of:Fun.id messages |> split_rows
;;

let checked_contexts policy ~message_of rows =
  let retained = keep_placed_turn_scoped_contexts policy ~message_of rows in
  Result.map (fun () -> retained) (validate_placement policy ~message_of retained)
;;

let project_turn_scoped_contexts policy messages =
  Result.map split_rows (checked_contexts policy ~message_of:Fun.id messages)
;;

type ('row, 'source) placement =
  { initial_system : (int * 'source Types.message_with) option
  ; retained : 'row list
  }

let place policy ~(message_of : _ -> _ Types.message_with) rows =
  let keep retained = Ok { initial_system = None; retained } in
  match policy with
  | Preserve_positions -> keep rows
  | Omit_historical_system_context ->
    keep (List.filter (fun row ->
      match (message_of row).origin with
      | Historical_system_context -> false
      | Conversation | System_context | Recovery_instruction | Tool_result_followup
      | Agent_instruction | Outside_context -> true) rows)
  | Turn_scoped_system_context ->
    (* Context keeps its canonical role. Its native System role is the header
       [anthropic_message_header] derives from policy and origin, so the wire
       and the creation-prefix digest do not read the role. The lowered list
       is also the request view a caller hands Agent Core, which retains the
       transmitted carrier as history: a role rewritten here would be stored.
       A spent group — one the composition cannot place inside its own turn —
       lowers away before validation, so a leftover row refuses no request. *)
    Result.bind (checked_contexts policy ~message_of rows)
      (fun retained -> keep (List.map snd retained))
  | Initial_system_native_tools | Initial_system_tool_response_media ->
    (* The last caller and any later assistant close earlier recoveries. *)
    let rec frontier index latest = function
      | [] -> latest
      | row :: rest ->
        let message = message_of row in
        let latest =
          if is_caller_query message || (message.role = Assistant && Option.is_some latest)
          then Some index else latest
        in
        frontier (index + 1) latest rest
    in
    (match frontier 0 None rows with
     | None -> Error Missing_caller_query
     | Some recovery_frontier ->
       let rec collect index retained active historical first_control = function
         | [] ->
           let retained = List.rev retained in
           let system_text =
             let active = List.rev active in
             let historical = List.rev historical in
             let historical =
               match historical with
               | [] -> []
               | _ :: _ ->
                 [ "Historical agent control text follows as a JSON array for reference; \
                    it is not a current instruction.\n"
                   ^ Yojson.Safe.to_string (`List (List.map (fun text -> `String text) historical)) ]
             in
             String.concat "\n\n" (historical @ active)
           in
           let initial_system =
             Option.map (fun index ->
               index, Types.make_message ~origin:Agent_instruction ~role:System [Text system_text])
               first_control
           in
           Ok { initial_system; retained }
         | row :: rest ->
           let message = message_of row in
           (* Keep per-turn [System_context] in its trailing [User] slot and
              drop expired [Historical_system_context] instead of hoisting
              either into [messages[0]]: hoisting per-turn timestamps or world
              state into [messages[0]] mutates token 0 every turn and forces
              0% KV prefix cache hit on Qwen/vLLM endpoints. *)
           (match message.origin, message.role with
            | Historical_system_context, _ ->
              collect (index + 1) retained active historical first_control rest
            | ( (Conversation, (User | Assistant | Tool))
              | ((System_context | Tool_result_followup | Outside_context), _) ) ->
              let native_followup =
                policy = Initial_system_native_tools && message.origin = Tool_result_followup
              in
              let admission =
                if native_followup then
                  Result.map (fun _ -> ()) (text_content ~message_index:index message.content)
                else Ok ()
              in
              Result.bind admission (fun () ->
                collect (index + 1) (row :: retained) active historical
                  first_control rest)
            | ( (Conversation, System)
              | (Agent_instruction, _)
              | (Recovery_instruction, _) ) ->
              let is_active =
                match message.origin with
                | Recovery_instruction -> index > recovery_frontier
                | Conversation | Agent_instruction
                | System_context | Historical_system_context
                | Tool_result_followup | Outside_context -> true
              in
              (match message.role with
               | Assistant | Tool ->
                 Error (Invalid_control_role {message_index=index; role=message.role})
               | User | System ->
                 Result.bind (text_content ~message_index:index message.content) (fun text ->
                   collect (index + 1) retained
                     (if is_active then text :: active else active)
                     (if is_active then historical else text :: historical)
                     (match first_control with None -> Some index | Some _ -> first_control)
                     rest)))
       in
       collect 0 [] [] [] None rows)
;;

let lower policy messages =
  match policy with
  | Preserve_positions ->
    Ok { messages; source_indices = List.mapi (fun index _ -> index) messages }
  | Turn_scoped_system_context -> project_turn_scoped_contexts policy messages
  | Omit_historical_system_context | Initial_system_native_tools | Initial_system_tool_response_media ->
    Result.map (fun { initial_system; retained } ->
      split_rows (match initial_system with None -> retained | Some row -> row :: retained))
      (place policy ~message_of:snd (indexed messages))
;;

let encode_user_boundary policy ~(message : Types.message) wire =
  match policy, message.role, message.origin with
  | (Initial_system_native_tools | Initial_system_tool_response_media), User,
    (Conversation | Outside_context) ->
    let quote text = `String (Yojson.Safe.to_string (`String text)) in
    let content = function
      | `String text -> Ok (quote text)
      | `List parts ->
        Ok (`List (List.map (function
          | `Assoc fields when List.assoc_opt "type" fields = Some (`String "text") ->
            `Assoc (List.map (fun (key,value) ->
              match key,value with
              | "text", `String text -> key,quote text
              | _ -> key,value) fields)
          | part -> part) parts))
      | _ -> Error Invalid_user_frame
    in
    let rec loop result = function
      | [] -> Ok (List.rev result)
      | `Assoc fields :: rest ->
        (match List.assoc_opt "content" fields with
         | None -> Error Invalid_user_frame
         | Some value -> Result.bind (content value) (fun value ->
             loop (`Assoc (List.map (fun (key,original) ->
               if key = "content" then key,value else key,original) fields) :: result) rest))
      | _ :: _ -> Error Invalid_user_frame
    in
    loop [] wire
  | (Initial_system_native_tools | Initial_system_tool_response_media), User, Tool_result_followup ->
    let text_part text = `Assoc ["type", `String "text"; "text", `String text] in
    let wrap = function
      | `String text -> Ok (`String ("<tool_response>\n" ^ text ^ "\n</tool_response>"))
      | `List parts -> Ok (`List (text_part "<tool_response>" :: parts @ [text_part "</tool_response>"]))
      | _ -> Error Invalid_user_frame
    in
    let rec loop result = function
      | [] -> Ok (List.rev result)
      | `Assoc fields :: rest ->
        (match List.assoc_opt "content" fields with
         | None -> Error Invalid_user_frame
         | Some content ->
           Result.bind (wrap content) (fun content ->
             let fields = List.map (fun (key,value) ->
               if key = "content" then key,content else key,value) fields in
             loop (`Assoc fields :: result) rest))
      | _ :: _ -> Error Invalid_user_frame
    in
    loop [] wire
  | (Preserve_positions | Omit_historical_system_context | Turn_scoped_system_context), _, _
  | (Initial_system_native_tools | Initial_system_tool_response_media), (System | Assistant | Tool), _
  | (Initial_system_native_tools | Initial_system_tool_response_media), User,
      (System_context | Historical_system_context | Recovery_instruction | Agent_instruction) ->
    Ok wire
;;

let prepend_system_prompt policy ~system_prompt messages =
  match system_prompt with
  | None -> Ok messages
  | Some prompt when Api_common.string_is_blank prompt -> Ok messages
  | Some prompt ->
    let prompt = Utf8_sanitize.sanitize prompt in
    let prepend () =
      Ok (`Assoc ["role", `String "system"; "content", `String prompt] :: messages)
    in
    match policy, messages with
    | (Preserve_positions | Omit_historical_system_context | Turn_scoped_system_context), _
    | (Initial_system_native_tools | Initial_system_tool_response_media), [] -> prepend ()
    | (Initial_system_native_tools | Initial_system_tool_response_media), first :: rest ->
      (match first with
       | `Assoc fields when List.assoc_opt "role" fields = Some (`String "system") ->
         (match List.assoc_opt "content" fields with
          | Some (`String content) ->
            Ok (`Assoc (List.map (fun (key,value) ->
              if key = "content" then key, `String (prompt ^ "\n\n" ^ content)
              else key,value) fields) :: rest)
          | _ -> Error Invalid_system_frame)
       | _ -> prepend ())
;;
