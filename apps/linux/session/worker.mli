(** The Eio side of the app, in a domain of its own (RFC D6 rule 2): it
    reads the settings and the saved records, writes them, makes the
    server's reads and runs each message's operation. Commands come
    through one mailbox and answers go back through another; GTK values
    never reach it. Each command carries the connection it goes with, so
    the worker keeps no connection state. *)

open Masc_desktop_net
open Masc_desktop_store

(** A server and token the window connected with, and whom the token
    belongs to there. *)
type connection = {
  server : Http_exchange.server;
  scope : Connection_scope.t;
}

type command =
  | Load_settings  (** [Settings_loaded]. *)
  | Connect of Settings.t  (** Save the settings: [Settings_saved]. *)
  | Identify of Http_exchange.server  (** Ask whom the token belongs to: [Identified]. *)
  | Load_records of Connection_scope.t
      (** [Saved_records] of the scope. Each scope's records are in a
          folder of their own, named by [Connection_scope.key], so another
          server's or another account's are never loaded, run or removed
          with them. *)
  | Read_roster of connection
  | Chat of { connection : connection; keeper : string; request : Chat_screen.request }
  | Quit  (** Stop every read and run; saved records stay for the next start. *)

type answer =
  | Settings_loaded of (Settings.t, Settings.problem) result
  | Settings_saved of (Settings.t, string) result
  | Identified of { server : Http_exchange.server; scope : (Connection_scope.t, Server_reads.failure) result }
  | Saved_records of { scope : Connection_scope.t; loaded : (Operation_store.loaded, string) result }
  | Roster of { connection : connection; roster : (Server_reads.roster, Server_reads.failure) result }
  | Chat_reply of { connection : connection; keeper : string; reply : Chat_screen.reply }
      (** A read's and a run's answers name the connection they went with:
          its scope picks the chat, and its token tells a refusal of the
          one in use from an older one's. *)

val server_of : Settings.t -> Http_exchange.server
(** The address and token a command goes with. *)

val read_timeout_s : float
(** 30 s for a whoami, roster or history read, as the lookup's. *)

val run :
  Eio_unix.Stdenv.base ->
  getenv:(string -> string option) ->
  config:Eio.Fs.dir_ty Eio.Path.t ->
  records:Eio.Fs.dir_ty Eio.Path.t ->
  commands:command Mailbox.t ->
  answers:answer Mailbox.t ->
  unit
(** Serves commands until [Quit]. *)
