(** Removal of the checkpoint objects no root head reaches.

    A session's objects under [<session>/objects/] are kept when a root head
    names them, directly or through the segments behind its last one. The
    roots are the session's canonical head, its history archive heads, its
    retained heads under [accepted-checkpoints/] and the Gate preparation heads
    the keepers' operation stores hold for that trace. A head of an earlier
    [checkpoint_version] is not a root: no load reads it again. The bundles
    that turn-log lines a Memory writer has yet to read point at are kept too
    ({!Keeper_unread_turn_bundles}), so a purge before the writer reads them
    does not take their content away.

    The server holding the BasePath writer lease runs {!run} before the
    scheduler starts. {!run_periodic} also runs while keepers write. Both
    sample checkpoint roots before reading the unread lines to cover a
    bundle across publication of a reset and replacement of the head.

    Every root is read before anything is removed. A root that cannot be read
    or decoded, an [accepted-checkpoints] entry that is not a directory, a head
    of a later version, a segment that cannot be followed, a turn log or one
    of its unread lines that cannot be read,
    or an operation store {!Keeper_retained_checkpoint_sweep.owner_records}
    cannot read stops the pass with nothing removed, because what that head or
    store names is unknown. Only entries named [objects/<aa>/<sha256>] for a
    digest beginning with [<aa>] are removed; nothing else there is touched. *)

type report =
  { sessions : int  (** session directories with an [objects/] directory *)
  ; roots : int  (** current-version heads read in those sessions *)
  ; kept : int
  ; removed : int
  ; removed_bytes : int
  ; failures : string list  (** objects that could not be removed, with the cause *)
  }

type error =
  | Owner_stores_unreadable of Keeper_retained_checkpoint_sweep.error
  | Listing_failed of
      { path : string
      ; detail : string
      }
  | Root_unreadable of
      { path : string
      ; detail : string
      }
  | Root_unusable of
      { root : string
      ; detail : string
      }
      (** Not a head this binary decodes, or one a later binary wrote. *)
  | Segment_unreachable of
      { root : string
      ; segment : string
      ; detail : string
      }
  | Unread_lines_unreadable of Keeper_unread_turn_bundles.error

val error_to_string : error -> string

(** [run ~runtime_root ~memory_dir] removes the objects under
    [<runtime_root>/traces/<session>/objects] that no root reaches. The
    session root is resolved as the store resolves it, so it may be a link;
    below it only entries that are directories themselves are read, and
    nothing else there is touched. The turn logs are read under
    [<runtime_root>/keepers] and the Memory writers' commit logs under
    [memory_dir]. *)
val run : runtime_root:string -> memory_dir:string -> (report, error) result

(** Periodic runtime-safe orphaned checkpoint object sweep executed off-domain
    via {!Domain_pool_ref.submit_io_or_inline}.

    Unlike boot-only {!run}, this pass is safe while Keepers are running:
    - Sessions with an active in-flight checkpoint save
      ({!Keeper_checkpoint_save_in_flight.session_has_save}) are
      skipped untouched.
    - Unreached object files are only removed when their filesystem mtime
      predates the start of the sweep by at least [min_age_seconds], so newly
      staged objects awaiting a canonical head rename are never unlinked. *)
val run_periodic
  :  min_age_seconds:float
  -> runtime_root:string
  -> memory_dir:string
  -> (report, error) result

module For_testing : sig
  (** Run the production pass with a concurrent operation immediately
      before checkpoint roots are sampled. *)
  val run_periodic_with_before_sessions
    :  before_sessions:(unit -> unit)
    -> min_age_seconds:float
    -> runtime_root:string
    -> memory_dir:string
    -> (report, error) result
end
