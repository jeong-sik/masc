(** Reading a Muse Code account's subscription windows through the official
    CLI, without a turn.

    muse 1.4.25 answers [muse usage --json] ("Show your subscription
    allowance (no model turn)") with the account's current and weekly
    windows. Given an argument that is not one of its commands, muse takes it
    as a prompt for a session, so a release without [usage] could start one:
    the read asks [--version] first and sends nothing below
    {!minimum_version}. Both commands run with the environment the ACP host
    starts from ({!Runtime_acp_host_command.official_client_environment}), so they
    use the operator's own Muse sign-in and do not update the binary, in an
    empty working folder that is removed when the read ends. *)

val read_timeout_s : float
(** The bound on each subprocess of one read: the version probe and the
    usage command. *)

val minimum_version : int * int * int
(** The first muse release measured to answer [usage --json] without a
    turn. *)

type phase =
  | Version_probe  (** [muse --version]. *)
  | Usage_command  (** [muse usage --json]. *)

type error =
  | Working_folder_unavailable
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
      (** [--version] did not print [Muse Code MAJOR.MINOR.PATCH]; carries
          what it printed, trimmed. *)
  | Version_too_old of string
      (** Below {!minimum_version}: [usage] could be a prompt, so it is not
          sent. *)
  | Output_not_json
  | Decode_failed of Runtime_provider_usage_window.decode_error

val error_to_string : error -> string

val parse_version : string -> (int * int * int) option
(** [Muse Code MAJOR.MINOR.PATCH] after trimming, optionally followed by one
    build word in parentheses ([Muse Code 1.4.25 (1.4.25-R9361.1)]), all
    three parts decimal; anything else is [None]. *)

val read
  :  cli_path:string
  -> strip_env:string list
  -> (float * Runtime_provider_usage_window.report, error) result
(** Look for the client command [cli_path] as a turn does, check the version,
    run [usage --json], and decode the answer with
    {!Runtime_provider_usage_window.decode_muse_usage}: the moment the host
    took it, in epoch seconds, and the windows. [strip_env] is the binding's
    own [strip-env]. Nothing is recorded here. *)
