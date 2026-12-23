(** What a patch walk with [memory = "digest"] is given of its host's memory
    (RFC a-patch-cable-runs-a-named-keeper-walk §3.6, §3.8).

    The host's current ordinary facts, read once when the walk is taken and
    never written back: no digest cache, no [memory_id], no pointer to a
    memory tool the walk does not have. A fact observed in the host's
    personal connector messages is not an ordinary fact
    ({!Keeper_memory_os_types.is_ordinary}) and is never part of it. Each
    fact is its claim alone. Facts that do not fit in
    {!Keeper_memory_digest.max_rendered_bytes} are counted, not
    shown. *)

type t = private
  { text : string
      (** The block's lines. Claims are XML-escaped, so the block cannot
          close the [<keeper_memory>] tag it is put in. The bound is measured
          before escaping. *)
  ; rev : string
      (** The sha256 of [text]. The walk's receipt keeps it as the memory
          the walk was taken with ({!Patch_walk_key.policy}). *)
  }

val render : facts:Keeper_memory_os_types.fact list -> t
(** The block for these facts, in the order a digest lists them. The same
    facts under the same wording of the [patch_walk_memory] prompt sections and
    the same [memory_os.digest_max_bytes] give the same block and [rev]; [rev]
    is of the text the model is given, so a change of that wording or that
    value changes it as a change of the facts does. *)

val read : config:Workspace.config -> keeper:string -> (t, string) result
(** The block for the current snapshot of [keeper]'s ordinary memory, read
    from the folder this workspace's memory writers commit to
    ({!Keeper_memory_writers.binding}), as a normal turn's digest is. A
    Keeper without a snapshot remembers nothing. [Error] when the snapshot
    cannot be read or decoded. *)
