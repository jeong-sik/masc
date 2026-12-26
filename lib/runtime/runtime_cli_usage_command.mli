(** The one command of an official CLI that answers an account's usage without
    a turn, sent only to a release known to read it as a command.

    The CLIs take an argument they do not know as a prompt, so the read asks
    [--version] first and sends nothing to an older release. *)

type phase =
  | Version_probe  (** [<cli> --version]. *)
  | Usage_command

type error =
  | Working_folder_unavailable
      (** The disposable folder the CLI runs in could not be prepared. *)
  | Command_refused of
      { phase : phase
      ; detail : string
      }  (** No process ran: the spawn was refused. *)
  | Command_failed of
      { phase : phase
      ; status : Unix.process_status
      ; stderr_tail : string
      }
  | Version_unreadable of string
      (** [--version] did not print a version; carries what it printed,
          trimmed. *)
  | Version_too_old of string
      (** The usage command could be a turn, so it is not sent. *)
  | Output_not_json
  | Decode_failed of Runtime_provider_usage_window.decode_error

type 'report t =
  { client : Runtime_official_cli_install.client  (** Whose command it is, named in an error. *)
  ; working_folder : string  (** What the disposable folder is, in an error. *)
  ; parse_version : string -> Runtime_cli_version.t option
  ; version_form : string  (** What [parse_version] takes, in an error. *)
  ; minimum_version : Runtime_cli_version.t
  ; arguments : string list  (** The usage command after the CLI's path. *)
  ; command : string  (** The usage command, in an error. *)
  ; sent_to_an_older_cli : string
      (** What the usage command is to an older release, in an error. *)
  ; timeout_sec : float  (** The bound on each of the two processes. *)
  ; decode : Yojson.Safe.t -> ('report, Runtime_provider_usage_window.decode_error) result
  }

val error_to_string : 'report t -> error -> string

val read : 'report t -> cli_path:string -> env:string array -> cwd:string -> ('report, error) result
(** The program [cli_path] names for the client, its version, then the usage
    command, then its JSON decoded. *)

val in_temporary_folder :
  purpose:string -> remove:(string -> unit) -> (string -> ('a, error) result) -> ('a, error) result
(** Runs the read in a new folder ({!Runtime_process_folder.create}) and
    removes the folder after it, a cancelled read included. A system error on
    the way is {!Working_folder_unavailable}. *)
