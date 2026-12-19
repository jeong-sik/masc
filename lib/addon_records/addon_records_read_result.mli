(** Read results, parsed where they are delivered.

    The host answers a read with one of the results below. A result is
    parsed before anything of it is kept, so a kept body parses again
    whenever it is read back, and nothing after the parse reads the host's
    fields. What the listing keeps of a result holds no record text and no
    file content; those are read again from disk for a model request. *)

type page = {
  sha256 : string;
  next_cursor : string option;
  complete : bool;
  commits : (string * string list) list;
      (** Of a repository page, each commit's id with the changed paths its
          grant covers, which name the files still to read; of any other
          page, empty. *)
}

(** What a read comes to. *)
type answer =
  | Page of page  (** a page of a grant's records *)
  | File of { sha256 : string }  (** a file read at a commit *)
  | Refused of { reason : string }  (** the host refused the read by rule *)

type retained = { source_id : string option; sha256 : string; size : int }
(** A result too large for the frame, which the host keeps to be read in
    pieces. *)

type piece = { offset : int; next_offset : int; eof : bool }
(** One piece of a retained result. *)

(** What one delivered result is. *)
type t = Answer of answer | Retained of retained | Piece of piece

val answer_sha256 : answer -> string option
(** The digest of a page or file; [None] for a refusal. *)

val parse :
  Addon_records_request.t ->
  Yojson.Safe.t ->
  Addon_records_grant.t list ->
  (t * Addon_records_material.t list, [> Addon_records_errors.invalid_result ]) result
(** A delivered result of one of the package's reads: what the listing
    keeps of it, and the records it holds that a model output may cite, in
    the order read. The request names the grant, which says what its
    records are. A page of records gives each post, comment, commit or wiki
    page; a pull request gives itself, each review whose body is not blank,
    then each review comment. A UTF-8 file gives itself; a base64 file
    gives nothing.

    Refused, before anything of it is kept, in this order: a result the
    log could not keep ({!Addon_records_json.writable}: a NaN or infinite
    float, text that is not UTF-8, an object anywhere in it that names a
    key twice); a request whose source the session does not grant; a
    result of another shape; a status the request cannot end as; a record
    of another kind than its grant reads; a record this package could not
    cite later; a piece that is not strict base64 or does not end at its
    [next_offset]. *)

val whole :
  Addon_records_request.t ->
  retained ->
  Yojson.Safe.t list ->
  Addon_records_grant.t list ->
  (answer * Addon_records_material.t list, [> Addon_records_errors.invalid_result ]) result
(** What a read that came back in pieces comes to: the delivered pieces
    put together in order, checked against the retained size and digest,
    decoded as UTF-8 JSON and parsed as the original read's own result.
    Refused: pieces that do not follow each other, a size or digest that
    does not match, bytes that are not JSON, and a whole that is itself a
    retained result or a piece. *)
