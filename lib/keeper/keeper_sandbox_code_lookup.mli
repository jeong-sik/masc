(** A name searched for, and a file's definitions listed, in the sandbox
    that holds the Keeper's tree (RFC keeper-code-question-takes-a-name).

    [rg] finds where the text is and Universal Ctags tells which lines
    define something. Neither runs the project's code, reads the project's
    own configuration of the tool, or writes into the tree. Ctags keeps each
    file's result in a temporary file until it prints it.

    Each command resolves the path it was given in the sandbox, follows
    every link, and refuses a place outside the root, before it runs
    anything there. The paths and the name are positional arguments of
    [sh], never spliced into a script. *)

type refusal =
  | Path_missing
  | Not_a_file_or_directory
  | Enter_failed
  | Outside_root  (** A link on the way led out of the root. *)
  | Unresolved
  | Root_moved  (** The root no longer resolves to the directory it was configured as. *)
  | Is_a_directory  (** An outline was asked of a directory. *)
  | Rg_missing
  | Ctags_missing  (** No [ctags], or one that cannot write JSON. *)
  | Name_breaks_line
      (** An outline was asked of a file whose name, once links are followed,
          holds a line feed or a carriage return. Ctags would read the rest
          of the name as another file or as an option. *)
  | Confidential_path
      (** The resolved path below the root contains a confidential component
          ({!Workspace_confidential_path.component_is_confidential}). *)
  | Place_changed
      (** A follow-up read resolved to a different place than the initial
          search. *)

val exit_of_refusal : refusal -> int

(** How a program that started came to its end. *)
type ending =
  | Finished
  | Out_of_time
  | Ended_badly

val exit_of_ending : ending -> int

type kind =
  | File
  | Directory

(** Where the path led, below the root. *)
type place =
  { below_root : string list
  ; kind : kind
  }

(** Runs an [sh] argv in the sandbox: its exit code and whole stdout. *)
type run =
  timeout_sec:float ->
  string list ->
  (int * string, refusal Keeper_sandbox_tree_read.error) result

val run_in_sandbox :
  turn_sandbox_factory:Keeper_sandbox_factory.t option ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  run
(** The read lane {!Keeper_sandbox_read_backend} reads files with. *)

val shortest_run_sec : float
(** A command given less time than this has none to work in. *)

(** One line that holds the name. [file] is relative to the place, or the
    file's own name when the place is a file. *)
type hit =
  { file : string
  ; line : int
  }

type search =
  { place : place
  ; hits : hit list  (** Each line once, in the order [rg] gave them. *)
  ; cut : bool  (** The output reached {!search_max_bytes}. *)
  ; ending : ending
  }

val search_max_bytes : int

val search :
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  name:string ->
  (search, refusal Keeper_sandbox_tree_read.error) result
(** Whole words equal to [name], taken literally. Hidden and ignored files
    are not searched, as [Grep] does not search them. *)

val search_with :
  exclude_confidential:bool ->
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  name:string ->
  (search, refusal Keeper_sandbox_tree_read.error) result
(** Like {!search}; when [exclude_confidential] is [true], refuses any target
    whose resolved path contains a confidential component (splitting on both
    [/] and [\], matching {!Workspace_confidential_path}) before running [rg],
    excludes confidential globs inside [rg], and filters confidential rows
    BEFORE applying the byte budget so confidential files can never consume
    search budget or alter [cut]. *)

(** Ctags' TypeScript parser also tags imports as aliases. A pattern
    containing an assignment can guide which lines to read first. Both
    alias cases require a source line before reporting a definition. *)
type evidence =
  | Tagged
  | Alias_assignment
  | Alias_candidate

type tag =
  { name : string
  ; line : int
  ; evidence : evidence
  }

(** What Ctags made of one file it came to. *)
type tags =
  | Tags of tag list
  | Not_read  (** A language it does not know, or a file it could not open. *)

type tagged =
  { files : (string * tags) list  (** The files Ctags came to, in the order given. *)
  ; cut : bool  (** The output reached {!tags_max_bytes}. *)
  ; ending : ending
  }

val line_max_bytes : int
(** Long source lines can be cut at this byte count in a window. *)

val tags_max_bytes : int

val tags :
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  files:string list ->
  (tagged, refusal Keeper_sandbox_tree_read.error) result
(** The definitions in [files], which {!search} named for the same [path].
    A file name with a line feed or a carriage return is not handed to Ctags
    and is not among the files it came to. *)

val tags_with :
  exclude_confidential:bool ->
  expected_place:place option ->
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  files:string list ->
  (tagged, refusal Keeper_sandbox_tree_read.error) result
(** Like {!tags}, additionally refusing confidential targets/files when
    [exclude_confidential] is [true] and refusing with {!Place_changed} when
    [expected_place] is [Some p] and the resolved place no longer matches [p]. *)

(** Lines [first] to [last] of a file. *)
type window =
  { file : string
  ; first : int
  ; last : int
  }

val windows :
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  window list ->
  (string list list, refusal Keeper_sandbox_tree_read.error) result
(** Each window's lines, in the order asked. A file that is gone, or that is
    now reached through a link, has none. *)

val windows_with :
  exclude_confidential:bool ->
  expected_place:place option ->
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  window list ->
  (string list list, refusal Keeper_sandbox_tree_read.error) result
(** Like {!windows}, additionally refusing confidential targets/files when
    [exclude_confidential] is [true] and refusing with {!Place_changed} when
    [expected_place] is [Some p] and the resolved place no longer matches [p]. *)

type outline =
  { place : place
  ; tags : tags option
      (** [None]: Ctags ended before it finished the file, or its output
          reached {!tags_max_bytes}. *)
  ; ending : ending
  ; text : string  (** The file's first {!outline_max_bytes} bytes. *)
  }

val outline_max_bytes : int

val outline :
  run:run ->
  timeout_sec:float ->
  root:string ->
  path:string ->
  (outline, refusal Keeper_sandbox_tree_read.error) result

module For_testing : sig
  (** Run {!search_with} with a caller-supplied [max_bytes] budget so tests
      can exercise pre-budget confidential filtering and byte truncation
      against real [sh]/[rg]/[python3] commands. *)
  val search_with_max_bytes :
    max_bytes:int ->
    exclude_confidential:bool ->
    run:run ->
    timeout_sec:float ->
    root:string ->
    path:string ->
    name:string ->
    (search, refusal Keeper_sandbox_tree_read.error) result
end
