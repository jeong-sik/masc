(** The window as a value: whether the app is connected, the Keeper list,
    and one chat per Keeper opened. Answers from the worker and the user's
    actions come in; commands to the worker go out. The Swift app's
    Connection, KeeperListView and ChatModels, without the drawing. *)

open Masc_desktop_store

type connection =
  | Loading  (** The settings are being read. *)
  | Disconnected of { problem : string option; server_text : string }
      (** The connect form: the address to show in it, and why it is shown. *)
  | Connected of Settings.t

type t = {
  connection : connection;
  roster : (Masc_desktop_net.Server_reads.roster, Masc_desktop_net.Server_reads.failure) result option;
      (** The latest Keeper list read; [None] before the first comes. *)
  chats : (string * Chat_screen.t) list;  (** By Keeper, in the order opened. *)
  selected : string option;  (** The Keeper whose chat is shown. *)
  notice : string option;  (** A problem of the window, not of one chat. *)
  waiting : (string * Chat_screen.request) list;
      (** By Keeper, the requests the chats made while not connected,
          oldest first; they go with the next connection. *)
}

val default_server : string
(** [http://127.0.0.1:8935], masc's own address (docs/INSTALL.md), as the
    Swift app fills its form. *)

val start : unit -> t * Worker.command list

val connect : t -> server_text:string -> token:string -> t * Worker.command list
(** The connect form's button. A bad address or a blank token stays on the
    form with the problem. *)

val disconnect : t -> t * Worker.command list
(** Back to the form. Messages already running go on with the token they
    started with, and their chats take each reply; what a chat asks for
    then waits for the next connection. *)

val refresh_roster : t -> t * Worker.command list

val select : t -> string -> t * Worker.command list
(** Shows a Keeper's chat, opening it on first use. *)

val chat : t -> string -> Chat_screen.t option

val act : t -> string -> (Chat_screen.t -> Chat_screen.t * Chat_screen.request list) -> t * Worker.command list
(** Applies a user action ([Chat_screen.send], [load_earlier]) to a
    Keeper's open chat. Nothing for a Keeper not open or while not
    connected. *)

val answer : t -> Worker.answer -> t * Worker.command list
