(** The reads the screen makes besides chat/stream: the Keeper list and a
    Keeper's chat history pages. A port of the Swift client's
    ChatServerReads, with the reason a read brought nothing kept. *)

open Masc_desktop_chat

(** Why a read brought no value. *)
type failure =
  | Token_refused  (** 401. *)
  | No_answer of Chat_operation.interruption
      (** No HTTP answer, or 408, 429, 5xx: the same read may work later. *)
  | Refused of int  (** Another status: the same read gets the same answer. *)
  | Unreadable of string
      (** The body is not the shape keeper_chat_wire.atd names, with the
          reader's words. *)
  | Raised of string
      (** The read raised inside this app, with the exception's words: a
          defect to fix, not the server's answer. *)

type roster = {
  rows : Keeper_chat_wire_t.keeper_roster_row list;
  unreadable : Keeper_chat_wire_t.keeper_roster_unreadable_row list;
      (** Keepers whose settings the server could not read, with the error. *)
}

val roster_path : string list
(** [api/v1/gate/keepers], by segment. *)

val history_path : keeper:string -> string list
(** [api/v1/keepers/:k/chat/history/page], by segment. *)

val history_page_limit : int
(** 40 rows a page, as the Dashboard's keeper-chat-history.ts and the Swift app. *)

val whoami_path : string list
(** [api/v1/auth/whoami], by segment. *)

val roster_of_body : string -> (roster, string) result
(** The list answer is [{count, keepers, items, total, limit, truncated}];
    only [items] has a type in keeper_chat_wire.atd, so only it is read. An
    item with an [effective_meta_error] key reads as an unreadable row, as
    the ATD says to pick each item's decoder. *)

val history_page_of_body : string -> (Keeper_chat_wire_t.keeper_chat_history_page, string) result
(** Exactly one JSON value of the page's shape. *)

val principal_of_body : string -> (Whoami_t.principal, string) result
(** Exactly one JSON value with a [principal] of a kind whoami.atd names. *)

val catching : (unit -> ('a, failure) result) -> ('a, failure) result
(** Runs a read; an exception it raises comes back as [Raised], except
    cancellation, which goes on. [roster] and [history_page] run in it. *)

val roster : Eio_unix.Stdenv.base -> timeout_s:float -> Http_exchange.server -> (roster, failure) result
(** [GET api/v1/gate/keepers?detailed=false]: the route reads a missing
    [detailed] as true (RFC §1.1). *)

val history_page :
  Eio_unix.Stdenv.base ->
  timeout_s:float ->
  Http_exchange.server ->
  keeper:string ->
  cursor:string option ->
  (Keeper_chat_wire_t.keeper_chat_history_page, failure) result
(** One page of a Keeper's history, newest last; [cursor] is the
    [next_cursor] of the page after it, to read the one before. *)

val whoami : Eio_unix.Stdenv.base -> timeout_s:float -> Http_exchange.server -> (Whoami_t.principal, failure) result
(** [GET api/v1/auth/whoami]: whom the credential belongs to. The route lets
    every role that may read through (Read_auth), a Worker included. *)
