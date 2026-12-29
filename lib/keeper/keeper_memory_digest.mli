(** Frozen-per-memory-epoch Per-Keeper Memory Digest.

    Compiles a Keeper's current Memory OS snapshot into a deterministic,
    cache-stable Tier-1 digest block keyed by [(keeper_id, revision, sha256)].
    The same snapshot, byte bound, projection format and line fragments produce
    byte-identical text. Each rendered ordinary fact carries its exact
    [memory_id] for lookup or revision.

    The header, the overflow pointer and the empty state are fragments under
    [config/prompts] (the [context.memory_os_recall] slots of [keeper.md]).
    One compilation reads each once; what it read enters [digest_sha256] with
    the snapshot, so two digests with the same key have the same bytes and a
    wording change gives a new [digest_sha256]. The header must carry the
    revision and the hash, and the overflow pointer its count: a fragment that
    cannot be read, does not render or leaves one of those out leaves the line
    {!Keeper_memory_os_render.render_resolved_fragment} describes, and the
    reason that line gives enters [digest_sha256] in place of the wording.

    Disk reads and writes of the epoch cache file
    ([<keeper_id>.memory-digest.json]) run off the main Eio domain via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type digest =
  { keeper_id : string
  ; revision : int
  ; digest_sha256 : string
  ; fact_count : int
  ; derived_count : int
  ; inline_memory_ids : string list
    (** Ordinary facts whose full row fit in the inline digest, in render order. *)
  ; rendered : string
  }

type inline =
  { inline_head : string
  ; inline_rows : (string * string) list
    (** One entry for each of [inline_memory_ids], in the same order: the id and
        the row's exact text, its leading newline included. *)
  ; inline_foot : string
  }
(** How [rendered] divides: [inline_head], the rows and [inline_foot], byte for
    byte. *)

val suffix : string

val max_rendered_bytes : unit -> int
(** Target bytes of the ordinary digest, [memory_os.digest_max_bytes]. See
    {!compile} for the minimum header and overflow space. Omitted facts are
    counted. The requesting surface supplies its own retrieval instructions.
    Changing this value changes [digest_sha256]. *)

val path_for_keepers_dir : keepers_dir:string -> keeper_id:string -> string

val in_digest_order :
  Keeper_memory_os_types.fact list -> (string * Keeper_memory_os_types.fact) list
(** The ordinary facts with their [memory_id], in the order a digest lists
    them: the one seen last first, and by [memory_id] among facts last seen at
    the same time. *)

val rows_that_fit
  :  max_bytes:int
  -> reserve:int
  -> header_bytes:int
  -> row_bytes:('row -> int)
  -> 'row list
  -> 'row list * int
(** The rows a block shows under its header, in their order, and how many it
    leaves out. A row takes a newline and its [row_bytes]. Unless all of them
    fit in [max_bytes], [reserve] bytes are kept for the line that counts the
    rows left out. A row that does not fit is passed over for the next one. *)

(** Deterministic compilation of a Memory OS snapshot into a frozen-epoch
    digest bounded by {!max_rendered_bytes}, in the order of
    {!in_digest_order}. A fact too long for the room that is left is passed
    over for the next one, so what a bound leaves out is what was seen longest
    ago and the claims that do not fit.
    The bound covers the header and a reserve for the overflow pointer: the
    pointer as rendered with its newline, or a fixed minimum when the pointer
    is shorter. A bound smaller than the header and that reserve is raised to
    them, and the digest is then the header and what the reserve holds: every
    fact row when all of them fit in it, the overflow pointer when not.
    A snapshot without ordinary facts renders the header, and the empty-state
    sentence under it when both fit the bound. *)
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

(** Derive the text and included fact IDs together from this snapshot, and
    atomically refresh the disk cache when it differs. The cache is read and
    written off-domain via {!Domain_pool_ref}. *)
val load_or_compile
  :  keepers_dir:string
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest

(** The digest and the rows behind [inline_memory_ids], in render order. The
    rows are the supplied facts, so they keep the versions of this read of the
    snapshot. *)
val load_or_compile_with_emitted_facts
  :  keepers_dir:string
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest * (string * Keeper_memory_os_types.fact) list

(** Like {!load_or_compile_with_emitted_facts}, with the division of the digest's
    text, but skips reading or updating
    the disk cache file when [should_cache ()] returns [false] (used to avoid
    writing a stale cache after a writer table replacement). *)
val load_or_compile_with_emitted_facts_if_current
  :  should_cache:(unit -> bool)
  -> keepers_dir:string
  -> keeper_id:string
  -> revision:int
  -> facts:Keeper_memory_os_types.fact list
  -> digest * inline * (string * Keeper_memory_os_types.fact) list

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
