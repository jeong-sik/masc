(** Runs one Chat_operation: carries out its commands and feeds it what the
    transport reports, until the operation ends or asks for sign-in. A port
    of apps/apple/MascClient/Sources/OperationRunner.swift. The Swift runner
    is an actor because the app reports background and foreground at any
    time; here inputs come only from the POST or lookup the operation asked
    for, so the runner pulls them one at a time and stops pulling when the
    operation moves on. *)

type transport = {
  with_post : 'a. body:string -> ((unit -> Chat_operation.input option) -> 'a) -> 'a;
      (** POST chat/stream with [body] and hand the continuation a pull for
          the answer's inputs; [None] after the last one. The POST is closed
          when the continuation returns. *)
  look_up : keeper:string -> request_id:string -> Chat_operation.lookup;  (** GET the operation. *)
  sleep_ms : int -> unit;  (** Waits out a command's delay. *)
}

(** What the runner hands to the screen and the disk. *)
type event =
  | Show of Keeper_chat_wire_t.frame
  | Reload_history
  | Record_changed of Chat_operation.record  (** Save the record: the server took the request. *)
  | Sign_in of Chat_operation.shown
      (** The token was refused; the record stays on disk for after sign-in.
          A screen that stays up passes what it showed to [Chat_operation.restore]. *)
  | Ended of Chat_operation.ending  (** Delete the record and mark the message. *)
  | Interrupted of Chat_operation.interruption
      (** A POST or the lookup brought no answer, and why; the operation
          waits and asks again. Comes before what the operation does next. *)

val run :
  transport ->
  body:(int option -> string) ->
  on_event:(event -> unit) ->
  Chat_operation.t * Chat_operation.command list ->
  unit
(** Returns after [Sign_in] or [Ended]. [body] is the chat/stream body for a
    POST with this since_seq, the stored body otherwise unchanged. A POST
    whose pull ends without the run's end is taken as [Disconnected]. *)
