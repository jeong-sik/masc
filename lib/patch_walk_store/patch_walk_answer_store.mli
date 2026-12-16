(** The walk answer store (RFC §3.5).

    A walk's answer body is written here before its receipt settles, and the
    receipt keeps only an {!answer_ref}. A file lives at
    [<masc_dir>/patchbay/walk-answers/<key-hex>/<digest>.json], where
    [<key-hex>] is {!Patch_walk_key.hex} and [<digest>] is the SHA-256 hex of
    the file's bytes. A file is never replaced: the same key, input, policy
    and body give the same bytes and the same file, so writing them again
    during a rerun changes nothing. This layer stores plain answers only; an
    answer that waits for a review comes with the review layer. *)

type answer_ref = private
  { key : Patch_walk_key.t
  ; digest : string
  }

(** Refuses a [digest] that is not 64 lowercase hex characters. *)
val answer_ref :
  key:Patch_walk_key.t -> digest:string -> (answer_ref, string) result

val equal_answer_ref : answer_ref -> answer_ref -> bool

type answer = private
  { answer_ref : answer_ref
  ; input_rev : string
  ; policy : Patch_walk_key.policy
  ; body : string
  }

(** [<masc_dir>/patchbay/walk-answers]. *)
val answers_dir : masc_dir:string -> string

(** The folder that holds the answers of the key whose hex is [key_hex]. *)
val key_dir : masc_dir:string -> key_hex:string -> string

(** Writes the answer and returns its ref. Refuses a blank [input_rev]. An
    existing file with the same bytes is the same answer; an existing file
    with other bytes is [Answer_conflict]. A write whose rename happened but
    whose folder sync failed returns the ref: the file is in place. *)
val write :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  input_rev:string ->
  policy:Patch_walk_key.policy ->
  body:string ->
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
    call picks the same one. *)
val find_complete :
  masc_dir:string ->
  key:Patch_walk_key.t ->
  input_rev:string ->
  policy:Patch_walk_key.policy ->
  (answer_ref option, Patch_walk_store_error.t) result
