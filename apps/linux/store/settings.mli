(** The server address and the Worker token the app connects with. Both
    are files in the app's config folder: [server] holds the address and
    [worker.token] the token, mode 0600 in a 0700 folder, as masc keeps its
    own auth files (local-operator.pat). [MASC_TOKEN], when set and not
    blank, is used over the file, as the TUI reads it. Decided by the
    operator 2026-12-03; the Swift apps keep the token in the Keychain. *)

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
      (** No [MASC_TOKEN], and no [worker.token] file or a blank one. The
          saved address comes with it, for the form to show. *)
  | Unreadable of string  (** A file could not be read, with Eio's words. *)

val load : getenv:(string -> string option) -> Eio.Fs.dir_ty Eio.Path.t -> (t, problem) result
(** Reads the folder. Surrounding whitespace in either file is dropped. *)

val parse_server : string -> (Uri.t, problem) result
(** An absolute [http] or [https] URL with a host. *)

val save : Eio.Fs.dir_ty Eio.Path.t -> t -> (unit, string) result
(** Writes both files, each whole. *)
