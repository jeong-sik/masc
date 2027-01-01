(** Publication of an immutable station package and its operator-owned
    declaration and patch. A preview never writes to the workspace. *)

val installed_text : string -> (string option, string) result
(** [None] for an absent file. An unsafe or unreadable file is an error. *)

val recover : declaration:string -> patch:string -> dry_run:bool -> (unit, string) result
(** Before planning, take the configuration lock if a two-file change needs
    recovery. A preview reports the pending change without writing. *)

val require_settled : declaration:string -> (unit, string) result
(** Check again under the lock when finishing an unchanged upgrade. *)

val declared_manifest : declaration:string -> installed:string -> (string, string) result
(** Read [manifest_path] from the given declaration text, resolving a
    relative path from the declaration's own directory. *)

val active_manifest_path : string -> (string option, string) result
(** The manifest of the declaration at this path, or [None] if the
    declaration is absent. An error must prevent release cleanup. *)

val ensure_safe_subdir : parent:string -> name:string -> (string, string) result
(** Create or open one owner-controlled child directory without accepting
    a symbolic link. Return its path. *)

val with_publication_lock :
  config_dir:string -> dry_run:bool -> (unit -> ('a, string) result) -> ('a, string) result
(** Hold an exclusive flock on the configuration directory for the whole
    publication, including post-publication work. A preview runs unlocked. *)

val keep_clock_owner :
  declaration:string -> station_socket:string option -> embedded_clock:bool -> (unit, string) result
(** A separate clock must be kept explicitly. Reject moving its socket
    while the installed station still listens on the old one. *)

type layout = private { releases : string; public : string option }

val retention_record : declaration:string -> string * string
(** The name and canonical bytes of this declaration's ownership record.
    Include both in the package digest. Never add a record to a prior release. *)

val layout : workspace:string -> installation:string -> declaration:string -> layout
(** Only the workspace's default declaration owns the legacy public link.
    A different configuration has a separate store and retention policy. *)

val stage_publication :
  workspace:string -> installation:string -> releases:string -> declaration:string ->
  (unit, string) result
(** Prepare the managed releases directory without moving an existing
    public directory. Call in the preparation step of {!publish_pair}. *)

val retire_branch_staging : public:string -> (unit, string) result
(** After the new declaration is visible, atomically exchange a former
    package directory with a relative link to its archive. A failure here
    does not undo the publication. *)

type receipt = { publish_id : string; changed : bool }

val publish_pair :
  declaration:string -> patch:string -> old_declaration:string option -> old_patch:string option ->
  next_declaration:string -> next_patch:string option -> dry_run:bool -> publish:string option ->
  upgrade_from:string option -> review_routes:Yojson.Safe.t -> prepare:(unit -> (unit, string) result) ->
  (receipt, string) result
(** Bind the old and proposed pair and the presenter routes to a preview.
    [old_declaration] and [old_patch] are the exact inputs to the planner.
    [None] means absent for either file, [next_patch = None] preserves an
    absent patch, and [upgrade_from = None] denotes a manual publication.
    For a change to an existing installation [publish] must name this
    preview. Under {!with_publication_lock}, run [prepare] only after those
    checks, verify the pair again, then publish the declaration last. *)

module For_testing : sig
  val publish_pair :
    observe:([ `Prepared | `Patch | `Declaration ] -> unit) ->
    declaration:string -> patch:string -> old_declaration:string option -> old_patch:string option ->
    next_declaration:string -> next_patch:string option -> dry_run:bool -> publish:string option ->
    upgrade_from:string option -> review_routes:Yojson.Safe.t -> prepare:(unit -> (unit, string) result) ->
    (receipt, string) result
  (** Same publisher with a synchronous observer for process interruption tests. *)
end
