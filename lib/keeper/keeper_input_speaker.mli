(** Who said a User message in a Keeper's conversation.

    The speaker is decided where the message is created and travels as
    AGENT_CORE message metadata under {!Agent_core.Types.Input_speaker.key}.
    It is never read back out of the message text. The metadata entry itself
    is never sent to a provider. An admitted direct request also carries
    its original operation and source in the separate host-rendered
    {!Keeper_direct_input_source} observation; that observation grants no
    operator or effect authority. The metadata is never added to or removed
    from a message after it was created: replay
    prefixes compare the whole message. The approval admission digest leaves
    the speaker out ({!Keeper_approval_input_admission}).

    A message created before this attribution existed has no entry. Readers
    report that as unknown and do not guess a kind. *)

type external_speaker =
  { channel : string
  ; user_id : string option
  ; user_name : string option
  }

(** A person or agent outside the host. [Keeper] is only for a sender that
    was matched exactly against the Keeper registry where the message was
    created; the shape of an id proves nothing. [Agent_session] is a tool
    call on the agent channel that is not a Keeper's own turn (an MCP client,
    an HTTP tool route); it carries the name the caller gave, which nothing
    verified. [Owner] is what a request without a connector speaker, a sender
    Keeper or an agent session is, not an authentication fact.
    [Owner_account] is one: the chat account that the Keeper's owner registered
    with it, judged so when the turn opened. [Guest] is a
    chat account the Keeper's owner granted guest access, judged at the same
    moment (RFC connector-requests-and-human-approval §3.2);
    every other chat speaker is [External]: nobody checked whose account it is.
    A message from before [Owner_account] existed has the owner's account as
    [External] too. *)
type person =
  | Owner
  | Owner_account of external_speaker
  | Keeper of Keeper_identity.Keeper_id.t
  | External of external_speaker
  | Guest of external_speaker
  | Agent_session of string

(** Text the host wrote. The kind is fixed where the host creates the message,
    never recovered from the wording, which an operator can change. *)
type host_prompt =
  | Autonomous_wake of { answered_asks : person list }
      (** The autonomous-turn cue. An answered Ask is quoted in the same
          message as an Ask input row; [answered_asks] names who answered each
          quoted row, in the order the rows appear. The rows stay in the one
          message so the provider request keeps its shape. *)
  | Official_client_resume
      (** The host's cue that resumes an official-client turn from its
          checkpoint ({!Keeper_direct_checkpoint_continuation.official_resume_message}).
          The requester did not write it. *)
  | Request_sent_again of { requested_by : person }
      (** A request that waited for an approval, which the host sends again with
          the outcome after it ({!Keeper_turn_input.admit_answers}). It opens
          with the words of [requested_by]. Their own message is earlier in the
          conversation, unless the run that asked for the approval failed. *)

type t =
  | Host_prompt of host_prompt
  | Person of person

type classification =
  | Absent
  | Present of t
  | Invalid of string
  | Duplicate

val equal : t -> t -> bool
val to_json : t -> Yojson.Safe.t

(** An unrecognized tag leaves the speaker unknown. A malformed object,
    including a broken known answer alongside an unrecognized answer, is
    corrupt. Neither case supplies a person or authorizes an action. *)
type decode_error =
  | Unknown_kind of string
  | Malformed of string

val decode_error_to_string : decode_error -> string
val of_json : Yojson.Safe.t -> (t, decode_error) result

(** The one-entry metadata to stamp on a message when it is created. *)
val metadata : t -> Agent_core.Types.metadata

val classify : Agent_core.Types.metadata -> classification

(** The person who answered an Ask, from the surface the answer arrived on.
    Only the dashboard is the operator. An answer from Slack is recorded for the
    Keeper's owner only, so it is the owner's account. Every other surface is
    external, including [Agent]: an Ask answer carries no sender Keeper. *)
val of_ask_responder : Keeper_ask.responder -> person

(** The value of a Librarian conversation header's [speaker=] field, e.g.
    [host:autonomous_wake], [owner], [keeper:"beta"],
    [owner_account{channel="slack",user_id="U1"}],
    [guest{channel="slack",user_id="U1"}], [agent_session:"codex"]. Free text is quoted with OCaml string syntax so
    the header stays one line of space-separated fields. [Absent] renders [unknown]. [Invalid] renders [invalid("<reason>")]
    and [Duplicate] renders [duplicate]: the entry is shown as broken rather
    than guessed or dropped, and the Librarian keeps reading the conversation
    instead of stopping on one message. *)
val header_value : classification -> string
