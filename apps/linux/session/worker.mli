(** The Eio side of the app, in a domain of its own (RFC D6 rule 2): it
    reads the settings and the saved records, writes them, makes the
    server's reads and runs each message's operation. Commands come
    through one mailbox and answers go back through another; GTK values
    never reach it. Each command carries the server it goes to, so the
    worker keeps no connection state. *)

open Masc_desktop_store

type command =
  | Load_settings  (** [Settings_loaded], then [Saved_records] when they load. *)
  | Connect of Settings.t  (** Save the settings: [Connected], then [Saved_records]. *)
  | Read_roster of Masc_desktop_net.Http_exchange.server
  | Chat of { server : Masc_desktop_net.Http_exchange.server; keeper : string; request : Chat_screen.request }
  | Quit  (** Stop every read and run; saved records stay for the next start. *)

type answer =
  | Settings_loaded of (Settings.t, Settings.problem) result
  | Connected of (Settings.t, string) result
  | Saved_records of {
      destination : Settings.destination;
      loaded : (Operation_store.loaded, string) result;
    }
  | Roster of {
      destination : Settings.destination;
      roster : (Masc_desktop_net.Server_reads.roster, Masc_desktop_net.Server_reads.failure) result;
    }
  | Chat_reply of { destination : Settings.destination; keeper : string; reply : Chat_screen.reply }
      (** A read's and a run's answers carry their destination, so the screen
          applies them only to the chat owned by that connection. *)

val server_of : Settings.t -> Masc_desktop_net.Http_exchange.server
(** The address and token a command goes with. *)

val destination_of : Masc_desktop_net.Http_exchange.server -> Settings.destination

val read_timeout_s : float
(** 30 s for a roster or history read, as the lookup's. *)

val run :
  Eio_unix.Stdenv.base ->
  getenv:(string -> string option) ->
  config:Eio.Fs.dir_ty Eio.Path.t ->
  records:Eio.Fs.dir_ty Eio.Path.t ->
  commands:command Mailbox.t ->
  answers:answer Mailbox.t ->
  unit
(** Serves commands until [Quit]. *)
