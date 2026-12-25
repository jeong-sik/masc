(** What opened a turn, and whose turn that makes it.

    A turn is opened by a message or by the Keeper itself. The two carry
    different facts, so a message turn has no queue rows to read and a turn of
    the Keeper's own has no person who called it. *)

type message =
  { person_caller : Keeper_chat_operation_payload.person_caller option
      (** The owner of a person's Keeper, whom the dashboard route admitted as
          the caller. *)
  ; dashboard_sender : Authz_types.User_id.t option
      (** The person the route verified as the writer of the operation's
          dashboard message ({!Keeper_chat_operation_payload.decoded_source}).
          A message from anywhere else has none. *)
  }

type t =
  | Message of message
      (** A direct turn. A connector's message names its writer in the turn's
          chat writer, which {!owner} reads. *)
  | Cadence  (** The Keeper's own schedule decided the cycle. *)
  | Woken of Keeper_event_queue.stimulus list
      (** The event queue rows the turn was admitted with, in the queue's
          order. Empty when something the cycle read elsewhere decided it. *)

val kind : t -> Turn_record.turn_kind
val wake_reason : t -> Keeper_registry.wake_reason

val stimuli : t -> Keeper_event_queue.stimulus list
(** The rows the turn log's [Opened] names. *)

val dashboard_sender : t -> Authz_types.User_id.t option

val owner :
  keeper_name:string ->
  chat_writer:Keeper_chat_writer.t Lazy.t ->
  t ->
  (Keeper_walk_owner.walk_owner, Agent_core.Error.t) result
(** Whose turn it is: the fleet's for a registered operator Keeper, the
    owner's or a guest's for a person's Keeper. Every other Keeper is refused.

    [chat_writer] is judged ({!Slack_turn_admission_laws}) only for a message
    without a [person_caller], and is not forced otherwise.

    A person's Keeper runs on its owner's Runtime. It refuses a message from
    anyone but the owner or a guest, and a wake that names no row or has a row
    that may not open such a turn ({!Keeper_person_wake.row_opens_a_turn}). *)
