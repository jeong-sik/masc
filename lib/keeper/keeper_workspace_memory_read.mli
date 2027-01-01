val handle
  :  keeper_name:string
  -> base_path:string
  -> args:Yojson.Safe.t
  -> Keeper_tool_execution.t
(** [keeper_name] is the Keeper that asks, and its turn gets what
    {!Keeper_access.check} lets it read of the Keepers the memory came from.
    The reader is captured once and confirmed before returning the result.
    Unreadable facts are left out before counting, searching and listing.
    Their complete ids answer like missing ids. World detail requests require
    a full {!World_memory_types.is_world_fact_id} identifier. A malformed id
    fails without looking for a matching prefix. Curator entries use the
    ledger's own ids. [view=conflicts] lists the same
    visible pairs or groups as [view=index], without claims or resources.
    Search hits identify the visible World revision and write sequence.
    On [query] and [question] fact hits, [conflicting_fact_ids] names
    every active readable World fact linked by a direct contradiction
    in either direction. Such a link is independent of the search ranking
    or the model selection. Only [matches] contribute to their counts.
    Search and detail reads report the distinct states of a World fact's
    original ordinary sources. [curator_sources] reports their classification
    from one separately observed reader-visible Curator ledger per page. An
    unreadable ledger gives no evidence. Neither check verifies meaning.
    Bulk inventories, briefings and turn preparation do not open
    the proposing Keepers' stores. The briefing shows the World digest for
    this reader and stays pending when only the Curator ledger exists.
    {!World_memory_types.scrub_fact} shows the Keeper the source fact ids
    of its own proposals only.

    [question] waits for the models of {!Workspace_memory_reader} and gives
    the facts they picked, word for word. Only facts this Keeper may read go
    to a model. The rights and the facts are read again after the answer:
    [left_since_count] tells how many picked facts are gone by then, and a
    revised fact is shown as it now stands. Empty [matches] with zero
    [left_since_count] means no selection among [read_count] facts. When
    no model answers the call fails, and nothing is searched instead. *)

type page_fact =
  { fact : World_memory_fact_history.captured
  ; evidence : Keeper_workspace_memory_evidence.t
    (** Observations at the time of the tool response. Only [fact]
        belongs to this page and can authorize its history. *)
  }

type captured_hit =
  { position : int
  ; row : page_fact
  ; matched_terms : Workspace_memory_terms.evidence
      (** Literal query terms as recorded for this partial World hit. *)
  }

type captured =
  | By_id of World_memory_fact_history.captured
  | Search_page of
      { query : string
      ; all_terms_count : int option
      ; all_terms_positions : int list option
        (** Zero-based positions among facts and resources on this page.
            No positions were recorded on a shortened or prefix-ordered page. *)
      ; facts : captured_hit list
      }
  | Question_page of
      { question : string
      ; read_count : int
      ; left_since_count : int
      ; facts : page_fact list
      }

val captured : input:Yojson.Safe.t -> payload:Yojson.Safe.t -> captured option
(** For an authenticated, successful captured exchange with unique JSON
    fields. The request and result must agree. A search attests the World
    facts at their zero-based positions among all hits, including resources.
    A question records the facts returned after revalidation, in order, and
    the two counts from the answer. It may have no facts left. Neither
    a selection nor its order establishes relevance or use by the Keeper. *)
