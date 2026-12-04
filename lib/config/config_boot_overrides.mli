(** Process-local typed boot configuration store.

    Holds startup-loaded typed configuration decoded directly from
    [runtime.toml] without round-tripping through fake environment strings.

    Precedence used by {!source} and standard readers:
    real process env > typed boot store > hardcoded default. A file-owned
    name (see {!declare_file_owned}) skips the process env: typed boot store
    > hardcoded default. *)

(** Typed scalar value decoded directly from [runtime.toml]. *)
type typed_value =
  | Bool of bool
  | Int of int
  | Float of float
  | String of string

val typed_value_to_string : typed_value -> string
(** Format a typed value for operator display projections. *)

val get_typed_opt : string -> typed_value option
(** Read the typed boot value for [name]. [None] if no boot value is set. *)

val set_typed : string -> typed_value -> unit
(** Store one typed boot value. CAS-based; safe under contention. *)

val set_typed_batch : (string * typed_value) list -> unit
(** Atomically apply a batch of typed boot values. *)

val get_opt : string -> string option
(** Operator/display string projection of the boot value for [name].
    Typed config readers should prefer {!get_typed_opt}. *)

val set : string -> string -> unit
(** Store a raw string boot override (for tests and string-typed settings). *)

val clear : string -> unit
(** Drop the boot override for [name]. CAS-based. *)

val declare_file_owned : string list -> unit
(** Declare the names whose only input is the runtime file; replaces any earlier
    declaration. The loader calls it at boot with the registry's file-owned
    names, before it reads or applies anything, and with [[]] when the file
    does not load. *)

val is_file_owned : string -> bool
(** Whether [name] was declared file-owned. *)

val reset_for_tests : unit -> unit
(** Test-only: reset the entire store and file-owned declaration to empty. *)

(** The layer that would supply a setting: the process environment, the
    boot-time value the runtime file applied, or neither. *)
type source =
  | Env
  | Boot_override
  | Default

val source : string -> source
(** The layer that would supply [name]. A variable that holds the value this
    process wrote with {!put_process_env} is not counted as the environment's.
    When that value is the boot value, the layer is [Boot_override]: the
    runtime file's value is the one in effect. Otherwise it is [Default],
    since readers take that derived value before any boot value, which waits
    for a restart. *)

val put_process_env : string -> string -> unit
(** [put_process_env name value] writes [value] into the variable [name] of
    this process, as [Unix.putenv] does, and records that the process wrote it.
    For a value the process derives itself, such as the address the listener
    bound, so {!source} does not report it as the shell's. *)

val written_by_this_process : string -> string -> bool
(** [written_by_this_process name value]: [value] is what this process last
    wrote into [name] with {!put_process_env}. *)
