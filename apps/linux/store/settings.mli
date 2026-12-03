(** The server address and Worker token the app connects with. A single
    [connection.json], mode 0600 in a 0700 folder, stores them together.
    The prior [server] and [worker.token] files are read when that document
    is absent. [MASC_TOKEN], when set and not blank, overrides the saved
    token. The Swift apps keep their token in the Keychain. *)

val config_folder : getenv:(string -> string option) -> (string, string) result
(** [$XDG_CONFIG_HOME/masc-desktop] when that is absolute, else
    [$HOME/.config/masc-desktop] (XDG Base Directory); an error when
    neither is set. *)

val state_folder : getenv:(string -> string option) -> (string, string) result
(** Where Operation_store keeps the records:
    [$XDG_STATE_HOME/masc-desktop/operations] when that is absolute, else
    [$HOME/.local/state/masc-desktop/operations]. *)

val server_file : string
val token_file : string
val connection_file : string

type t = {
  server : Uri.t;
  token : string;
}

type destination
(** The connection's HTTP destination and exact Worker credential. *)

val destination_of : server:Uri.t -> token:string -> destination
val destination : t -> destination
val destination_key : destination -> string
(** An opaque digest for local storage keys. *)

type problem =
  | No_server  (** No [server] file, or a blank one. *)
  | Bad_server of string  (** The address is not an absolute http or https URL. *)
  | No_token of Uri.t
      (** No [MASC_TOKEN] and no nonblank saved token. The
          saved address comes with it, for the form to show. *)
  | Unreadable of string  (** A file could not be read, with Eio's words. *)

val load : getenv:(string -> string option) -> Eio.Fs.dir_ty Eio.Path.t -> (t, problem) result
(** Reads the paired document, or the legacy split files when absent. *)

val parse_server : string -> (Uri.t, problem) result
(** An absolute [http] or [https] URL with a host. *)

val save : Eio.Fs.dir_ty Eio.Path.t -> t -> (unit, string) result
(** Atomically replaces the address and saved token together. *)
