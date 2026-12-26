(** The agent messages of a running Codex turn, and the reply they come to.

    A message streams in pieces and arrives whole when its item completes. A
    piece may leave out which message it belongs to. It then goes on with the
    message that spoke last, or waits for the message that is named next.

    An [Error] says why the message broke the protocol. *)

type t

val empty : t

(** The phase [item/started] declared. A message that never completes has no
    other. *)
val declare : item_id:string -> Runtime_codex_item.message_phase -> t -> t

val piece : item_id:string option -> string -> t -> (t, string) result

(** The message, whole. The events are what it adds to its pieces and, the
    first time, its end. *)
val completed
  :  Runtime_codex_item.agent_message
  -> t
  -> (t * Runtime_codex_turn.stream_event list, string) result

(** Whether a message completed, or text that is not blank arrived. *)
val spoke : t -> bool

(** The reply of a turn whose end lists the messages [listed]. *)
val reply : listed:Runtime_codex_item.agent_message list -> t -> string option
