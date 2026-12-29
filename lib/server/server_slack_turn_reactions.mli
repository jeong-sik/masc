(** A Slack message's reactions show where its Keeper turn stands (RFC
    a-keeper-uses-slack-to-the-full §3.2, E1).

    Each message a Keeper's queue took is one chat operation, whose [source]
    names the Slack channel and the message's [ts]. The reaction is a
    projection of the operation's state: it never changes the state, and a
    reaction Slack refuses is logged and counted, not retried.

    The host's own texts to the same conversations go through the same fiber
    ({!tell}), so they keep their order with the reactions. *)

(** What the message shows. *)
type mark =
  | Received  (** The queue took it: 👀 [eyes]. *)
  | Working  (** The turn runs: ⏳ [hourglass_flowing_sand]. *)
  | Answered  (** The turn ended with its answer: ✅ [white_check_mark]. *)
  | Failed  (** The turn ended without one: ❌ [x]. *)
  | Stopped
      (** A person stopped the turn or took the message off the queue: ⏹️
          [black_square_for_stop]. *)

val mark_of_state : Keeper_chat_operation.state -> mark
(** [Failed] with [Turn_cancelled], the stop button's settlement, is
    [Stopped]; every other failure is [Failed]. *)

val marks_of_batch : Keeper_chat_operation.t list -> (Keeper_chat_operation.t * mark) list
(** The marks of one batch, in its order. A batch runs as one turn: a claim
    moves only its head to [Running], and its members stay [Queued] until
    the head settles. So while any operation of the batch runs, a [Queued]
    member is [Working]. Every other operation has the {!mark_of_state} of
    its own state. *)

val reaction : mark -> (Slack_rest_client.reaction_name, string) result
(** The Slack emoji name the mark puts on the message. *)

val superseded : mark -> mark list
(** The marks whose reactions come off when [mark] goes on. A turn that
    ends takes off both [Received] and [Working]. *)

(** Where the reactions go. *)
type target = private
  { channel_id : string
  ; message_ts : string
  ; route : Keeper_continuation_channel.t
  }

val target : message_ts:string -> Keeper_continuation_channel.t -> target option
(** Derive the channel and the speaker to recheck from the same Slack source. *)

val target_of_source : Yojson.Safe.t -> target option
(** [None] for a source that does not decode, that is not a Slack turn, or
    that carries no message [ts]. *)

type audience = Direct_message | Ephemeral of string

(** A refusal goes to the original writer. Outside a one-to-one DM,
    [Ephemeral user_id] keeps the notice private even in a shared thread. *)
type conversation = private
  { channel_id : string
  ; audience : audience
  ; route : Keeper_continuation_channel.t
  ; thread_ts : string option
    (** The notice destination. A private channel notice on a root has
        no thread yet. [route] always keeps the original registration and root. *)
  }

val conversation_of_source : Yojson.Safe.t -> conversation option
(** [None] for a source that does not decode or that is not a Slack turn. *)

type post =
  keeper_name:string -> token:string -> authorize:(unit -> bool) ->
  conversation -> text:string -> (unit, Slack_rest_client.error) result
(** Posts a fixed host notice. Check [authorize] before every attempt,
    including retries after a rate limit. Return [Delivery_withdrawn] when
    authorization lapses so the worker can distinguish that from a failed send. *)

type change =
  | Put_on
  | Take_off

type react =
  token:string -> authorize:(unit -> bool) -> target -> change ->
  Slack_rest_client.reaction_name -> (unit, Slack_rest_client.add_reaction_error) result
(** Changes one reaction of the app on the message. Check [authorize]
    ({!Slack_sender_access.authorize_mark}) before every attempt. *)

type t

val start : sw:Eio.Switch.t -> clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t
(** One fiber on [sw] applies what is asked in the order it was asked for,
    so a turn's [Working] lands before its end. *)

val start_with :
  post:post -> react:react -> sw:Eio.Switch.t ->
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> t
(** {!start} with the calls that reach Slack: [post] for the notices, [react]
    for the marks. *)

val show : t -> keeper_name:string -> target -> mark -> unit
(** Queues one mark for a message that no chat operation answers, such as
    one that a channel fork answered. Never waits on Slack. *)

val project :
  ?settled:Keeper_chat_operation.Operation_id.t ->
  t -> keeper_name:string -> Keeper_chat_operation.t list -> unit
(** Marks the owner's messages and an invited guest's. Only the Owner's
    accepted settlement supplies [settled]. When its leader is a guest's and
    failed, the guest is also told in private that no answer comes. A queue
    snapshot, cancellation or restart never requests that notice.

    Queues the {!marks_of_batch} of one batch, as its rows stand now. Never
    waits on Slack: the Keeper's Owner calls this while it settles a turn.
    The new mark goes on before the old ones come off; when Slack refuses
    the new mark, the old ones stay. *)

val tell : t -> keeper_name:string -> Keeper_chat_operation.t -> string -> unit
(** Queues a text of the host for the conversation the operation came from,
    behind what was asked before it: what the writer of a turn that does not
    run is told lands before the message's [Failed]. Posted once at most: a
    text Slack refuses is logged, and one still queued when the server stops
    is lost. Delivery requires the original owner's link or the original
    guest grant. Never waits on Slack. *)
