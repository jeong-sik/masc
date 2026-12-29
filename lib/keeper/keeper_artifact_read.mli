(** Explicit, bounded model read for content-addressed Tool results.

    A sha256 is the content identifier used by the HTTP endpoint. The handler
    introduces no second ownership or run-scope Gate; HTTP authorization
    remains the server boundary. It returns one typed JSON page and never
    restores the full artifact into model history. *)

val default_max_bytes : int
(** How many source bytes one page carries when the caller does not ask. The
    returned slice may be smaller when JSON escaping or base64 expansion would
    exceed the budget.

    The declaration supplies this value. The runtime independently enforces
    {!maximum_max_bytes}, including when the field is omitted. *)

val maximum_max_bytes : int
(** The largest page a caller may ask for: {!Common.max_tool_result_wire_bytes},
    the narrower of the two lane ceilings.

    A page returned above it would be spilled to a file the Keeper cannot open,
    which is the failure this bound exists to prevent. It does not follow the
    executing lane the way a tool result does — the schema is advertised before
    the turn resolves a runtime, so a bound that varied could not be declared. *)
val minimum_max_bytes : int
val minimum_offset : int

type request =
  { sha256 : Agent_core_sha256.t
  ; offset : int
  ; max_bytes : int
  }

(** Why an integer-typed request field could not be read. [Yojson.Safe]
    represents an integer literal that exceeds the native [int] range as
    [`Intlit]; that case is rejected under its own name instead of being
    swept into a wildcard. *)
type invalid_integer_field =
  | Not_an_integer of { kind : string }
  | Literal_out_of_int_range of { literal : string }
  | Literal_not_a_json_integer of { literal : string }
  | Below_minimum of
      { value : int
      ; minimum : int
      }
  | Above_maximum of
      { value : int
      ; maximum : int
      }

(** Which request field was rejected, and why. A caller whose [sha256] was
    correct is never told to fix [sha256]. *)
type invalid_request =
  | Not_an_object of { kind : string }
  | Sha256_missing
  | Sha256_not_a_string of { kind : string }
  | Sha256_malformed of Agent_core_sha256.hex_error
  | Offset_invalid of invalid_integer_field
  | Max_bytes_invalid of invalid_integer_field
  | Contains_not_a_string of { kind : string }
  | Contains_empty
  | Contains_too_long of
      { bytes : int
      ; maximum : int
      }
  | Ignore_case_not_a_boolean of { kind : string }
  | Max_matches_invalid of invalid_integer_field
  | Search_field_without_contains of { field : string }
      (** [ignore_case] or [max_matches] without [contains]. *)
  | Filter_not_a_string of { kind : string }
  | Filter_empty
  | Filter_too_long of
      { bytes : int
      ; maximum : int
      }
  | Field_with_filter of { field : string }
      (** A page or search field beside [filter], which reads it all. *)

val invalid_request_to_string : invalid_request -> string
(** Renders one rejection into the [message] field of the
    [{"ok":false,"error":"invalid_artifact_read","message":…}] envelope. *)

type page_encoding =
  | Utf_8
  | Base64

type page =
  { sha256 : Agent_core_sha256.t
  ; offset : int
  ; next_offset : int
  ; total_bytes : int
  ; eof : bool
  ; encoding : page_encoding
  ; content : string
  }

val page_to_json : page -> Yojson.Safe.t

(** A request that carries [contains]: where does this text occur in the
    artifact. Answered by {!Keeper_artifact_search}; the response has the page
    fields, with [content] holding one ["<byte offset>\t<line>"] per hit, plus
    [match_count] and, when some lines were too long to search,
    [skipped_lines]. [next_offset] is where to continue and [eof] says whether
    the scan reached the end. *)
type search =
  { sha256 : Agent_core_sha256.t
  ; offset : int
  ; needle : string
  ; ignore_case : bool
  ; max_matches : int
  ; max_bytes : int  (** The most bytes [content] may hold. *)
  }

type filter =
  { sha256 : Agent_core_sha256.t
  ; program : string
  }

type operation =
  | Read_page of request
  | Search_text of search
  | Filter_whole of filter

val page :
  ?envelope:(Yojson.Safe.t -> Yojson.Safe.t) -> request -> string ->
  (page, string) result
(** Page an already-read body under the existing wire budget, including the
    caller's enclosing JSON metadata. A non-EOF page must consume at least
    one source byte. Bounds are validated for direct callers too. *)

(** Why one stored artifact page could not be produced. *)
type stored_page_error =
  | Absent  (** A well-formed sha256 that no store holds. *)
  | Unreadable of Tool_blob_store.fetch_error
  | Page_not_representable of string
      (** The slice does not fit the page budget; the message says why. *)

val read_stored_page :
  ?envelope:(Yojson.Safe.t -> Yojson.Safe.t) ->
  base_path:string ->
  request ->
  (page, stored_page_error) result
(** One bounded page of a stored artifact, read by range so the artifact is
    never materialised whole. {!handle} answers a model with it, and the
    dashboard's original-result route answers an operator with the same page.
    The caller owns the right to read [request.sha256] and the page bounds:
    this function checks content integrity, not who may ask. *)

val handle :
  base_path:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** Total request boundary for every caller, including direct in-process uses
    that do not traverse [Tool_input_validation]. The dispatch pre-hook rejects
    the same declared bounds earlier, but never replaces this parser's ownership
    of the handler input contract. *)

val handle_with_page :
  base_path:string -> args:Yojson.Safe.t -> Keeper_tool_execution.t * page option
(** The same handler plus its successful page observation. None means no page
    was produced. A produced page is not evidence of provider delivery or
    semantic understanding; callers must keep those observations separate. *)

val handle_held :
  held:(Agent_core_sha256.t -> string option) ->
  base_path:string ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** {!handle} for a caller that holds texts of its own, such as a review whose
    submission recorded them. [held sha256] is the text with that digest, and
    [None] sends the read to the store. A held text is paged, searched and
    filtered under the same limits as a stored one, and is not written to the
    store. The caller owns the digest: this function does not compute it. *)

module For_testing : sig
  val request_of_json : Yojson.Safe.t -> (request, invalid_request) result
  val operation_of_json : Yojson.Safe.t -> (operation, invalid_request) result
  val page : request -> string -> (page, string) result
  val page_to_json : page -> Yojson.Safe.t

  val search_page :
    search -> Keeper_artifact_search.outcome -> (Yojson.Safe.t, string) result
  (** The search response for a scan outcome, with hits dropped from the end
      until its [content] fits [max_bytes] and the whole fits the wire
      ceiling. A first hit that does not fit alone has its text cut. *)
end
