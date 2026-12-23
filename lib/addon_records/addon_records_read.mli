(** One read request of a session with its result, and where reading goes
    next. Both answers below are decided by the functions extracted from
    [proofs/record_reading/RecordReadingLaws.v]. *)

type delivery =
  | Whole of { answer : Addon_records_read_result.answer; digest : string }
      (** the host gave the result in one body, kept under [digest] *)
  | In_pieces of {
      retained : Addon_records_read_result.retained;
      marker : string;  (** the kept body that said the result was too large for the frame *)
      pieces : (string * Addon_records_read_result.piece) list;
          (** the pieces delivered so far, in order, each with its kept body *)
      result : Addon_records_read_result.answer option;
          (** what the pieces put together once the last came; [None] while
              pieces are missing *)
    }

type t = { request : Addon_records_request.t; delivery : delivery }

val answer : t -> Addon_records_read_result.answer option
(** The result the host gave, or the one its pieces put together once the
    last came; [None] while pieces are missing. *)

val cursor_reads : Addon_records_request.Kind.t list
(** The request kinds {!last_cursor} looks at: record pages and their
    refusals. Pass it to [Pages.summaries ~kinds]. *)

val last_cursor :
  Addon_records_grant.t ->
  (bool * (unit -> (t list, 'e) result)) list ->
  (string option, 'e) result
(** Where the last earlier session that moves the cursor stopped reading
    this grant. Each earlier session comes oldest first, with whether it
    moves the cursor and a function that makes its reads. Material of a
    session that does not move it is read again.

    A cursor the host refused for this grant is skipped, so the next
    session starts from the cursor before it, or from none. A refusal
    counts against the sessions before it only: a later session that read
    up to the same cursor again left a cursor of its own.

    Reads are made from the last session back and not past the one that
    answers, so a long history is not parsed again to find a cursor near
    its end. The first error a function returns is returned. *)

val next_read :
  request_id:string ->
  Addon_records_grant.t list ->
  t list ->
  start:(Addon_records_grant.t -> (Addon_records_request.position, 'e) result) ->
  (Addon_records_request.t option, 'e) result
(** The session's next read request, or [None] when everything is read: the
    next piece of a result that came back too large, then each grant's next
    page, then each file a repository grant covers at a commit read and has
    not read yet. [start] says where a grant's first page begins; it is
    called only for a grant with no page read. *)
