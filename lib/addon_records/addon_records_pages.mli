(** The kept reads of a package as its listing uses them: each request with
    what the listing keeps of its result ({!Addon_records_read_result.parse}).
    Only that stays in memory, so what the worker holds does not grow with
    what its sessions read. The worker verifies a body against its digest
    before deriving a summary. What a body parses to depends on the grant
    it is read under, so it is kept per grant. *)

type t

type error =
  [ Addon_records_errors.log_error | Addon_records_errors.invalid_result | Addon_records_errors.io_error ]

val create : Addon_records_blobs.t -> t

val recorded :
  ?kinds:Addon_records_request.Kind.t list ->
  t ->
  (string * string) list ->
  Addon_records_grant.t list ->
  (Addon_records_read.t list, [> error ]) result
(** Read [(request_id, digest)] references from a durable log. Derive each
    route from a verified body before trusting it for filtering. Recheck
    the selected cursor pages against their current bytes. An active
    session can keep a previously verified summary while material is read
    separately, newest first and only to the extent needed. *)

val summaries :
  ?kinds:Addon_records_request.Kind.t list ->
  t ->
  string list ->
  Addon_records_grant.t list ->
  (Addon_records_read.t list, [> error ]) result
(** A session's reads, in the order kept, each with what the listing keeps
    of its result. A piece belongs to the read in pieces it names; a piece
    of a read that was not read in pieces is a [`Log_error]. A kept read
    that no longer parses is a [`Log_error]: it parsed when it was
    delivered. A read whose pieces have all come is put together once and
    remembered under the marker and the ordered digests of its pieces.
    A whole that does not parse
    is an [`Invalid_result], refused with the delivery of its last piece.

    This entry point takes bare digests. Use [recorded] for a log which
    names each request. With [kinds], only the reads of those request kinds are made, and the
    pieces of them. The others are looked at for their request alone, read
    from the head of their body ({!Addon_records_blobs.peek_request}) and
    never parsed or kept, so finding where reading stopped does not open a
    session's file reads whole. *)

val material :
  t -> Addon_records_read.t -> Addon_records_grant.t list -> (Addon_records_material.t list, [> error ]) result
(** The records the read holds that a model output may cite, read again
    from disk. A refusal holds none, and neither does a read whose pieces
    have not all come. *)
