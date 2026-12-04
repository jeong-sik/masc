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

(** Which history page a read is for. The reply names it, so a page that
    comes late is not taken for another. *)
type history_read =
  | Latest  (** The newest page. *)
  | After_end
      (** The newest page, read once the message ended: it holds the reply
          as rows, so the live reply goes when it comes. *)
  | Earlier of string  (** The page before this cursor. *)

(** An issued read of one page in this chat. Renewing the connection
    reissues pending reads with fresh IDs, including when the credential
    itself stays the same. The worker returns the request unchanged. *)
type history_request = private { id : int; page_kind : history_read }

(** What the worker is asked to do for this chat. *)
type request =
  | Read_history of history_request
  | Send of { text : string }
      (** Make the request, save its record, then run it: [Started] or
          [Send_refused] comes back. *)
  | Run of { record : Chat_operation.record; request : Stream_request.t; after_sign_in : Chat_operation.after_sign_in option }
      (** Resume a saved record: [Chat_operation.restore ?after_sign_in]. *)

(** What the worker answers. *)
type reply =
  | History of {
      read : history_request;
      page : (Keeper_chat_wire_t.keeper_chat_history_page, Masc_desktop_net.Server_reads.failure) result;
    }
  | Started of { request_id : string; text : string }
  | Send_refused of string
  | Event of { request_id : string; event : Operation_runner.event }
      (** The worker has already saved [Record_changed] and removed the
          record on [Ended]; a failure comes as [Store_failed]. *)
  | Store_failed of { request_id : string; problem : string }
  | Run_stopped of { request_id : string; problem : string }

(** What the chat is doing with a message. One at a time: a saved message
    the app quit during waits for the one running. *)
type activity =
  | Idle
  | Saving of string
      (** [Send] of this text went to the worker; [Started] or
          [Send_refused] comes next. *)
  | Running of string  (** The request id of the message running. *)
  | Reloading_after_end
      (** The message ended; the [After_end] page is being read before the
          live reply goes and the next saved message runs. *)

type t = {
  keeper : string;
  rows : Keeper_chat_wire_t.keeper_chat_history_row list;  (** Oldest first. *)
  has_more : bool;
  next_cursor : string option;
  last_read_id : int;
  newest_read : history_request option;
  earlier_read : history_request option;
  draft : string;  (** What the entry holds; it stays when the message is not taken. *)
  sent_text : string option;  (** The message sent, shown until the history page holds it. *)
  live : Live_reply.t option;
  notice : notice option;
  activity : activity;
  saved : (Chat_operation.record * Stream_request.t) list;
      (** Saved messages waiting for the one running to end, oldest first. *)
  after_sign_in : (string * Chat_operation.after_sign_in) list;
      (** How to resume each request that stopped for sign-in. *)
}

val create : keeper:string -> t * request list
(** A new chat screen; it reads the latest page. *)

val sending : t -> bool
(** Not [Idle]: the send button waits. *)

val reads_current : t -> history_request -> bool
(** Whether this exact outstanding read can still change the displayed page. *)

val reconnect : t -> t * request list
(** Reissue each outstanding page once, superseding replies from the previous connection. *)

val can_load_earlier : t -> bool
(** There is an earlier page and none is being read. *)

val edit_draft : t -> string -> t

val send : t -> t * request list
(** The user sends the draft. The draft empties when the message is taken;
    nothing happens, and the draft stays, for a blank draft or while a
    message is running. When the record cannot be saved the text comes
    back to an empty draft. *)

val load_earlier : t -> t * request list
(** The page before the oldest shown, when there is one and none is being
    read. *)

val resume : t -> Chat_operation.record -> t * request list
(** Picks up a saved message: one the app quit during, or one a refusal
    (401) stopped. A record already running or waiting is ignored. *)

val handle : t -> reply -> t * request list
