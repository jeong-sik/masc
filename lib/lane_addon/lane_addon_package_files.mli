(** Short-lived observations of the files composing a Lane package or declaration. *)
type t

val directory : string -> t
(** Record the containing directory before reading a set of related files.
    A whole-directory replacement need not alter any member file. *)

val resolve : string -> string option * t
(** Observe a path's target without reading the target file. Failed
    resolution due to a missing or non-directory component is an input
    too. Other filesystem errors propagate. *)

val list_directory : ?suffix:string -> string -> ((t list * string list) option, string) result
(** List sorted names through the observed directory handle. Recheck
    membership on every use, even on filesystems that give different
    entries indistinguishable directory timestamps. [Ok None] means
    the entry is absent. A broken link is an unavailable directory. *)

val read : ?resolved:string -> string -> t * string
(** Read and version the same regular-file descriptor. When a caller already
    resolved the name for package-relative lookup, track that resolution too.
    A missing file raises [Unix.Unix_error]. An interrupted read raises
    [End_of_file]. Non-regular inputs raise [Unix.Unix_error]. *)

val non_regular : string -> t
(** Confirm a non-regular entry at a resolved path after a refused file
    read. If it is now a regular file, raise [End_of_file] for a new read. *)

val alias : path:string -> resolved:string -> t
(** Bind a workspace-checked path spelling to its approved physical file.
    Do not reopen the original name for contents. *)

type tree_error = Missing | Differs of string | Unreadable of string

val verify_tree :
  path:string -> (string * string) list -> (t list, tree_error * t list) result
(** Read a carried tree through one open directory. A rejected tree also
    carries the observations establishing what was missing or different. *)

val current : t list -> bool
(** Confirm all names and versions, including the parent identities and
    links shared by the opened files. Check both before returning the
    result of a complete read and before reusing it. *)

val referenced_directories : manifests:string list -> bindings:string list -> Unix.stats -> bool
(** Protect every directory traversed by a reference, including link targets
    and their physical parents. The predicate rechecks its observations when
    used. Any change then prevents removal. Initial lookup can raise
    [Unix.Unix_error] or [End_of_file] if a reference cannot be established. *)

val with_root : string -> (current:(unit -> bool) -> 'a) -> 'a
(** Hold a physical installation root across writes. [current] checks
    the directory identity, independently of changes to its contents.
    Opening an unreadable root raises [Unix.Unix_error]. *)

val retire : packages:string -> name:string -> eligible:(Unix.stats -> bool) -> bool
(** Under the install writer, examine one owned release without following
    links. Check [eligible] before and after moving the observed directory
    to a private sibling. Revalidate all descendants before removing them.
    Restore a refused capture only if its identity still matches and
    the old name is free. A partial removal stays in the private area.
    Return true only on confirmed retirement. *)

(** Decoded values are retained while their owner (a source, workspace or
    package root) lives. A hit still requires the exact deployment scope and
    a fresh check of all the inputs, outside the table's mutex. *)
module Cache : sig
  type 'a cache
  val create : unit -> 'a cache
  val find : 'a cache -> string -> ?scope:string list -> unit -> (t list * 'a) option
  (** [find] returns evidence that can be combined with more inputs.
      A parent whose version has changed forces a fresh read, since a
      new input could use a link in that directory. *)

  val find_value : 'a cache -> string -> ?scope:string list -> unit -> 'a option
  (** A completed snapshot needs only the checks for its own inputs.
      Its directory observations cannot be reused for another read. *)

  val remember : 'a cache -> string -> ?scope:string list -> inputs:t list -> 'a -> unit
end
