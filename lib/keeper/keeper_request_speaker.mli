(** Who spoke in a durable chat operation, read from its typed source. The
    turn that runs the operation and a later turn that uses an approval asked
    in it read the same functions, so both name the same speaker. *)

(** Who sent a request besides the route's own speaker. *)
type sender =
  | Route_speaker
      (** The route speaks for itself: the operator, or the connector person
          in [channel_user_id]. *)
  | Sender_keeper of Keeper_identity.Keeper_id.t
      (** A Keeper's own turn sent it ([Keeper_dispatch_ref.Turn_caller]). A
          caller over MCP or HTTP never does, whatever name it gives. *)
  | Agent_session of string
      (** A tool call on the agent channel that is not a Keeper's own turn:
          an MCP client or an HTTP tool route, carrying the name it gave or
          its route resolved. Nothing verified that name. *)

val sender_of_source : Keeper_chat_operation_payload.decoded_source -> sender
(** A sender Keeper wins. The Agent surface without one was written by a tool
    caller that is not a Keeper's own turn
    ([Keeper_tool_surface_ops.Named_caller]), named by [submitted_by]. Every
    other surface is the route's own speaker. *)

val person_of_parts :
  chat_writer:Keeper_chat_writer.t ->
  sender:sender ->
  channel:string ->
  channel_user_id:string ->
  channel_user_name:string ->
  Keeper_input_speaker.person
(** The typed speaker a turn stamps on the User message it creates, and a guest
    beside them. The Librarian reads the conversation, not the chat store, so
    the speaker has to travel with the message. [chat_writer] is the judgment
    the turn's owner and principal read too. The proved [spoken_by_of] decides:
    a writer it names a guest speaks as one, and is never the owner, whatever
    the route's account field holds. The writer it allows, and nobody else,
    speaks as the owner's account. *)

val person_of_source :
  chat_writer:Keeper_chat_writer.t ->
  Keeper_chat_operation_payload.decoded_source ->
  Keeper_input_speaker.person
(** {!person_of_parts} of a stored operation. *)
