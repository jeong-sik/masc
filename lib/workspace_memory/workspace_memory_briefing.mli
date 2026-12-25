(** Durable shared semantic briefing, independent of the classification ledger.
    One serialized Curator owner prepares and accepts batches. Keepers only
    observe the last completely published summary. *)

type kind = Claim | Conflict
type source = { id : string; kind : kind; text : string }
type summary = { source_ids : string list; text : string }
type t
type observation = Missing | Current of summary | Stale of summary
type pass = { target : int; remaining : int }

val pass : t -> pass option

val empty : t
val equal : t -> t -> bool
val is_empty : t -> bool
val path : directory:string -> string
val load : directory:string -> (t, string) result
val save : directory:string -> t -> (unit, string) result
(** Missing file is [empty]; malformed state and I/O failures are errors.
    Reads and writes serialize under {!File_lock_eio.with_lock} when [directory]
    exists, and writes use strict atomic replacement. Eio cancellation
    propagates. *)
val update : directory:string -> (t -> (t, string) result) -> (t, string) result
(** Locked read-modify-write transition over [briefing.json]. *)
val to_json : t -> Yojson.Safe.t
val of_json : Yojson.Safe.t -> (t, string) result
(** Complete strict state codec, also used by original commit recovery. *)

val observe : sources:source list -> contract:string -> t -> observation
(** Freshness requires the current prompt/schema contract and exact set of
    (id, kind, text) identities, independent of source order. A changed contract
    or source makes the summary stale even before its refresh can start.
    No published summary means [Missing]. The empty source set is the exception:
    it is always [Current {source_ids = []; text = ""}], where empty text means
    there is no workspace evidence to summarize, not a failed model response.
    The caller resolves the effective template and passes [contract ~template]. *)

type batch
val input : batch -> Yojson.Safe.t
val rendered_prompt : batch -> string
val selected_count : batch -> int
val remaining_count : batch -> int

type key
(** One entry: its id and the digest of its id, kind and text. An entry
    whose text changed is another entry. *)

val equal_key : key -> key -> bool

val selected_keys : batch -> key list
(** The entries the batch selected, in the order the pass reads them. *)

val prepared_state : batch -> t
(** Save this state before calling the model to retain the fixed pass target.
    New additions wait for the next pass. On the next [prepare] a target source
    that was removed or modified leaves the pass when the pass had not read it,
    and ends the pass when it had. When the last unread ones leave, the text
    written so far is the publication. *)

type preparation = Unchanged | Cleanup of t | Prepared of batch

val prepare
  : sources:source list
  -> contract:string
  -> render:(Yojson.Safe.t -> (string, string) result)
  -> t
  -> (preparation, string) result
(** [contract] identifies the effective prompt and output schema. A changed
    contract rebuilds from current entries, without reusing the old summary.
    Additions alone reuse the previous summary and send only new entries.
    Once a source a summary was made from is deleted or changed, that summary
    is not reused: a pass that ends this way starts again from the published
    one when that still holds, and from no summary otherwise.
    Model input contains only [previous_summary] and selected [entries].
    Prepares all remaining entries without estimating provider capacity.
    Sources must have unique, nonblank ids and nonblank text. Call before
    provider admission. [Unchanged] needs no write or model work.
    [Cleanup state] must be saved without model work: it discards an obsolete
    pass while retaining the current publication, publishes a pass that has
    nothing left to read, or clears all state when all sources disappear. Only [Prepared batch] renders model input and needs
    inference.

    Every entry is encoded and hashed, and a shared ledger holds thousands.
    [prepare ~sources ~contract ~render] does that once, whatever state the
    function it gives is applied to. Applying it compares the keys and renders
    the request; for a pass under way it also hashes the entries left. *)

val narrow
  : render:(Yojson.Safe.t -> (string, string) result)
  -> batch
  -> (batch option, string) result
(** Call after a walk the curator narrows on
    ({!Workspace_memory_briefing_narrowing.unanswered}). Bisects
    the selected entries, retaining a whole-entry prefix and prepending its
    suffix to the existing remainder. The fixed target, prior summary, and
    unconsumed durable state remain unchanged. No prose is truncated.
    [Ok None] means one indivisible entry remains: report the refusal rather
    than dropping evidence or retrying the same batch. *)

val select
  : render:(Yojson.Safe.t -> (string, string) result)
  -> batch
  -> count:int
  -> (batch, string) result
(** The first [count] entries [batch] selected, the rest put back before its
    remainder as {!narrow} does. [count] is between one and the entries
    selected. *)

val output_schema : Yojson.Safe.t
val contract : template:string -> string
(** Stable identity of the effective template and [output_schema], shared by
    publishers and readers. Both must resolve the same effective template. *)
val decode_output : Yojson.Safe.t -> (string, string) result
(** Exactly [{"briefing": <nonblank string>}], with no additional fields. *)

val accept : batch -> text:string -> (t, string) result
(** Reject blank output. A successful chunk advances only its fixed pass;
    the previous publication survives until the entire pass completes.
    Save the returned state before scheduling the next wake. If inference or
    saving fails, reload the last successful save rather than consuming work. *)
