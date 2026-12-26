(** The declaration a person's Keeper is created with (RFC
    a-persons-keeper-runs-on-the-engine, S2 / stack A3-2).

    A person's Keeper is a record of the authorization log plus one
    [keepers/<engine_name>.toml] file: the log names the owner, the engine
    name and the Runtime, and the declaration is what the engine reads when it
    starts the Keeper.

    {b What this module decides, and what it does not.} It renders the
    declaration of a {!choice} ({!make}) and writes it when a caller asks
    ({!commit}). Who asks, and in which order the log and the declaration are
    written, belong to the caller.

    {b The values.}
    - [owned_by_person = true]: the log says who owns the Keeper. Without a log
      the first boot takes the definitions it finds for the operator's, and
      this line keeps a person's out of them.
    - [activation_mode]: the owner's, or {!default_activation_mode}, so that
      making a Keeper spends nothing of the owner's subscription (user decision
      2026-12-22).
    - [instructions]: the owner's, or {!default_instructions}, after a line
      with the name the owner gave the Keeper (RFC §3.2).
    - [tools.native = "none"], [tools.masc_enabled = false]: a person's Keeper
      does not get the operator's tool set. It gets the Board reads
      ({!Keeper_masc_tools.Board_reads}, RFC §3.8), which come from who owns it
      and not from this file. Both are written out. The engine adds a missing one to the file when it first
      starts the Keeper ([Keeper_turn_up_args]), and a reader of the file
      should see the two.
    - [sandbox_profile], [sandbox_image], [network_mode]: the values the
      fresh-install Keeper declaration shipped with when this was written. The
      RFC does not read what a Keeper without file tools needs here (§4, "sandbox"), so
      this follows that declaration rather than inventing a value. Changing
      it changes where a person's Keeper runs, and that is a decision, not a
      detail. *)

(** Whether the Keeper takes turns of its own. The mode that waits for an
    operator to start the Keeper ({!Keeper_activation_mode.Manual}) is not the
    owner's to choose, so it has no value here. *)
type activation_mode =
  | On_demand
  | Autonomous

(** ["on_demand"] or ["autonomous"], and [None] for any other text. *)
val activation_mode_of_string : string -> activation_mode option

(** {!On_demand}. *)
val default_activation_mode : activation_mode

(** What a Keeper is told when its owner wrote no instructions. *)
val default_instructions : string

(** What the owner chose. [None] takes the default in a new declaration, and
    accepts whatever a declaration that is already there has. *)
type choice =
  { activation_mode : activation_mode option
  ; instructions : string option
  }

(** A declaration the engine's loader accepts. *)
type t

(** The declaration of [choice] for the Keeper its owner calls [keeper_id]. The
    loader judges it here ([Keeper_types_profile.materialization_defaults_of_content]),
    so a caller can refuse the owner's text before it records the Keeper. The
    error is the loader's reason and names no path. *)
val make : keeper_id:Authz_types.Keeper_id.t -> choice -> (t, string) result

(** The complete bytes of the file. They name no [keeper.name]: the loader
    takes the name from the file name and refuses a key that disagrees. *)
val content : t -> string

(** Whether the bytes of a definition say that the server wrote it for a
    person's Keeper. Who owns a Keeper is read from the authorization log and
    never from here. Only the enrollment of the operator's definitions asks,
    and the first boot does so with no log to ask. [false] for bytes that are no
    TOML: ask after the loader accepted them. *)
val written_for_a_person : string -> bool

(** {b Writing it.} The Keeper is created by a request that knows only its
    [base_path], not a [Workspace.config]: the multi-account server builds no
    workspace state. This is therefore a second, narrow entry point beside
    [Keeper_turn_up_config_persistence.commit_declaration] rather than a
    caller that dresses a [base_path] up as a [Workspace.config].

    {b Order and repair.} The log record draws the engine name the file is
    named by, so the log is written first. A record without a declaration only
    means the Keeper does not run, and the engine starts no declaration the
    log does not name ([Runtime_account_access.engine_keeper_admission]).
    Asking again writes the missing file. *)

(** What {!commit} found or did. *)
type outcome =
  | Created
  (** Nothing was there and the declaration was written. *)
  | Already_present
  (** A declaration was there and has every value the owner chose. Nothing was
      written, so a retry of a creation request gets this answer. *)

(** Why the declaration is not the owner's choice. *)
type error =
  | Name_not_a_file_component of string
  (** The engine name is not a single path component, so it could name a file
      outside the [keepers] directory. *)
  | Path_unreadable of { path : string; reason : string }
  | Path_escapes_base_path of { path : string; base_path : string }
  (** The resolved path is not under [base_path]: a symlinked [keepers]
      directory, for instance. *)
  | Read_failed of { path : string; reason : string }
  (** What is there now cannot be read, or the engine would refuse it. *)
  | Other_values_present of { path : string }
  (** A declaration is there and has another value than one the owner chose.
      Replacing a Keeper's instructions is a decision, not a retry. *)
  | Write_failed of { path : string; reason : string }

(** The path a declaration of [engine_name] is written to:
    [<engine_name>.toml] in {!Config_dir_resolver.keepers_dir_for_base_path}. *)
val path_for : base_path:string -> engine_name:string -> (string, error) result

(** Read the same declaration that creation checks, including the name its
    owner gave the Keeper. The caller must authorize the turn first and use
    the engine name from that owner's record. Missing or unreadable files
    never supply default instructions. *)
val instructions :
  base_path:string -> engine_name:Authz_types.Engine_name.t -> (string, error) result

(** Give [engine_name] this declaration, unless it has one.

    A file that is there is never replaced. It is read with the engine's loader
    and compared value by value, so one the engine wrote out in another form is
    still the owner's.

    A new file goes through
    [Keeper_turn_up_config_persistence.commit_declaration_at_base_path]: the
    same locks, the same before-image journal and the same atomic replacement a
    Keeper configuration write already has. A write that lost a race is decided
    again on what the winner left. *)
val commit : base_path:string -> engine_name:string -> t -> (outcome, error) result

(** One line for a log. It names the path. *)
val error_message : error -> string
