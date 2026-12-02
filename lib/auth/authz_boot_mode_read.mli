(* This module reads what the boot judgment of the account
   mode decides on. Reading a file that is there as absent would boot a
   rolled-back installation as fresh. *)

(** What the boot reads for {!Authz_boot_mode.judge}, and what it does with the
    answer.

    It reads three things: the [account_mode] member and the other fields of
    [config.json], the authorization log ([authz.jsonl]), and the external store
    that the install record names. A file that is not there and a file that is
    there and cannot be read are different answers. Every read happens on each
    boot, so a base path that was restored to before its bootstrap is noticed.

    The log and the store are opened only when their file is there
    ({!Authz_presence}). Opening one ({!Authz_log.open_at_start},
    {!Authz_external_store.open_at_start}) cuts a last line that never ended
    and keeps a lock file next to it; a base path that has neither file gets no
    directory and no lock file. A missing store is absent (design 8.4), and so
    is a store whose directory is missing. A dangling symbolic link on the way
    to either file is not: it makes the file unreadable.

    The install record is read on every boot, and a config directory that fails
    its owner test ({!Authz_install_record}) refuses the boot even when no
    record is there.

    The boot calls {!boot} once, after it holds the BasePath lease and inside an
    Eio event loop, because the zones of the log and the store are
    [Eio.Mutex]es. [config_dir] is {!Env_config_core.masc_config_dir_opt}. *)

(** The [account_mode] member of a [config.json] that parsed as JSON. A value
    that is not an object has no member. A member that appears twice is
    {!Authz_boot_mode.Unknown_value}, whatever the two values are. *)
val requested_of_json : Yojson.Safe.t -> Authz_boot_mode.requested

(** What [config.json] under [base_path] asks for, and its other fields as the
    full decoder reads them. A missing file asks for nothing and has the
    default settings. A file that cannot be read, or is not JSON, asks for
    nothing and has unreadable settings; a warning goes to the log. A JSON
    object gives its member even when the full decoder refuses its other
    fields. *)
val read_config : base_path:string -> Authz_boot_mode.requested * Authz_boot_mode.settings

(** Checks the [account_mode] field of [config.json] under [base_path] for
    commands that hold no lease. [Error] for any value other than absent or
    ["Multi_account"]. *)
val check_config : base_path:string -> (unit, Authz_boot_mode.refusal) result

(** The mode that the last mode event of the log made, and the external
    high-water mark. *)
val read_log_and_store
  :  base_path:string
  -> config_dir:string option
  -> Authz_boot_mode.log_mode * Authz_boot_mode.high_water

val input
  :  base_path:string
  -> config_dir:string option
  -> anonymous_mutations:bool
  -> Authz_boot_mode.input

(** Why a boot does not go on. [Multi_account] with a high-water mark that is
    absent, does not match, or cannot be read is [AuthorizationUncertain]: no
    server serves the records of the accounts while the external store does not
    confirm the log. *)
type stop =
  | Refuse of Authz_boot_mode.refusal * Authz_boot_mode.refusal list
  | Authorization_uncertain

(** What the boot does. *)
type decision =
  | Boot_auto_bootstrap
      (** Fresh workspace ([No_mode_event] + [Authz_high_water.Absent]) with
          valid auth settings: ready for {!Authz_activation.auto_bootstrap}. *)
  | Boot_multi_account
      (** The log made [Multi_account], the external store matches it, and auth
          settings are valid. The server boots ({!multi_account}). *)
  | Stop of stop

val decide : Authz_boot_mode.input -> decision

(** The refusal of {!check_config} in the words of the boot
    ({!Authz_boot_mode.refusal_to_string}), and the config file to correct. *)
val refused_line : base_path:string -> Authz_boot_mode.refusal -> string

(** One line per reason, the first apart, so a stop always has a reason. An
    {!Authorization_uncertain} stop also says what the high-water mark
    found. *)
val messages : Authz_boot_mode.input -> stop -> string * string list

(** A base path that {!boot} judged an active multi-account installation. Only
    {!boot} makes one, so a server that skips the judgment does not open the
    authorization zone of an installation. *)
type multi_account

(** The base path that {!boot} read. *)
val multi_account_base_path : multi_account -> string

(** The external store that the install record names and that {!boot} read:
    the store the judgment compared with the log. The account server opens
    its zone over this path and the log of {!multi_account_base_path}. *)
val multi_account_external_store : multi_account -> string

(** The clients that the installation registered at its login providers, as
    [config.json] names them: the [google] and the [github] member, each
    [None] when the file has no such member. A client names the environment
    variable of its secret and holds no secret. *)
type login_clients =
  { google : Masc_domain.login_client option
  ; github : Masc_domain.login_client option
  }

(** The login clients of the [config.json] that {!boot} judged. They come
    from the bytes the judgment read: the file is not read a second time, so
    a server does not judge one config and log persons in with another. *)
val multi_account_login_clients : multi_account -> login_clients

(** What a boot discovers on a base path before serving. *)
type boot_state =
  | Needs_auto_bootstrap of
      { base_path : string
      ; login_clients : login_clients
      }
  | Multi_account of multi_account

(** {!input}, {!decide} and {!messages} in one call, over one read of the
    files: either an active multi-account workspace, a fresh workspace ready
    for auto-bootstrap, or the messages of the stop. *)
val boot
  :  base_path:string
  -> config_dir:string option
  -> anonymous_mutations:bool
  -> (boot_state, string * string list) result

(** Validates a base path for a host-local CLI tool without opening
    [authz.jsonl] or the external store (which a live server may be writing).
    Checks [config_dir] ownership via {!Authz_install_record.locate} and
    validates [config.json] via {!Authz_boot_mode.judge}, returning
    [Ok base_path] on both fresh and active multi-account workspaces. *)
val tool
  :  base_path:string
  -> config_dir:string option
  -> (string, string * string list) result
