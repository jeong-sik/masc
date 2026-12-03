(** Frozen-per-memory-epoch Per-Keeper Memory Digest.

    Compiles a Keeper's current Memory OS snapshot into a deterministic,
    cache-stable Tier-1 digest block keyed by [(keeper_id, revision, sha256)].
    The same snapshot and projection format produce byte-identical text.
    Each rendered ordinary fact carries its exact [memory_id] for lookup or
    revision.

    Disk reads and writes of the epoch cache file
    ([<keeper_id>.memory-digest.json]) run off the main Eio domain via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type digest =
  { keeper_id : string
  ; revision : int
  ; digest_sha256 : string
  ; fact_count : int
  ; derived_count : int
  ; rendered : string
  ; emitted_memory_ids : string list
    (** Ordinary fact lines that fit, in render order. Excludes the overflow notice. *)
  }

val suffix : string
val default_max_rendered_bytes : int
(** Deterministic structural byte ceiling for inline Tier-1 digest rendering
    (8 KiB). Facts beyond this budget are summarized with a deterministic
    overflow pointer to [keeper_memory_search] so Tier-1 prompt injection stays
    bounded and stable within an epoch. *)

val path_for_keepers_dir : keepers_dir:string -> keeper_id:string -> string

(** Pure deterministic compilation of a Memory OS snapshot into a frozen-epoch
    digest bounded by {!default_max_rendered_bytes}. Derived facts are
    prioritized first, followed by canonical category and [memory_id] order. *)
val compile
  :  keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest

(** Like {!compile} with an explicit inline byte ceiling [max_bytes]. *)
val compile_bounded
  :  max_bytes:int
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest

(** Load the cached digest for [(keepers_dir, keeper_id)] if it matches
    the current projection format, revision and digest SHA; otherwise compile and atomically
    persist the new epoch digest off-domain via {!Domain_pool_ref}. *)
val load_or_compile
  :  keepers_dir:string
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest

(** The digest and the exact emitted rows from the supplied snapshot, including
    on cache hits. The cache records IDs, so the rows keep the versions from
    this read of the snapshot. *)
val load_or_compile_with_emitted_facts
  :  keepers_dir:string
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest * (string * Keeper_memory_os_types.fact) list

(** Convenience wrapper returning the frozen Tier-1 rendered digest string for
    injection into {!Keeper_memory_os_recall}. Never returns ["bodies omitted"]. *)
val render_for_snapshot
  :  keepers_dir:string
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> string

(** Read-only metadata inspection of [<keepers_dir>/<keeper_id>.memory-digest.json]
    off-domain via {!Domain_pool_ref.submit_io_or_inline}. Never writes or
    compiles a missing file. *)
type cached_meta =
  { present : bool
  ; revision : int option
  ; digest_sha256 : string option
  ; bytes : int
  ; fact_count : int
  ; derived_count : int
  }

val read_cached_meta : keepers_dir:string -> keeper_id:string -> cached_meta
