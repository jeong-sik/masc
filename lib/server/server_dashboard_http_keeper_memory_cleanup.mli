(** Admin-only exact cleanup boundaries for Keeper-owned derived state.

    [POST /api/v1/keepers/:name/memory/retractions] accepts exactly [plan_id]
    and non-empty [retractions: [{memory_id, reason}]]. Each retraction is one
    direct write to the Keeper's Memory writer by the operator who asked, on
    the trace [plan_id], in the order of the request (RFC
    librarian-call-only-proposes §8.5). The answer lists what each one did:
    [retracted], with the facts that left Memory, or [not_current].
    For an ordinary target only, [retracted] and [corrected] include
    [working_state_retained] from the commit. A personal retraction
    discloses nothing about the Keeper's ordinary working summary.

    The first retraction without a confirmed current snapshot ends the
    request. [append_unconfirmed] requires checking the journal after
    recovery. [snapshot_pending] names a durable commit that must not
    be repeated. The
    answer is then [ok=false] with [code=memory_unwritable], the reason in
    [unwritable], the id it stopped at, and the retractions answered before
    it, which are committed. Sending the request again answers those as
    [not_current]. The Keeper has a writer while it is in the Keeper
    registry, so a Keeper that is not running answers
    [keeper_not_registered].

    [POST /api/v1/keepers/:name/memory/corrections] accepts exactly [plan_id],
    [memory_id] and [claim], and replaces one ordinary memory with the text a
    person gives. It is one direct write by the operator who asked, on the
    trace [plan_id]. The old fact leaves as superseded by the new one in the
    same commit, so the log keeps both texts. The category stays, and so does
    the basis of an observed fact. A derived fact becomes observed, because a
    person states it now. While something it was derived from is not public, it
    keeps its derivation. A success names the old and the new id, with the
    facts that left Memory, and says [corrected]. Sending the request again
    writes nothing and says [already_corrected]. A memory that is no longer
    current answers 409 with [code=memory_fact_not_current]. A claim that is
    the text of a memory resting on this one answers 409 with
    [code=memory_claim_rests_on_fact], because Memory would lose both. The text
    the memory already has and a personal id answer 400. A snapshot that cannot
    be read answers 503 with [code=snapshot_unreadable]. A write Memory did not
    take answers [memory_unwritable] as a retraction does, with the id in
    [memory_id].

    [POST /api/v1/keepers/:name/working-context/source-retractions] accepts
    exactly [plan_id], [expected_generation], [expected_revision],
    [expected_snapshot_sha256], and non-empty [source_references]. Success
    returns the new generation, revision, and snapshot SHA-256. *)

type target =
  | Current_memory of string
  | Memory_correction of string
  | Working_context of string

val permission : Masc_domain.permission
val route : string -> target option

type retraction =
  { memory_id : string
  ; reason : string
  }

type current_memory_request =
  { plan_id : string
  ; retractions : retraction list
  }

type correction_request =
  { plan_id : string
  ; memory_id : string  (** The ordinary memory to correct. *)
  ; claim : string  (** The whole corrected text. It may hold several lines. *)
  }

type working_context_request =
  { plan_id : string
  ; expected_version : Keeper_librarian_context.version
  ; expected_snapshot_sha256 : string
  ; source_references : string list
  }

val parse_current_memory_request :
  string -> (current_memory_request, string) result

val parse_correction_request :
  string -> (correction_request, string) result
(** A personal id is an [Error]: a correction reaches ordinary memories only. *)

val parse_working_context_request :
  string -> (working_context_request, string) result

type retractions_outcome =
  { answered : (retraction * Keeper_memory_writer_answer.retracted) list
  (** In the order of the request. *)
  ; stopped : (retraction * Keeper_memory_writer_answer.unwritable) option
  (** The first failure and its evidence. Later requests were not sent. *)
  }

(** What {!handle_post} does with a parsed Memory request. [actor] is the
    operator's name on every line it commits. *)
val retract_through_writer
  :  base_path:string
  -> keeper:string
  -> actor:string
  -> current_memory_request
  -> retractions_outcome

type correction_outcome =
  | Corrected of Librarian_log.commit
  | Already_corrected
  (** Nothing was written: the claim is current and the memory it corrects is
      not. *)
  | Not_current
  (** Nothing was written: neither the memory nor the claim is current. *)
  | Same_text  (** The claim is the text the memory already has. *)
  | Claim_rests_on_fact
  (** The claim is a current memory derived from the one it would replace, so
      Memory would lose both. Nothing was written. *)
  | Not_written of Keeper_memory_writer_answer.unwritable
  | Unreadable of string
  (** The snapshot could not be read, which is not an empty Memory. Nothing
      was written. *)

(** What {!handle_post} does with a parsed correction. [actor] is the
    operator's name on the line it commits. *)
val correct_through_writer
  :  base_path:string
  -> keeper:string
  -> actor:string
  -> correction_request
  -> correction_outcome

val handle_post :
  Mcp_server.server_state ->
  actor:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  target ->
  string ->
  unit
