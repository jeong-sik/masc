(** Dashboard projection for verification requests.

    Writes the JSON of [GET /api/v1/verification/requests] from the typed page
    {!Verification_requests_page.read_page}. *)

val page_to_json : Verification_requests_page.page -> Yojson.Safe.t

val requests_json :
  base_path:string ->
  ?task_id:string ->
  ?limit:int ->
  ?offset:int ->
  ?view:Verification_requests_page.queue_view ->
  unit ->
  Yojson.Safe.t
(** Defaults to [All_requests] at [offset] 0, which is what callers predating
    the view parameter asked for. Carries [total], [offset], [returned] and
    [truncated] so a reader can page without deriving the boundary.
    Each row carries [required_artifacts_error] and [submitted_evidence_error].
    A null error means the corresponding list was read, including a known
    empty list. A string explains why that field could not be projected.

    [All_requests] walks the whole request store. [Awaiting_operator] opens
    only the request file each awaiting task names, so its [unreadable] lists
    the named files that could not be read and no other file in the store.
    An awaited id with no file is in [awaiting_unresolved]; one whose file
    cannot be read is in [unreadable].

    Paging is by offset into a newest-first list, so a submission that lands
    between two page reads shifts every later row down by one and the reader
    steps over exactly as many rows as arrived. Acceptable for someone
    pressing a key through history; not acceptable for a consumer that walks
    every page to build a record from it. Such a consumer needs a cursor, not
    this. *)
