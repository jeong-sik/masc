(** The server address and the credential the app connects with
    (RFC-native-keeper-chat-clients D3). A single [connection.json]
    (connection.atd), mode 0600 in a 0700 folder, stores them together, so
    a save that stops halfway leaves the old pair or the new one, never an
    address with another's credential. [MASC_TOKEN], when set and not
    blank, takes the place of the saved credential. The Swift apps keep
    their token in the Keychain. *)

val config_folder : getenv:(string -> string option) -> (string, string) result
(** [$XDG_CONFIG_HOME/masc-desktop] when that is absolute, else
    [$HOME/.config/masc-desktop] (XDG Base Directory); an error when
    neither is set. *)

val state_folder : getenv:(string -> string option) -> (string, string) result
(** Where the records are kept:
    [$XDG_STATE_HOME/masc-desktop/operations] when that is absolute, else
    [$HOME/.local/state/masc-desktop/operations]. Each connection scope's
    Operation_store is a folder below it, named by [Connection_scope.key]. *)

val connection_file : string

(** What the app signs in with. *)
type credential =
  | Workspace of string
      (** The masc workspace folder on this computer, an absolute path:
          the app signs in with its local operator key (Local_login). *)
  | Token of string  (** A bearer token. *)

type t = {
  server : Uri.t;
  credential : credential;
}

val same : t -> t -> bool
(** The same address and the same credential. *)

(** Why a credential's value cannot be used. *)
type credential_problem =
  | Blank_workspace
  | Relative_workspace of string  (** Not an absolute path. *)
  | Blank_token

type problem =
  | No_server  (** No [connection.json], or a blank address in it. *)
  | Bad_server of string  (** The address is not an absolute http or https URL. *)
  | Bad_credential of {
      server : Uri.t;  (** The saved address, for the form to show. *)
      problem : credential_problem;
    }  (** No [MASC_TOKEN], and the saved credential cannot be used. *)
  | Unreadable of string
      (** The file could not be read, or is not the shape connection.atd
          names, with the reader's words. *)

val load : getenv:(string -> string option) -> Eio.Fs.dir_ty Eio.Path.t -> (t, problem) result
(** Reads [connection.json]. Surrounding whitespace in either value is dropped. *)

val parse_server : string -> (Uri.t, problem) result
(** An absolute [http] or [https] URL with a host. *)

val parse_credential : credential -> (credential, credential_problem) result
(** The value without surrounding whitespace: a nonblank token, or a
    nonblank absolute workspace folder. *)

val save : Eio.Fs.dir_ty Eio.Path.t -> t -> (unit, string) result
(** Atomically replaces the address and the credential together. *)
