(** One Keeper's chat as the screen shows it: the history pages, the
    message being sent and its live reply. A port of the Swift app's
    ChatModel as a value: replies from the worker come in, requests to it go
    out, and the GTK view draws [t]. The live reply is dropped once the
    history page read after the run's end comes back, since that page holds
    the reply as rows. *)

open Masc_desktop_chat

type notice =
  | Read_failed of Masc_desktop_net.Server_reads.failure  (** A history page did not come. *)
  | Not_saved of string  (** The message's record could not be saved, so it was not sent. *)
  | Store_failed of string  (** A running message's record could not be saved or removed. *)
  | Record_unreadable of string  (** A saved record's body did not read back; it stays on disk. *)
  | Token_refused  (** The server refused the token; sign in again. *)
  | Interrupted of Chat_operation.interruption  (** The reply is waiting to reconnect. *)
  | Ended of Chat_operation.ending  (** The message ended another way than its run's end. *)
  | Run_stopped of string
      (** The worker's run of the message raised; its record stays on disk
          and the next start resumes it. *)

(** What the worker is asked to do for this chat. *)
type request =
  | Read_history of { cursor : string option }
      (** A history page: the latest with [None], else the one before. *)
  | Send of { text : string }
      (** Make the request, save its record, then run it: [Started] or
          [Send_refused] comes back. *)
  | Run of { record : Chat_operation.record; request : Stream_request.t; shown : Chat_operation.shown option }
      (** Resume a saved record: [Chat_operation.restore ?shown]. *)

(** What the worker answers. *)
type reply =
  | History of {
      cursor : string option;
      page : (Keeper_chat_wire_t.keeper_chat_history_page, Masc_desktop_net.Server_reads.failure) result;
    }
  | Started of { request_id : string; text : string }
  | Send_refused of string
  | Event of { request_id : string; event : Operation_runner.event }
      (** The worker has already saved [Record_changed] and removed the
          record on [Ended]; a failure comes as [Store_failed]. *)
  | Store_failed of { request_id : string; problem : string }
  | Run_stopped of { request_id : string; problem : string }

(** What the chat is doing with a message. One at a time: a message sent
    while another runs waits as a saved one. *)
type activity =
  | Idle
  | Saving  (** [Send] went to the worker; [Started] or [Send_refused] comes next. *)
  | Running of string  (** The request id of the message running. *)
  | Reloading_after_end
      (** The message ended; the latest page is being read before the live
          reply goes and the next saved message runs. *)

type t = {
  keeper : string;
  rows : Keeper_chat_wire_t.keeper_chat_history_row list;  (** Oldest first. *)
  has_more : bool;
  next_cursor : string option;
  sent_text : string option;  (** The message sent, shown until the history page holds it. *)
  live : Live_reply.t option;
  notice : notice option;
  activity : activity;
  saved : (Chat_operation.record * Stream_request.t) list;
      (** Saved messages waiting for the one running to end, oldest first. *)
  shown_at_sign_in : (string * Chat_operation.shown) list;
      (** What the screen showed of a run the token refusal stopped, by
          request id, so it resumes after sign-in where it was. *)
}

val create : keeper:string -> t * request list
(** A new chat screen; it reads the latest page. *)

val sending : t -> bool
(** Not [Idle]: the send button waits. *)

val send : t -> string -> t * request list
(** The user sends [text]. Nothing happens for a blank text or while a
    message is running. *)

val load_earlier : t -> t * request list
(** The page before the oldest shown, when there is one. *)

val resume : t -> Chat_operation.record -> t * request list
(** Picks up a saved message: one the app quit during, or one the token
    refusal stopped. A record already running or waiting is ignored. *)

val handle : t -> reply -> t * request list
