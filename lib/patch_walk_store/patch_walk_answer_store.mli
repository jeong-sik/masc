(** The walk answer store (RFC §3.5).

    A walk's answer body is written here before its receipt settles, and the
    receipt keeps only an {!answer_ref}. A file lives at
    [<masc_dir>/patchbay/walk-answers/<key-hex>/<digest>.json], where
    [<key-hex>] is {!Patch_walk_key.hex} and [<digest>] is the SHA-256 hex of
    the file's bytes. A file is never replaced: the same key, input, policy,
    body and review give the same bytes and the same file, so writing them
    again during a rerun changes nothing. A draft that waits for its review
    is never stored: a walk that names a reviewer has a file here only once
    its answer passed (§3.7). *)

type answer_ref = private
  { key : Patch_walk_key.t
  ; digest : string
  }

(** Refuses a [digest] that is not 64 lowercase hex characters. *)
val answer_ref :
  key:Patch_walk_key.t -> digest:string -> (answer_ref, string) result

val equal_answer_ref : answer_ref -> answer_ref -> bool

(** Whether the answer went through a review. [Passed]: the walk names a
    reviewer, and the review of this body ended with exactly one verdict,
    [Pass]. It is stored in the file with the key (the event), the input
    revision, the policy (the walk and its reviewer as they were taken) and
    the body, so the pass is of that event and that text only. *)
type review =
  | Unreviewed
  | Passed

type answer = private
  { answer_ref : answer_ref
  ; input_rev : string
  ; policy : Patch_walk_key.policy
  ; body : string
  ; sources : string list
        (** The hosts whose text the run was given by its tools, each once.
            The event it started from can carry others' text too. *)
  ; review : review
        (** [Passed] exactly when [policy] has a reviewer. A file that says
            otherwise does not read. *)
  }

(** [<masc_dir>/patchbay/walk-answers]. *)
val answers_dir : masc_dir:string -> string

(** The folder that holds the answers of the key whose hex is [key_hex]. *)
val key_dir : masc_dir:string -> key_hex:string -> string

(** Writes the answer and returns its ref. Refuses a blank [input_rev], an
    [Unreviewed] answer under a [policy] with a reviewer, and a [Passed] one
    under a [policy] without. An existing file with the same bytes is the
    same answer; an existing file with other bytes is [Answer_conflict]. A
    write whose rename happened but whose folder sync failed returns the
    ref: the file is in place. The file of an [Unreviewed] answer has no
    [review] member; a [Passed] one has [review = "pass"]. An answer with
    no [sources] has no such member either. *)
val write :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  input_rev:string ->
  policy:Patch_walk_key.policy ->
  body:string ->
  sources:string list ->
  review:review ->
  (answer_ref, Patch_walk_store_error.t) result

(** Reads the file the ref names. The SHA-256 of its bytes must be the ref's
    digest before they are parsed, and the record must name the ref's key.
    A missing file is [Answer_missing], other bytes [Digest_mismatch]; no
    other file is tried. *)
val read :
  masc_dir:string ->
  answer_ref ->
  (answer, Patch_walk_store_error.t) result

(** The stored answer of [key] written for [input_rev] and [policy], if
    there is one. Every file under the key is read as {!read} reads it, so
    one that does not verify is an error and not a missing answer. Of
    several matching answers, the one whose digest sorts first, so every
    call picks the same one. An answer found for a [policy] with a reviewer
    is a [Passed] one: no other is stored for it. *)
val find_complete :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  input_rev:string ->
  policy:Patch_walk_key.policy ->
  (answer option, Patch_walk_store_error.t) result
