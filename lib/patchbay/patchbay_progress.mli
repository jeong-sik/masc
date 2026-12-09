(** What each Keeper has newly left behind, as one digest per Keeper
    ([RFC-patchbay-stages-first-class-modules-across-bays] §7.5).

    The digest brakes an empty loop. It does not judge whether the work was
    good. A Keeper's digest changes only when the Keeper leaves content it has
    not left before:
    [progress K := sha256 (progress K, kind, ref id, content digest)].

    The content last counted is kept for each [(Keeper, kind, ref id)], so
    the same Task move read again is not counted twice
    ({!Patchbay_wake_laws.progress_of}). A Board post is always counted and
    never kept: its id is new every time. A Task keeps one entry for each
    Keeper that moved it, and they all go when the Task ends
    ({!forget_task}). In the state file the kind is a tag in each kept row, so
    a kind added later needs no new state version. *)

(** What a Keeper left. *)
type kind =
  | Task
      (** A Task the Keeper submitted for verification or finished. The
          content is the move's [Task_ref.revision_digest], which is the
          move's event id: every submission and every finish counts, and
          only the same move read again does not. *)
  | Board_post
      (** A Board post the Keeper wrote. The content is the sha256 of the post
          row. The ref id is the post id. *)
  | Measurement
      (** A Goal measurement the Keeper recorded. The ref id is the Goal id
          and the content the digest of the observed value and the evidence.
          The last content per Goal is kept, so the same measurement recorded
          again does not count. *)

type t

val empty : t

val digest_parts : string list -> string
(** sha256 hex of [parts], each prefixed by its length, so no two part lists
    hash the same input. *)

val empty_digest : string
(** The progress of a Keeper that never counted progress, and of an envelope
    that names no Keeper. *)

val keeper_digest : t -> keeper_name:string -> string
(** The Keeper's progress digest, or {!empty_digest} when the Keeper never
    counted progress. *)

val group_digest : t -> members:string list -> string
(** The members' progress digests in Keeper name order, as one digest. *)

val record :
  t ->
  keeper_name:string ->
  kind:kind ->
  ref_id:string ->
  content_digest:string ->
  (t * Patchbay_wake_laws.progress_step, string) result
(** Count [content_digest] for [(keeper_name, kind, ref_id)] when
    {!Patchbay_wake_laws.progress_of} says so. [Skip_progress] returns [t]
    unchanged. A blank name, ref id or digest is an [Error]. *)

val forget_task : t -> task_id:string -> t
val forget_keeper : t -> keeper_name:string -> t
(** Drop [keeper_name]'s digest and every content kept for it: a Keeper made
    again under the same name starts with no progress. *)

(** Drop the Task content kept for [task_id], for every Keeper. The Keepers'
    digests stay as they are. *)

val to_yojson : t -> Yojson.Safe.t

val of_yojson : Yojson.Safe.t -> (t, string) result
(** Refuses unknown fields, duplicate keys, a digest that is not sha256 hex,
    an unknown kind, a kept content of a kind that is never kept (a Board
    post), and a kept content whose Keeper has no digest. *)
