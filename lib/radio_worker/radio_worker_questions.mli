(** The questions about presenters' scripts that the host carries to the patch,
    and the answers that it brings back. The host alone calls these tools; no
    Keeper is offered them. The package declares [host_request_pages], so one
    answer need not hold all the questions. *)

type tool = List_requests | Take_result
type preparation = Ready | Preparing | Retrying_write of string

val tool : string -> tool option

val size : Yojson.Safe.t -> int
val room : max_reply_bytes:int -> int
(** The bytes of a request and how many of them one answer can hold, for the
    desk of {!Radio_store.Script_question}. The host gets to see a request
    within this. *)

val answer :
  ?prepare:(unit -> (preparation, string) result) ->
  may_send:(Radio_store.Script_verdict.asked -> (bool, string) result) ->
  Radio_store.Database.t -> now:(unit -> float) -> max_reply_bytes:int -> tool -> Yojson.Safe.t ->
  Mcp_protocol.Mcp_types.tool_result
(** [List_requests]: the next page, in the order of the request ids.
    Only the first page of a valid listing calls [prepare]. [Preparing]
    asks the host for a later pass even when this page has no questions.
    [Retrying_write] keeps that request active while other questions can
    go out. When none can, the host sees the error and retains the previous
    request for another pass.

    Every listing checks [may_send] before disclosing a stored question.
    An unavailable permission withholds that question without rewriting it.
    A broken source must not prevent delivery or settlement of other
    questions. A question that fits no page ends as refused for its size,
    and its author is told.

    [Take_result]: accepted once the answer is on disk, also when the script went
    on without it. Not accepted when the station never asked. After an error the
    question stays open, and the host brings the answer again. *)
