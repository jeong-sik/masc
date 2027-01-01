(** One source-attributed request for changed workspace facts.
    This module does
    not call a model or change the ledger. *)

(** How many facts a new batch may hold. [Fill_frame] takes as many as the
    frame holds. [Up_to n] takes at most [n], a count earlier provider answers
    support. *)
type size = Fill_frame | Up_to of int

type search_depth = private
  { per_query : int
  ; has_more : bool
    (** Some expression matched an eligible source beyond [per_query].
        A different expression may already have returned that source. *)
  }

(** One selected fact, the other-Keeper facts ranked as its neighbors, and
    the ledger claims an earlier version of the fact supported before an
    answer merged or revised it into this one (RFC
    shared-ledger-keeps-support-through-molt-and-revise §3.2). The request
    lists those claims in its claim table and names them on the fact's row. *)
type row =
  { fact : Workspace_memory_ledger.pending_fact
  ; neighbors : Workspace_memory_ledger.pending_fact list
  ; previous_claims : string list
  ; omitted_neighbors : int  (** Retrieved sources that did not fit the frame. *)
  ; search_depth : search_depth option
    (** Host observation before fitting evidence. [None] without retrieval. *)
  ; search_problems : Workspace_memory_search_plan.Problems.t
    (** Only the presence of a problem enters the classifier's input. *)
  }

(** Request-local ids and the ledger identities they name. *)
type ids

type batch = private
  { rows : row list  (** selected facts in [pending] order *)
  ; selected : Workspace_memory_ledger.pending_fact list  (** the facts of [rows] *)
  ; input : Yojson.Safe.t
  ; rendered_prompt : string  (** [render input] *)
  ; ids : ids
  ; index_stats : Keeper_memory_search_index.batch_stats
  }
(** The model input lists every fact once in [facts] (new or neighbor, with
    its Keeper, source path and current ledger membership), each referenced
    claim once in [claims] and each referenced conflict once in [conflicts].
    [new_facts] names the selected facts and their neighbors by short
    request-local ids. Ledger hashes stay with the host. *)

type error =
  | Render_failed of string
  | Index_unavailable of string
  | Invalid_batch of string
  | Measure_failed of string
  | Exceeds_frame of { minimum : batch; bytes : int; frame : int }
      (** The oldest fact alone needs [bytes], exceeding the byte [frame].
          [minimum] retains the full subject, its previous claims and the
          number of omitted neighbors. It has no optional neighbors. *)
  | Invalid_size of int

val error_to_string : error -> string

val selected_ids : batch -> (string * Workspace_memory_ledger.pending_fact) list
(** The request-local id of every selected fact, in row order. The model
    answers with these ids. *)

val other_sources : batch -> int
(** Distinct source identities shown in addition to the subjects. *)

val reduce_evidence
  :  render:(Yojson.Safe.t -> (string, string) result)
  -> ledger:Workspace_memory_ledger.t
  -> batch
  -> (batch option, error) result
(** After a pre-dispatch input overflow, keep the higher ranked half
    of a single subject's optional sources. Omission counts accumulate.
    The subject, previous claim links and search provenance survive.
    No new lookup. [None] for several subjects or no remaining sources. *)

val claim_ids : batch -> (string * string) list
(** [(request-local id, claim_id)] for every claim the request shows. *)

val conflict_ids : batch -> (string * string) list
(** [(request-local id, conflict_id)] for every conflict the request shows. *)

type search = Selected_only | Planned of Workspace_memory_search_plan.t

val prepare
  :  search:search
  -> render:(Yojson.Safe.t -> (string, string) result)
  -> ledger:Workspace_memory_ledger.t
  -> current:Workspace_memory_ledger.pending_fact list
  -> previous_claims:string list Workspace_memory_ledger.Fact_map.t
  -> pending:Workspace_memory_ledger.pending_fact list
  -> size:size
  -> frame:int
  -> measure:(batch -> (int, string) result)
  -> (batch option, error) result
(** Prepare a prefix of [pending], at most [size], whose request fits [frame],
    the receiving lane's declared input frame, as [measure] counts the
    bytes the host would send for a batch. The prefix keeps the given order
    ({!Workspace_memory_ledger.reconcile} gives its new facts oldest first).
    Each fact names its [previous_claims] (as
    {!Workspace_memory_ledger.reconcile} gives them; absent is none).
    [Selected_only] measures the subjects without indexing the inventory.
    [Planned] requires a search plan for each subject. Rank the original and
    each alternate wording separately against the same other-Keeper index.
    The selected sources are already supplied, so they are not candidates
    for the query limit. If a frame cut changes eligibility, refresh affected
    rankings against the same table.
    Take the requested depth per query, interleave equal ranks and keep one
    occurrence of each source identity. Never put search terms into evidence.
    Each ranking records whether further matches remain for each larger
    prefix while its neighbors stay eligible. This observation never
    contributes a neighbor or an omission to the prompt.
    - [Fill_frame]: the size doubles from one fact until it does not fit, then
      bisects. At most twice the chosen number of distinct facts are ranked.
    - [Up_to n]: the first [n] facts are ranked and measured; only when the
      frame does not hold them is a smaller prefix searched. At most [n]
      distinct facts are ranked, however few the frame then holds.
    Renumbering and changes to eligible neighbors can shrink the request as
    the prefix grows. Return a measured fit, not necessarily the longest. Ranking
    is bounded by the chosen facts or by [n], never by the backlog.
    Each measured prefix runs at most one ranking for each subject and
    distinct expression. A mixed-owner batch can repeat rankings at each
    bisection. [index_stats] counts the build, rankings and any additional
    unscored eligibility lookups separately.
    This is the declared protocol frame, not an estimate of provider input
    capacity. No pending facts return [Ok None] without building an index or
    rendering a prompt.
    When even the first fact with all its neighbors exceeds [frame], measure
    shorter prefixes of its neighbors. Report the number left out in the row.

    Preparation, including [render] and [measure], runs as one CPU-pool job
    from an Eio caller with an installed pool. The callbacks must use captured
    inputs rather than caller-fiber state. Nested index submissions stay on
    that worker. Without a pool, outside Eio, or already on a pool worker, the
    same computation runs inline. Exceptions propagate without replay; caller
    cancellation joins entered worker cleanup before returning. *)

type step = Plan_search of string | Classify

val next
  :  plans:Workspace_memory_search_plan.t
  -> render_search:(Yojson.Safe.t -> (string, string) result)
  -> render:(Yojson.Safe.t -> (string, string) result)
  -> ledger:Workspace_memory_ledger.t
  -> current:Workspace_memory_ledger.pending_fact list
  -> previous_claims:string list Workspace_memory_ledger.Fact_map.t
  -> pending:Workspace_memory_ledger.pending_fact list
  -> size:size
  -> window_tokens:int option
  -> ((batch * step) option, error) result
(** Plan for a measured prefix, then classify a prefix of those same facts
    with the retrieved evidence. Within a pass, match queries by fact
    identity even when numbering changes after a frame cut. The caller
    may revalidate a previous expansion only after this function returns
    the new [Plan_search] request for the entire group. When
    all possible other-Keeper facts are already shown, classify directly.
    A subject already included in the classification cannot take a place
    in another subject's results. A shorter prefix makes the facts outside
    that prefix eligible again. Both decisions use source identities.
    Use the largest eligible input budget as a conservative byte target
    when packing multiple subjects or optional neighbors. A single subject
    can exceed that target. Only the lane judges its token capacity.
    A missing search template still permits an original-only classification.
    The caller must not persist a search as a classification. *)
