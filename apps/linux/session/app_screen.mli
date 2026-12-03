(** The window as a value: whether the app is connected and as whom, the
    Keeper list, and the chats opened. The chats, their drafts and the
    saved records they resume belong to the scope of the connection they
    were opened in (Connection_scope: the server and the account). The
    window shows only the scope connected now; a scope left keeps its
    chats, which take their runs' replies and come back with it. Answers
    from the worker and the user's actions come in; commands to the worker
    go out. The Swift app's Connection, KeeperListView and ChatModels,
    without the drawing. *)

open Masc_desktop_net

type connection =
  | Loading  (** The settings are being read. *)
  | Disconnected of { problem : string option; server_text : string }
      (** The connect form: the address to show in it, and why it is shown. *)
  | Identifying of Http_exchange.server  (** Asking the server whom the token belongs to. *)
  | Unidentified of { server : Http_exchange.server; failure : Server_reads.failure }
      (** The server did not say; [refresh_roster] asks again. *)
  | Connected of Worker.connection

type t

val connection : t -> connection

val roster : t -> (Server_reads.roster, Server_reads.failure) result option
(** The scope's latest Keeper list read; [None] before the first comes and
    while no scope is connected. *)

val selected : t -> string option
(** The Keeper whose chat is shown. *)

val notice : t -> string option
(** A problem of the scope connected, not of one chat. *)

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
    waits until its scope is connected again. *)

val refresh_roster : t -> t * Worker.command list
(** Reads the Keeper list again, or asks again whom the token belongs to
    when the server did not say. *)

val select : t -> string -> t * Worker.command list
(** Shows a Keeper's chat in the scope connected, opening it on first use. *)

val chat : t -> string -> Chat_screen.t option
(** A Keeper's chat in the scope connected. *)

val act : t -> string -> (Chat_screen.t -> Chat_screen.t * Chat_screen.request list) -> t * Worker.command list
(** Applies a user action ([Chat_screen.send], [load_earlier]) to a
    Keeper's open chat in the scope connected. Nothing for a Keeper not
    open or while not connected. *)

val answer : t -> Worker.answer -> t * Worker.command list
