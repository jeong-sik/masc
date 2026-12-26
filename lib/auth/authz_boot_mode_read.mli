(* This module reads what the boot judgment of the account
   mode decides on. Reading a file that is there as absent would boot a
   rolled-back installation as fresh. *)

(** What the boot reads for {!Authz_boot_mode.judge}, and what it does with the
    answer.

    It reads three things: [config.json], the authorization log
    ([authz.jsonl]), and the external store that the install record names. A file that is not there and a file that is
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

(** Whether [config.json] under [base_path] decodes. A missing file decodes.
    A file that cannot be read, is not a JSON object, or is refused by the
    decoder is [Not_decoded]; a warning goes to the log for the first
    two. *)
val read_config : base_path:string -> Authz_boot_mode.config

(** Checks that [config.json] under [base_path] decodes, for commands that
    hold no lease. *)
val check_config : base_path:string -> (unit, Authz_boot_mode.refusal) result

val input : base_path:string -> config_dir:string option -> Authz_boot_mode.input

type changed = Changed_while_read
      (** A server wrote the external store while the two files were read, so
          what was read is not of one moment. The caller asks again. *)

(** {!input} for a person who asks, beside a running server too. It takes no
    lock and leaves both files as they are ({!Authz_jsonl_file.Make.look}): a
    last line that never ended is not cut, and is not read. *)
val look
  :  base_path:string
  -> config_dir:string option
  -> (Authz_boot_mode.input, changed) result

(** What {!look} would read if the install record named this store. For a store
    that was just made, before the install record is changed. *)
val look_over
  :  base_path:string
  -> Authz_install_record.Store_path.t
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
      (** Fresh workspace ([No_mode_event] + [Authz_high_water.Absent]) with a
          [config.json] that decodes: ready for {!Authz_activation.auto_bootstrap}. *)
  | Boot_multi_account
      (** The log made [Multi_account], the external store matches it, and
          [config.json] decodes. The server boots ({!multi_account}). *)
  | Stop of stop

val decide : Authz_boot_mode.input -> decision

(** The refusal of {!check_config} in the words of the boot
    ({!Authz_boot_mode.refusal_to_string}), and the config file to correct. *)
val refused_line : base_path:string -> Authz_boot_mode.refusal -> string

(** One line per reason, the first apart, so a stop always has a reason. An
    {!Authorization_uncertain} stop also says what the high-water mark
    found. *)
val reasons : Authz_boot_mode.input -> stop -> string * string list

(** What a start that stops says: the {!reasons}, the external store that a
    base path without its log still has, and for a stop over the log or the
    store a last line with the command that says what to do, [masc auth
    status]. *)
val messages
  :  base_path:string
  -> config_dir:string option
  -> Authz_boot_mode.input
  -> stop
  -> string * string list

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

(** The clients in [config.json]. A client names the environment variable
    or file holding its secret. Slack links an account for someone already
    signed in. [slack_apps] pairs each configured Slack app ID with the
    client for its Keeper's owner registration. *)
type login_clients =
  { google : Masc_domain.login_client option
  ; github : Masc_domain.login_client option
  ; slack : Masc_domain.login_client option
  ; slack_apps : (string * Masc_domain.login_client) list
  }

(** The login clients of the [config.json] that {!boot} judged. They come
    from the bytes the judgment read: the file is not read a second time, so
    a server does not judge one config and log persons in with another. *)
val multi_account_login_clients : multi_account -> login_clients

(** The login clients of [config.json] under [base_path], for a command that
    holds no lease. They come from the one read that {!check_config} judges,
    so a file that does not decode gives its refusal and no clients. *)
val read_login_clients
  :  base_path:string
  -> (login_clients, Authz_boot_mode.refusal) result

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
