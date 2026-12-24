(** Agent Card — self-describing metadata for agent capability negotiation.

    Inspired by A2A (Agent-to-Agent) protocol.  An agent card declares
    what an agent can do: its tools, skills, supported providers, and
    high-level capabilities.  Useful for multi-agent orchestration where
    agents need to discover each other's abilities.

    No dependency on {!Agent} — receives data via {!agent_info} record.
    Compiled before Agent so Agent.card can call [of_info]. *)

(* ── Capability ─────────────────────────────────────────── *)

type capability =
  | Tools
  | Streaming
  | Thinking
  | Elicitation
[@@deriving show]

(* ── Agent Card ─────────────────────────────────────────── *)

type supported_interface =
  { url : string
  ; protocol_binding : string
  ; protocol_version : string
  ; tenant : string option
  }

type supported_interfaces =
  | Supported_interfaces of supported_interface * supported_interface list

type skill_meta =
  { name : string
  ; description : string option
  }
[@@deriving show]

type agent_card =
  { name : string
  ; description : string option
  ; version : string (** Agent implementation version *)
  ; supported_interfaces : supported_interfaces
  ; capabilities : capability list
  ; tools : Types.tool_schema list
  ; skills : skill_meta list
  ; supported_providers : string list
  }

let invalid_config ~field ~detail =
  Error (Error.Config (Error.InvalidConfig { field; detail }))
;;

let validate_non_empty ~field value =
  if String.equal value ""
  then invalid_config ~field ~detail:"must not be empty"
  else if not (String.equal value (String.trim value))
  then invalid_config ~field ~detail:"must not contain surrounding whitespace"
  else Ok value
;;

let create_supported_interface ~url ~protocol_binding ~protocol_version ?tenant () =
  let path = "supported_interface" in
  let open Result.Syntax in
  let* url = validate_non_empty ~field:(path ^ ".url") url in
  let* () =
    if String.exists (fun c -> c = '\n' || c = '\r') url
    then
      invalid_config
        ~field:(path ^ ".url")
        ~detail:"must be an absolute HTTPS URL with a non-empty host"
    else
      let uri = Uri.of_string url in
      match Uri.Absolute_http.of_uri uri with
      | Ok absolute_uri
        when Uri.Absolute_http.scheme absolute_uri = `Https
             && not (String.equal (Uri.Absolute_http.host absolute_uri) "") -> Ok ()
      | Ok _ | Error _ ->
        invalid_config
          ~field:(path ^ ".url")
          ~detail:"must be an absolute HTTPS URL with a non-empty host"
  in
  let* protocol_binding =
    validate_non_empty ~field:(path ^ ".protocolBinding") protocol_binding
  in
  let* protocol_version =
    validate_non_empty ~field:(path ^ ".protocolVersion") protocol_version
  in
  let* tenant =
    match tenant with
    | None -> Ok None
    | Some value ->
      let* value = validate_non_empty ~field:(path ^ ".tenant") value in
      Ok (Some value)
  in
  Ok { url; protocol_binding; protocol_version; tenant }
;;

let supported_interfaces first rest = Supported_interfaces (first, rest)

(* ── Construct from agent_info (decoupled from Agent.t) ── *)

type agent_info =
  { agent_name : string
  ; agent_description : string option
  ; version : string
  ; config : Types.agent_config
  ; tool_schemas : Types.tool_schema list
  ; supported_providers : string list
  ; has_elicitation : bool
  ; skills : skill_meta list
  ; supported_interfaces : supported_interfaces
  }

let of_info (info : agent_info) : agent_card =
  let optional_capability condition capability =
    if condition then [ capability ] else []
  in
  let capabilities =
    optional_capability (info.tool_schemas <> []) Tools
    @ [ Streaming ]
    @ (match info.config.enable_thinking with
       | Some true -> [ Thinking ]
       | Some false | None -> [])
    @ optional_capability info.has_elicitation Elicitation
  in
  let all_providers = List.sort_uniq String.compare info.supported_providers in
  { name = info.agent_name
  ; description = info.agent_description
  ; version = info.version
  ; supported_interfaces = info.supported_interfaces
  ; capabilities
  ; tools = info.tool_schemas
  ; skills = info.skills
  ; supported_providers = all_providers
  }
;;
