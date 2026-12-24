open Types
open Agent_types

let base_messages agent =
  match agent.state.messages with
  | [] -> agent.state.config.initial_messages
  | msgs -> msgs
;;

let sanitize_user_input_blocks =
  List.map (function
    | Text s -> Text (Llm_provider.Utf8_sanitize.sanitize s)
    | (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _ | ToolReference _ | Image _ | Document _ | Audio _) as block -> block)
;;

let trace_prompt_of_blocks blocks =
  let parts =
    blocks
    |> List.filter_map (function
      | Text s -> Some (Llm_provider.Utf8_sanitize.sanitize s)
      | Image { media_type; source } ->
        Some
          (Printf.sprintf
             "[image:%s data_chars=%d]"
             media_type
             (History.media_source_wire_length source))
      | Document { media_type; source } ->
        Some
          (Printf.sprintf
             "[document:%s data_chars=%d]"
             media_type
             (History.media_source_wire_length source))
      | Audio { media_type; source } ->
        Some
          (Printf.sprintf
             "[audio:%s data_chars=%d]"
             media_type
             (History.media_source_wire_length source))
      | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _ | ToolResult _ | ToolReference _ ->
        None)
  in
  match String.concat "\n" parts with
  | "" -> "[multimodal input]"
  | text -> text
;;

let validate_user_input_blocks blocks =
  let unsupported =
    List.find_map
      (function
        | Text _ | Image _ | Document _ | Audio _ -> None
        | Thinking _ -> Some "Thinking"
        | ReasoningDetails _ -> Some "ReasoningDetails"
        | RedactedThinking _ -> Some "RedactedThinking"
        | ToolUse _ -> Some "ToolUse"
        | ToolResult _ -> Some "ToolResult"
        | ToolReference _ -> Some "ToolReference")
      blocks
  in
  match unsupported with
  | None -> Ok ()
  | Some kind ->
    Error
      (Error.Config
         (Error.InvalidConfig
            { field = "user_blocks"
            ; detail =
                Printf.sprintf
                  "user input blocks may contain only Text, Image, Document, or Audio; \
                   got %s"
                  kind
            }))
;;

(* A checkpoint encodes metadata as one JSON object, so a key may appear once. *)
let validate_user_input_metadata metadata =
  let rec first_duplicate seen = function
    | [] -> None
    | (key, _) :: rest ->
      if List.exists (String.equal key) seen
      then Some key
      else first_duplicate (key :: seen) rest
  in
  match first_duplicate [] metadata with
  | None -> Ok ()
  | Some key ->
    Error
      (Error.Config
         (Error.InvalidConfig
            { field = "input_metadata"
            ; detail = Printf.sprintf "user input metadata repeats key %S" key
            }))
;;

(* The caller's metadata is stamped here, where the durable User message is
   born, and never added or removed afterwards: replay prefixes compare the
   whole message. *)
let append_user_input agent ~metadata ~execution_store content =
  let user_msg =
    { origin = Llm_provider.Types.Conversation;  role = User
    ; content
    ; name = None
    ; tool_call_id = None
    ; metadata
    }
  in
  let prior =
    Eio.Mutex.use_rw ~protect:true agent.mu (fun () ->
      let prior = base_messages agent in
      agent.state <- {agent.state with messages = Util.snoc prior user_msg};
      prior)
  in
  let execution_store = Option.map (fun store ->
      Agent_execution_runner.bind_input store ~prior user_msg)
      execution_store in
  content, execution_store
;;

(* [None] for a call that resumes no run. *)
let verify_resumed (agent : Agent_types.t) execution_store ~supplied =
  Option.bind execution_store (fun store ->
    Agent_execution_runner.verify_resumed_input store ~messages:agent.state.messages ~supplied)
;;

let prepare agent ~metadata ~execution_store user_blocks =
  let input = sanitize_user_input_blocks user_blocks in
  match verify_resumed agent execution_store ~supplied:(Some input) with
  | None -> Ok (append_user_input agent ~metadata ~execution_store input)
  | Some verified -> Result.map (fun () -> input, execution_store) verified
;;

let verify_continuation agent execution_store =
  Option.value (verify_resumed agent execution_store ~supplied:None) ~default:(Ok ())
;;
