(** Station installation arguments and the command stored in the package.
    Parsing and validation never invoke Python or a worker. *)

type location = {
  base_path : string;
  workspace : string;
  config_dir : string;
  installation : string;
}

type mode = Install | Dry_run | Publish of string
type presenter_review = Invitation | Patch
type runtime

val review_name : presenter_review -> string
(** The station output that carries this kind of request. *)

val companion : string
val clock : string
val recordings : string
(** Basenames used both for staging and in the station launch command. *)

type t = {
  location : location;
  mode : mode;
  keep_releases : int;
  patchbay_worker : string;
  programs : (string * string) list;
  station : string;
  (** Original station.toml bytes at validation, empty when no data directory was supplied. *)
  data_dir : string option;
  station_socket : string option;
  embedded_clock : bool;
  local_channel : string option;
  steer : bool;
  review_to : string list;
  connect_guest : string list;
  replace_patch : bool;
  runtime : runtime;
}

type upgrade = private {
  location : location;
  dry_run : bool;
  patchbay_worker : string;
  decide : string option;
  recording : string option;
}

type command = Print_preset | Help | Manual of t | Upgrade of upgrade

val parse : upgrade:bool -> string list -> (command, string) result
(** Pass arguments after removing the executable, checkout and optional
    upgrade subcommand. An upgrade first resolves the installation so
    a missing or disabled station needs no working interpreter or companion. *)

val for_upgrade : upgrade -> installed:string list -> (t, string) result
(** Recover this installation's worker settings from the installed command.
    The first pass is always [Dry_run]. Reuse its options with the returned
    publication ID for the commit pass. *)

val presenter_review : t -> presenter_review
(** The output selected for new scripts. Older packages may have left the
    invitation default implicit. An upgrade preserves their exact command. *)

val station_text : t -> (string, string) result
(** Read station.toml again under the original file policy. *)

val installed_socket : string list -> (string option, string) result
(** Accept one absolute station socket, passed separately or after an
    equals sign. A malformed or repeated option leaves the owner unknown. *)

val worker_command : t -> template:string list -> (string list, string) result
(** Supply the checkout's lane.toml command. Keep the launch template and
    append only the validated station arguments. Reject option drift on upgrade. *)

val check_upgrade : installed:string list -> planned:string list -> (unit, string) result
(** Compare the interpreter and all station arguments, ignoring only
    the launch template ahead of those arguments. *)
