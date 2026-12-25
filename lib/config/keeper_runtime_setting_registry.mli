(** Typed authority for Keeper-owned runtime settings.

    A setting is public only when this registry names its environment variable,
    optional [runtime.toml] key, value contract, default, and concrete runtime
    consumers.  Runtime loaders, operator JSON, documentation, and census tests
    project this data instead of maintaining parallel lists. *)

type value_kind =
  | Boolean
  | Integer of Shared_types.Number_unit.t
  | Float of Shared_types.Number_unit.t
  | String

type value_range =
  | Unbounded
  | Integer_range of
      { min_inclusive : int option
      ; max_inclusive : int option
      }
  | Float_range of
      { lower : Shared_types.Config_field_kind.bound option
      ; upper : Shared_types.Config_field_kind.bound option
      }

(** How a row is fed. [Toml_and_env key]: the TOML key seeds the variable, and a
    variable set in the process environment is a caller override that wins.
    [Toml_only key]: the TOML key is the only input and the process environment
    is never read, so the shell that started the server cannot change what the
    file says; [env_name] is then only the key the boot load stores the value
    under. [Env_only]: no TOML key. *)
type exposure =
  | Toml_and_env of string
  | Toml_only of string
  | Env_only

(** How {!effective_value} reads a row: [Reader] renders the owning typed
    accessor the runtime consumer calls; [Credential_presence] reports only
    whether the variable holds a non-blank value. *)
type effective =
  | Reader of (unit -> string)
  | Credential_presence

(** The operator-facing group a row is listed under. *)
type category =
  | Turn
  | Bootstrap
  | Lifecycle
  | Heartbeat
  | Diagnostics
  | Supervisor
  | Metrics
  | Memory
  | Maintenance
  | Media
  | Board
  | Transport
  | Sandbox
  | Web_search
  | Operator
  | Host_pressure
  | Otel
  | Lane_addons
  | Session
  | Voice
  | Dashboard
  | Shutdown

(** When a value saved to runtime.toml takes effect. [On_save]: every reader
    calls the row's accessor at each use, and
    {!Keeper_runtime_config.apply_saved} puts the saved value where that
    accessor reads it. [After_restart]: a reader keeps the value it read when
    the server or its own loop started, so a saved value waits for one. *)
type applies =
  | On_save
  | After_restart

(** Where the operator surface reads a row's default from. [Shown] restates it
    here: a value, or a phrase such as ["(none)"]. [Shipped key] is the value
    the config/runtime.toml of this masc build holds at [key], read when it is
    shown, so the value lives in that file alone. *)
type default =
  | Shown of string
  | Shipped of string

type setting =
  { env_name : string
  ; exposure : exposure
  ; effective : effective
  ; value_kind : value_kind
  ; value_range : value_range
  ; value_meaning : (string -> (unit, string) result) option
        (** What the value has to mean past its type and range: a pure check
            of the text the boot load stores for the key, with the reason it
            refuses. The row's reader decides by the same function, so
            validating the file's text and reading the value agree. *)
  ; applies : applies
  ; unset_problem : unit -> string option
        (** Why leaving the row out does not work on this host: what the reader
            falls back to cannot be used. [effective] shows the row as unset
            then. [None] while the row holds a value. *)
  ; default : default
  ; consumers : string list
  ; category : category
  ; description : string
  }

val all : setting list
(** Complete registry, including explicitly environment-only rows. *)

val toml_settings : setting list
(** The rows that own a TOML key. *)

val on_save_settings : setting list
(** The rows of [toml_settings] whose saved value holds without a restart
    ([On_save]). *)

val file_owned_env_names : string list
(** The [env_name] of every row whose only input is its TOML key ([Toml_only]).
    The loader declares these to {!Config_boot_overrides} before it applies the
    file; the process environment is not read for them from then on. *)

val toml_env_mappings : (string * string) list
(** TOML key to environment name, one pair per row of [toml_settings]. *)

val toml_key_opt : setting -> string option
val find_by_toml_key : string -> setting option

val reads_process_env : setting -> bool
(** [false] only for a [Toml_only] row: the process environment does not feed
    it, so a variable of the same name is not a caller override. *)

val default_display : setting -> string
(** The row's default as the operator surface shows it. A [Shipped] key that
    this build's runtime.toml does not hold raises
    {!Env_config_core.Config_error}: the build is broken. *)

val unset_display : string
(** Canonical rendering of an optional setting left unset (["(none)"]). *)

val set_display : string
(** Rendering of a set value that must not be shown (["(set)"]). *)

val derived_display : string
(** Rendering of a setting that, left unset, the server works out from other
    settings (["(derived)"]). *)

val provider_default_display : string
(** Rendering of a setting left unset so the selected runtime keeps its
    provider default (the thinking request). *)

val is_unset_display : string -> bool
(** [true] only when a registry display value is blank or equals one of the
    canonical unset markers ({!unset_display}, {!derived_display},
    {!provider_default_display}). *)

val display_file_float : float -> string
(** Render a file-backed float with enough digits to recover the same value.
    The existing [%g] spelling is preserved when it already round-trips. *)

val effective_value : setting -> string
(** The value the row's runtime consumer reads, rendered for operators. Never
    echoes raw process input: a malformed or clamped value shows as its owner
    resolves it, and a credential only as ["(set)"] or ["(none)"].
    @raise Env_config_core.Config_error when the owner rejects the input. *)

val effective_source : setting -> Config_boot_overrides.source
(** The layer that supplies {!effective_value}. For a row the process
    environment does not feed ({!reads_process_env}) it is the runtime file or
    the default, whatever the shell exported. *)

val source_label : Config_boot_overrides.source -> string
(** ["toml"], ["env"] or ["default"], as every operator surface spells it. *)

val value_kind_label : value_kind -> string
val value_range_label : value_range -> string
val category_label : category -> string

val schema_to_yojson : unit -> Yojson.Safe.t
(** Machine-readable catalog used by operator surfaces and generated docs. *)
