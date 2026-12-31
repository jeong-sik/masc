(** The workspace a command runs against, chosen once at its entry point.

    Order:
    [--base-path] > a current directory holding [.masc/config] > the recorded
    default when it still holds [.masc/config].

    A named value ([Flag]) is not required to be a workspace yet: [init],
    [setup] and [start] create one. When its folder is not there either, the
    answer is {!Not_created}. Inferred values
    ([Current_directory], [Recorded]) are used only when [.masc/config] is a
    directory, because [<home>/.masc] also exists as a user skill location. The
    current directory is not searched upward. *)

type source =
  | Flag
  | Current_directory
  | Recorded of { record : string }

type t = private
  { root : string
        (** Absolute, and the same for every way to name one directory: its
            realpath, without the [/System/Volumes/Data] that macOS can put
            before it, and never ending in [.masc]. A named root that does not
            exist yet has the path it will get when it is made. *)
  ; requested : string  (** What the flag, cwd or record said. *)
  ; source : source
  }

type recorded =
  | No_record
  | Record of { record : string; path : string }

(** Everything [resolve] reads. [observe] fills it from the process; a test
    builds one directly. *)
type observation =
  { flag : string option
  ; cwd : string option
  ; recorded : recorded
  ; is_folder : string -> bool
  ; is_workspace : string -> bool
  ; realpath : string -> string option
  }

type error =
  | No_workspace of
      { cwd : string option
      ; stale_record : (string * string) option
            (** [(record file, path it names)] when a record exists but its path
                is relative or holds no [.masc/config]. *)
      }
  | Unanchored of { source : source; requested : string }
      (** A relative flag while the current directory cannot be read, so no
          absolute root exists to name. *)
  | Not_created of t
      (** No folder is at the root. A command that makes a workspace goes on
          with it. Any other command refuses: an answer about an empty
          workspace, or a new one, is not what a mistyped name asked for. *)

val resolve : observation -> (t, error) result
(** Pure. A blank flag counts as absent. The root of an [Ok] is a folder that
    is there. *)

val observe : flag:string option -> unit -> observation
(** Reads the process cwd and the default-base-path record. A test executable
    does not read the operator's record
    ({!Env_config_core.persisted_default_base_path}). *)

val resolve_current : flag:string option -> (t, error) result
(** [resolve (observe ~flag ())]. *)

type choice =
  | Named_by_operator  (** By [--base-path] or as the recorded default. *)
  | Current_directory_only
      (** Only the current directory led to it: a folder that holds
          [.masc/config], or no workspace at all. *)

val choice_of : t -> choice
(** Who chose this workspace. The recorded default is the operator's choice
    also when the command runs inside it. *)

val unchosen_message : t -> string
(** What a command that calls the accounts of a workspace says of one that only
    the current directory led to: how to select it. *)

val adopt : t -> unit
(** The entry point's choice: the process works in [root] from now on
    ({!Adopted_workspace.adopt}), and {!adopted_source} reports [source]. *)

val adopted_source : unit -> source option
(** How the workspace given to {!adopt} was found, or [None] before an entry
    point adopted one. *)

val source_label : source -> string
(** Observational label for the health and startup diagnostics. *)

val without_data_volume : string -> string
(** macOS shows a folder of its data volume under two names, [/Users/x] and
    [/System/Volumes/Data/Users/x], and [Unix.realpath] answers either one as it
    was asked. This gives the shorter name of a realpath that has both, and any
    other path as it is. *)

val data_volume_name : string -> string option
(** The longer name of a folder that has both, given by the shorter one. A file
    outside the folder that is named after its path can still carry it. *)

val error_message : error -> string
