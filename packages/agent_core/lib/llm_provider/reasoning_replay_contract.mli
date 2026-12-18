(** Typed compatibility contract for replaying a stored reasoning artifact.

    This leaf vocabulary is shared by the reasoning dialect resolver and the
    persisted reasoning source. It deliberately contains no provider names or
    model matching rules. *)

type replay_policy =
  | No_replay
  | Tool_call_assistant_messages_all_history
  | Tool_call_assistant_messages_latest_user_turn
  (** Replay reasoning only from assistant tool-call messages that occur after
      the structurally latest [User] role. With no [User] role, replay none. *)
  | All_assistant_messages
  | Provider_opaque_state
[@@deriving show, eq, yojson]

type output_wire =
  | No_output_control
  | Reasoning_split
[@@deriving show, eq, yojson]

type streaming_reasoning =
  | No_streaming_reasoning
  | Delta_field of string
  | Delta_field_either of
      { replayed : string
      ; also_read : string
      }
  (** The endpoint streams one model's reasoning under either member, because
      it routes the same model to upstreams that spell it differently.
      [replayed] is read first and is the member written back on replay;
      [also_read] is read when [replayed] carries no text. *)
  | Delta_field_and_details of string
  | Template_parser
[@@deriving show, eq, yojson]

(** Declared decision for prior-turn reasoning whose recorded source differs
    from the source the next request targets. Resolved once per request from
    the typed dialect and carried in the replay capability record; consumers
    never compare source identities on their own terms.

    This type is intentionally not a member of {!t}: rotation is the request
    consumer's compatibility decision, whereas {!t} describes the persisted
    artifact's producing semantics. *)
type rotation_policy =
  | Require_identical_source
  (** The artifact is bound to the exact producing source: it carries a
      signature the endpoint validates, or it is a handle to state the provider
      holds. Any difference in provider kind, endpoint instance, model, or
      replay contract drops it. *)
  | Allow_endpoint_rotation
  (** The artifact is self-contained reasoning text with no producer-bound
      token. It survives a base URL / request path rotation of the same
      provider kind, canonical model, and replay contract; every other
      difference still drops it. *)
[@@deriving show, eq, yojson]

(** Declared scope of the selected reasoning the target wire requires back.
    Selection ({!replay_policy}) says what a request replays when it can;
    this says what a request may not go without. Like {!rotation_policy} it
    is the consuming request's decision and not a member of {!t}. *)
type replay_obligation =
  | Every_selected_message
  (** The wire refuses or misreads a selected assistant message sent without
      its reasoning, wherever it sits in the history. The continuity check
      enforces it in the open exchange only: at dispatch a closed prior turn
      may still lose reasoning from another source
      (ReasoningReplayLaws.closed_prior_source_change_is_excluded). *)
  | Open_exchange_messages
  (** The wire requires reasoning back only for assistant messages after the
      latest caller query: the exchange that query opened and the request
      continues. A selected message before that query may go without its
      reasoning. *)

(** Source identity includes the original content carrier contract. This is a
    required persisted field; artifacts lacking it are not converted. *)
type content_carrier = Canonical_blocks | Inline_chat_content
[@@deriving show, eq, yojson]

type t =
  { replay_policy : replay_policy
  ; streaming : streaming_reasoning
  ; output_wire : output_wire
  ; content_carrier : content_carrier
  }
[@@deriving show, eq, yojson]
