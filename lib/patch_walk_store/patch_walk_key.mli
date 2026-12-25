(** The key of one walk receipt, the ids derived from it, and the run policy
    fixed when the walk is claimed (RFC §3.5).

    A key is [(patch_id, walk_id, event_id)]. No cable is in it: several
    cables that plug the same event into the same walk share one receipt. *)

type t = private
  { patch_id : Patchbay_first_class.slug
  ; walk_id : Patchbay_first_class.slug
  ; event_id : string
  }

(** Refuses an [event_id] that is empty or only whitespace. *)
val make :
  patch_id:Patchbay_first_class.slug ->
  walk_id:Patchbay_first_class.slug ->
  event_id:string ->
  (t, string) result

(** {!make} after {!Patchbay_first_class.validate_slug} on both ids. *)
val of_strings :
  patch_id:string -> walk_id:string -> event_id:string -> (t, string) result

val equal : t -> t -> bool

(** The SHA-256 of the length-prefixed [[patch_id; walk_id; event_id]]. Each
    part is written after its byte length, so two different keys never frame
    to the same bytes. Receipt and answer file names are its hex. *)
val digest : t -> Agent_core_sha256.t

(** ["patch-walk:"] and the hex of {!digest}. *)
val receipt_id : t -> string

(** The digest a {!receipt_id} was made from; [None] for any other string. *)
val digest_of_receipt_id : string -> Agent_core_sha256.t option

(** ["pb-walk-"] and the hex of {!digest}: the id of the event the walk's
    output jack publishes for this key. A resend after a restart publishes
    the same id, so a receiver that took the first send finds it again. It
    never equals the key's own [event_id] unless that id was made from this
    key. *)
val output_event_id : t -> string

(** The SHA-256 hex of the fields, each after its length, so no two lists of
    fields share one. It is a revision, which is kept as text. *)
val digest_fields : string list -> string

(** The digests of the names of the form [<digest>.json], in the given order.
    Staging files of the atomic writer start with a dot and are left out,
    with every other name. *)
val digests_of_json_names : string list -> Agent_core_sha256.t list

(** The run policy a claim fixes: the hash of the walk declaration, the
    lookup tools the walk runs with, and the revision of the memory block
    the walk is given ([Keeper_patch_walk_memory.t.rev]). A walk that keeps
    no memory has [memory_rev = None]. [review] is the same three of the
    walk that reviews this one's answers (RFC §3.7), fixed with the claim
    too: a reviewer that is declared otherwise, or remembers otherwise, by
    the time the walk would run again is not the reviewer the walk was
    taken with. A walk that names no reviewer has [review = None], and a
    reviewer's own policy never has one. *)
type policy = private
  { decl_hash : string
  ; tools : Patch_walk_laws.walk_tool list
  ; memory_rev : string option
  ; review : policy option
  }

(** Stores [Patch_walk_laws.run_tools tools]: the declared tools in the
    laws' fixed order, each once. Refuses a blank [decl_hash], a blank
    [memory_rev], and a [review] that has a [review] of its own. *)
val make_policy :
  decl_hash:string ->
  tools:Patch_walk_laws.walk_tool list ->
  memory_rev:string option ->
  review:policy option ->
  (policy, string) result

val equal_policy : policy -> policy -> bool
(** [decl_hash], [tools] and [memory_rev] ([null] for a walk without
    memory), then [review] as the reviewer's policy. A walk without a
    reviewer has no [review] member. *)
val policy_to_yojson : policy -> Yojson.Safe.t

(** Strict, as the receipt reader is: a [review] member, when present, is a
    whole policy. *)
val policy_of_yojson : Yojson.Safe.t -> (policy, string) result

(** The three key fields as JSON object fields, in a fixed order. *)
val to_fields : t -> (string * Yojson.Safe.t) list

(** Reads the three key fields from an object's fields. *)
val of_fields :
  context:string -> (string * Yojson.Safe.t) list -> (t, string) result
