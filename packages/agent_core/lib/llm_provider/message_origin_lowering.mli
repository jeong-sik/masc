(** Request-only lowering of typed controls at provider boundaries.
    Canonical messages are never mutated. No source is inferred from text. *)

(** How a request carries the context rows Agent Core stored. An Anthropic
    request keeps history-retained context in place so its prefix only grows
    (RFC-AC-041 section 3.2); every other provider sends only the current
    context. *)
type policy =
  | Preserve_positions
    (** Anthropic without turn-scoped context: every message, historical
        context included, at its position. *)
  | Omit_historical_system_context
    (** Every other provider's default: every message at its position except
        [Historical_system_context], which an Anthropic turn left in the
        history and this request does not send. *)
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

val error_to_string : error -> string

val policy_for_provider_config : Provider_config.t -> (policy, error) result

type 'source lowered =
  { messages : 'source Types.message_with list
  ; source_indices : int list
    (** One canonical source coordinate per lowered message. The consolidated
        System frame names its first contributing occurrence; other messages
        retain their exact occurrence coordinates. *)
  }

(** Only a conversational User opens a new caller turn. *)
val is_caller_query : 'source Types.message_with -> bool

(** Placement keeps each original row with its evidence. The optional initial
    System message is the sole synthesized row. Its index names the first
    contributing control in the original sequence. *)
type ('row, 'source) placement =
  { initial_system : (int * 'source Types.message_with) option
  ; retained : 'row list
  }

(** [message_of] must be a pure projection of each input row. *)
val place
  :  policy
  -> message_of:('row -> 'source Types.message_with)
  -> 'row list
  -> (('row, 'source) placement, error) result

(** Lowering reads roles, origins and block kinds, never media. *)
type t = Types.media_source lowered

(** [Turn_scoped_system_context] keeps the stored role of each retained
    message. A text-only context group must follow a native user and precede
    an assistant or the request end. Spent groups are removed before validation
    ({!drop_expired_turn_scoped_contexts}). The wire System role comes from
    {!anthropic_message_header}.

    Initial-system policies consolidate System and agent instructions into a
    single initial frame. They leave fresh system and outside context in place
    and omit historical system context. A recovery instruction is active only
    after both the latest caller and the latest assistant. Earlier recoveries
    are quoted for reference. Controls cannot supply the required caller query.
    Native Ollama tool followups must be text. Tool images belong to ToolResult. *)
val lower : policy -> 'source Types.message_with list -> ('source lowered, error) result

(** Quote ordinary caller text and outside context as a JSON string at the
    wire boundary, so neither can collide with the template's reserved
    tool_response syntax.
    Media parts retain their native shape. Encode a true typed tool-media followup using the template's tool_response
    protocol. This runs after tool-result media projection and modality ordering
    so the protocol delimiters enclose the actual emitted media parts. *)
val encode_user_boundary
  :  policy
  -> message:Types.message
  -> Yojson.Safe.t list
  -> (Yojson.Safe.t list, error) result

(** Add the configured system prompt, combining it with the consolidated first
    System frame for initial-system templates. Payloads must come from the
    native/OAI Chat serializer, whose System content is a scalar string. *)
val prepend_system_prompt
  :  policy
  -> system_prompt:string option
  -> Yojson.Safe.t list
  -> (Yojson.Safe.t list, error) result

(** Native Messages header, shared by serialization and creation-prefix hashing.
    Dynamic current/historical context has identical role/clear_at encoding. *)
val anthropic_message_header : policy -> Types.message -> (string * Yojson.Safe.t) list

val is_turn_scoped_context : policy -> Types.message -> bool

(** Metadata key marking a [Historical_system_context] row that was originally
    transmitted as [Outside_context]. Retaining that marker lets Anthropic
    [Turn_scoped_system_context] models replay the carrier with its original
    native [user] header (matching Round 1's creation-prefix digest), while
    keeping [Historical_system_context] origin so non-Anthropic lanes and
    pre-volatile cache-breakpoint splits treat it as historical. *)
val historical_outside_context_metadata_key : string
val mark_historical_outside_context : Types.metadata -> Types.metadata
val is_historical_outside_context : _ Types.message_with -> bool

(** Validate the exact post-projection/post-prefix transcript again, since a
    removed empty assistant can otherwise invalidate System placement. *)
val validate_turn_scoped_contexts : policy -> Types.message list -> (unit, error) result

(** [drop_expired_turn_scoped_contexts policy messages] removes the
    turn-scoped context groups the composition cannot place inside their own
    turn — a native user span before, an assistant response or the request
    end after. [clear_at = next_user_message] is the wire's own statement of
    that scope: a later user message already cleared such a row, so a request
    sends it nowhere instead of refusing, and one leftover row cannot stop a
    lane's every retry (#49549). Groups the wire can carry keep their place,
    so the current turn's carrier and answered history rows survive. The
    result carries each surviving message's original input coordinate. Other
    policies keep every message and its coordinate. *)
val drop_expired_turn_scoped_contexts
  :  policy
  -> 'source Types.message_with list
  -> 'source lowered

(** Remove spent context groups and validate only the retained groups. Error
    indices and surviving rows both refer to the input to this pass. *)
val project_turn_scoped_contexts
  :  policy
  -> 'source Types.message_with list
  -> ('source lowered, error) result
