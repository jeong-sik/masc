(** Workspace media lookup for references in persisted content. *)

type reference = Media_ref_scan.reference =
  | Attachment of Agent_core_sha256.t
  | Media_alias of Agent_core_sha256.t

val sha256 : reference -> Agent_core_sha256.t

val resolve_path : base_path:string -> reference -> (string option, string) result
(** Select the content path from the attachment metadata. Both reference forms
    name an {!Attachment_store} entry by its digest; [None] when it is absent.
    The content route applies read authorization when the path is requested. *)

val exists : base_path:string -> reference -> (bool, string) result
(** Whether {!resolve_path} selected a path. *)

val digests : reference list -> Agent_core_sha256.t list
(** The sorted, deduplicated digests of these references. *)

val check_references :
  base_path:string ->
  reference list ->
  Agent_core_sha256.t list * Agent_core_sha256.t list
(** Sorted digest inventories for all references and for confirmed misses.
    When two distinct references share a digest, either one missing is reported. *)

val known_missing :
  base_path:string -> Agent_core_sha256.t list -> Agent_core_sha256.t list
(** Known missing digests from a normalized inventory. Unreadable metadata
    leaves its presence unknown. *)
