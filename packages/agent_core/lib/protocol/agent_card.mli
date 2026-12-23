(** Agent Card — self-describing metadata for agent capability negotiation.

    Inspired by the A2A (Agent-to-Agent) protocol.

    @stability Internal
    @since 0.93.1 *)

(** {1 Capability} *)

type capability =
  | Tools
  | Streaming
  | Thinking
  | Elicitation
  (** The agent has at least one caller-owned elicitation boundary: generic
      before-turn input, exact pre-tool approval, or both. This capability does
      not promise remote prompting, suspension, timeout enforcement, or
      restart-resumable pending state. *)
[@@deriving show]

(** {1 Agent Card} *)

type supported_interface = private
  { url : string
  ; protocol_binding : string
  ; protocol_version : string
  ; tenant : string option
  }

(** A caller-owned, non-empty collection of validated interfaces. *)
type supported_interfaces

val create_supported_interface
  :  url:string
  -> protocol_binding:string
  -> protocol_version:string
  -> ?tenant:string
  -> unit
  -> (supported_interface, Error.t) result

val supported_interfaces
  :  supported_interface
  -> supported_interface list
  -> supported_interfaces

type skill_meta =
  { name : string
  ; description : string option
  }
[@@deriving show]

type agent_card =
  { name : string
  ; description : string option
  ; version : string
  ; supported_interfaces : supported_interfaces
  ; capabilities : capability list
  ; tools : Types.tool_schema list
  ; skills : skill_meta list
  ; supported_providers : string list
  }

(** {1 Construction from agent info} *)

type agent_info =
  { agent_name : string
  ; agent_description : string option
  ; version : string
  ; config : Types.agent_config
  ; tool_schemas : Types.tool_schema list
  ; supported_providers : string list
    (** Exact provider identities declared by the caller. An empty list stays
        empty; construction never invents a default provider. *)
  ; has_elicitation : bool
    (** [true] for generic elicitation, exact tool approval, or both. *)
  ; skills : skill_meta list
  ; supported_interfaces : supported_interfaces
    (** Exact caller-owned interface authority. Construction cannot synthesize
        a default URL, binding, or protocol version. *)
  }

val of_info : agent_info -> agent_card
