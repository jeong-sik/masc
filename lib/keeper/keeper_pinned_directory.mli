(** A directory that a prepared file call holds open: which directory it is, and
    what the call claims in it. {!Keeper_prepared_file} is made of these.

    A directory is known by its device and inode, and by those of every directory
    above it, so two names of one directory are one resource. *)

type path = Eio.Fs.dir_ty Eio.Path.t
type t

val capability : t -> path

val components : t -> string list
(** The names that lead to it from the root. *)

val split_leaf : string list -> (string list * string) option
(** The directories on the way and the last name. [None] when there is no name. *)

(** {1 Holding directories open} *)

val hold :
  sw:Eio.Switch.t ->
  (Eio.Switch.t -> ('a option, 'e) result) ->
  ('a option, 'e) result
(** [hold ~sw pin] gives [pin] a switch to open directories under. They stay open
    until [sw] ends when [pin] answers [Ok (Some _)]. After any other answer, or
    an exception, they are closed before [hold] returns. *)

val open_dir : sw:Eio.Switch.t -> path -> path

val open_below : sw:Eio.Switch.t -> path -> string list -> path
(** Opens the directories one by one and gives the last. *)

val open_nearest : sw:Eio.Switch.t -> path -> string list -> path * string list * string list
(** The deepest directory that exists on the way, the names that lead to it and
    the names that are still missing. *)

(** {1 Which directory it is} *)

val pin :
  fs:path -> components:string list -> path -> (t option, string) result
(** Notes which directory an open one is. [None] when it has no native path. *)

val still_there : fs:path -> root:path -> t -> (unit, string) result
(** Whether the names still lead to the open directory, and every directory above
    it is still the same one. *)

val is_within : ancestor:t -> t -> bool

(** {1 What a call claims in it} *)

val claim_entry :
  access:Agent_core.Tool_contract.Resource_scope.access ->
  t ->
  string ->
  (Agent_core.Tool_contract.Resource_scope.t, string) result
(** A name in the directory. A patch replaces one entry atomically, so this claim
    outlives the inode that an earlier patch replaced. *)

val claim_object :
  access:Agent_core.Tool_contract.Resource_scope.access ->
  t ->
  Eio.File.Stat.t ->
  (Agent_core.Tool_contract.Resource_scope.t, string) result
(** The file itself, by inode: hard links and other spellings of a name claim the
    same file. *)

val claim_creation :
  t -> (Agent_core.Tool_contract.Resource_scope.t, string) result
(** The directory, for a file that does not exist yet. It has no inode that could
    unify the spellings of its name, and case and Unicode folding are not
    guessed. *)
