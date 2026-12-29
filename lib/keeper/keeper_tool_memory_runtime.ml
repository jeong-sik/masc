open Keeper_meta_contract
open Keeper_tool_shared_runtime
open Keeper_context_runtime
module StringSet = Set_util.StringSet
module StringMap = Set_util.StringMap
module Query_match = Keeper_memory_search_match
module Observation = Keeper_memory_observation


(* Issue #8484: Variant SSOT for memory search scope. Adding a new
   constructor forces compilation in [memory_search_source_to_string]
   AND extends [valid_memory_search_source_strings]; the schema in
   [tool_shard.ml] mirrors the SSOT (cycle: Tool_shard ->
   Keeper_tool_memory_runtime -> ... -> Tool_shard prevented via local mirror,
   sync test catches drift). The previous code used a string match
   with a wildcard `_ -> current` branch which silently routed any
   unknown source to the current-memory search. Now unknown values are rejected at the
   tool boundary. *)
type memory_search_source =
  | Current
  | Absorbed
  | Dropped
  | History
  | All

let memory_search_source_to_string = function
  | Current -> "current"
  | Absorbed -> "absorbed"
  | Dropped -> "dropped"
  | History -> "history"
  | All -> "all"
;;

let memory_search_source_of_string_opt raw =
  match String.trim (String.lowercase_ascii raw) with
  | "current" -> Some Current
  | "absorbed" -> Some Absorbed
  | "dropped" -> Some Dropped
  | "history" -> Some History
  | "all" -> Some All
  | _ -> None
;;

let all_memory_search_sources = [ Current; Absorbed; Dropped; History; All ]

let valid_memory_search_source_strings =
  List.map memory_search_source_to_string all_memory_search_sources
;;

(* --- Durable fact search (Memory OS store) --- *)

type fact_store =
  | Ordinary_current
  | Source_bound_current

let fact_store_to_string = function
  | Ordinary_current -> Keeper_memory_os_fact_version.store_wire_name
  | Source_bound_current -> Keeper_memory_source_current.store_wire_name
;;

(* [origin] and [last_seen] travel with the memory_id because only an
   ordinary current fact has them. [origin] records provenance.
   [last_seen] is when the same claim bytes were last
   observed again. A file-bound fact keeps no such time: every read checks it
   against its file. *)
type fact_identity =
  | Ordinary_memory_id of
      { memory_id : string
      ; origin : Keeper_memory_os_types.origin_kind
      ; last_seen : float
      }
  | File_source of Keeper_memory_source_current.file_source

(* Why a fact is in the answer, from the tier {!Query_match} put it in. An
   empty query admits every fact unfiltered. A fragment-tier fact holds query
   terms: the index ranked it, its file path matched, or a literal scan found
   a term when the index could not answer. *)
type lexical_match = Unfiltered | Whole_query | All_terms | Query_terms

let lexical_match_to_string = function
  | Unfiltered -> "unfiltered"
  | Whole_query -> "whole_query"
  | All_terms -> "all_terms"
  | Query_terms -> "query_terms"
;;

(* [first_seen] is the stored insertion time. Every current fact has one, so
   it is a field of the match, not of an identity. *)
type fact_match =
  { identity : fact_identity
  ; claim : string
  ; category : string
  ; basis : Keeper_memory_os_types.basis
  ; store : fact_store
  ; first_seen : float
  ; lexical_match : lexical_match
  }

(* The durable stores a search reads. Either failing is the store, not the
   query: the arguments were never judged, so the failure is typed as a
   dependency that did not answer rather than raised as an exception the
   dispatcher would print back to the model as [Failure(...)]. *)
type durable_search_error =
  | Snapshot_read_failed of string
  | Source_revalidate_failed of string
  | Memory_log_read_failed of string
  | Cursor_invalid
  | Cursor_stale of Keeper_memory_search_verification.t
  | Cursor_scope_unsupported

let durable_search_error_kind_to_string = function
  | Snapshot_read_failed _ -> "snapshot_read_failed"
  | Source_revalidate_failed _ -> "source_revalidate_failed"
  | Memory_log_read_failed _ -> "memory_log_read_failed"
  | Cursor_invalid -> "invalid_memory_search_cursor"
  | Cursor_stale _ -> "stale_memory_search_cursor"
  | Cursor_scope_unsupported -> "unsupported_memory_search_cursor_scope"
;;

let durable_search_error_detail = function
  | Snapshot_read_failed detail
  | Source_revalidate_failed detail
  | Memory_log_read_failed detail -> detail
  | Cursor_invalid -> "Pass the next_cursor returned by the previous current-memory page."
  | Cursor_stale _ -> "The memory, query, or ranking coverage changed. Restart the search without cursor."
  | Cursor_scope_unsupported -> "Pagination is available only for source=current."
;;

let read_current_snapshot ~keepers_dir ~keeper_id =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    Keeper_memory_os_current.read_for_keepers_dir ~keepers_dir ~keeper_id)
  |> Result.map_error (fun detail -> Snapshot_read_failed detail)
;;

let current_facts = function
  | None -> []
  | Some (snapshot : Keeper_memory_os_current.t) -> snapshot.facts
;;

let read_current_facts ~keepers_dir ~keeper_id =
  Result.map current_facts (read_current_snapshot ~keepers_dir ~keeper_id)
;;

let fact_match_lookup_text (matched : fact_match) = matched.claim

type current_answer =
  { facts : Keeper_memory_os_types.fact list
  ; matches : fact_match list
  ; total : int
  ; coverage : Query_match.coverage
  ; verification : Keeper_memory_search_verification.t
  ; changed_sources : int
    (** Query-selected source rows left out because their source changed when
        it was read again. *)
  ; duplicates_removed : int
    (** Ordinary matches left out because an earlier tier already named the
        same memory. *)
  ; corpus_revision : unit -> string
  }

let ordinary_match lexical_match (fact : Keeper_memory_os_types.fact) : fact_match =
  { claim = fact.claim
  ; identity =
      Ordinary_memory_id
        { memory_id = Keeper_memory_os_types.memory_id fact
        ; origin = fact.origin.kind
        ; last_seen = fact.last_seen
        }
  ; category = Keeper_memory_os_types.category_to_string fact.category
  ; basis = fact.basis
  ; store = Ordinary_current
  ; first_seen = fact.first_seen
  ; lexical_match
  }
;;

(* The keeper's current facts that answer the query ({!Query_match.select}): ordinary
   then source-bound within each tier: whole query, all terms, partial hits. *)
let search_durable_facts
      ~(config : Workspace.config)
      ~(keepers_dir : string)
      ~(meta : keeper_meta)
      ~(facts : Keeper_memory_os_types.fact list)
      ~(query : string)
      ~(limit : int option)
  : (current_answer, durable_search_error) result
  =
  let selected_sources =
    match Keeper_memory_source_current.read_for_keepers_dir
        ~keepers_dir ~keeper_id:meta.name with
    | Error detail -> Error (Source_revalidate_failed detail)
    | Ok snapshot ->
      let facts = match snapshot with
        | None -> []
        | Some (snapshot : Keeper_memory_source_current.t) -> snapshot.facts in
      Ok (Query_match.search
          ~file_path_of:(fun (fact : Keeper_memory_source_current.fact) -> Some fact.source.path)
          ~claim_of:(fun (fact : Keeper_memory_source_current.fact) -> fact.claim)
          ~query facts) in
  match Result.bind selected_sources (fun selected ->
    let sources = List.map (fun (fact : Keeper_memory_source_current.fact) -> fact.source)
        (Query_match.items selected) in
    Result.map (fun projection -> projection, selected)
      (Result.map_error (fun detail -> Source_revalidate_failed detail)
        (Keeper_memory_source_current.revalidate
          ~scope:(Keeper_memory_source_current.Selected_sources sources)
          ~config ~meta ~keepers_dir ~now:(Time_compat.now ()) ())))
  with
  | Error _ as error -> error
  | Ok (source_projection, source_selection) ->
  let selected_sources = Query_match.items source_selection in
  (* A retained claim is not a verified search result. Recall exposes only
     deferred source identities until this read boundary can validate bytes. *)
  let unverified_paths = StringSet.of_list source_projection.unverified_paths in
  let total_candidates = List.length facts + List.length source_projection.facts in
  let ordinary =
    Query_match.select
      ~rank:(fun () ->
        Keeper_memory_search_index.rank_persistent_for_facts
          ~keepers_dir ~keeper_id:meta.name ~query facts)
      ~query
      ~claim_of:(fun (fact : Keeper_memory_os_types.fact) -> fact.claim)
      facts
  in
  (* Keep the query's ranked order without building a second index. A
     concurrently rewritten claim is not the selected claim, even if its
     path/digest stayed equal: withhold it until another query selects it. *)
  let current_by_path = List.fold_left
      (fun indexed (fact : Keeper_memory_source_current.fact) ->
        StringMap.add fact.source.path fact indexed) StringMap.empty source_projection.facts in
  let still_current (fact : Keeper_memory_source_current.fact) =
    match StringMap.find_opt fact.source.path current_by_path with
    | Some current -> current = fact && not (StringSet.mem fact.source.path unverified_paths)
    | None -> false in
  (* Only query-selected identities count as a deferred lookup. Other
     unverified paths were deliberately not read and are not search failures. *)
  let deferred_sources = List.filter_map
      (fun (fact : Keeper_memory_source_current.fact) ->
        match StringMap.find_opt fact.source.path current_by_path with
        | Some current when current.source = fact.source && StringSet.mem fact.source.path unverified_paths ->
          Some fact.source
        | Some _ | None -> None) selected_sources in
  (* A selected row that is neither current nor waiting on verification was
     changed or removed when its source was read again. *)
  let changed_sources =
    List.length
      (List.filter
         (fun (fact : Keeper_memory_source_current.fact) ->
            not (still_current fact) && not (StringSet.mem fact.source.path unverified_paths))
         selected_sources)
  in
  let source_whole = List.filter still_current source_selection.whole in
  let source_all = List.filter still_current source_selection.all_terms in
  let source_fragments = List.filter still_current source_selection.fragments in
  let source_match lexical_match (fact : Keeper_memory_source_current.fact) : fact_match =
    { identity = File_source fact.source
    ; claim = fact.claim
    ; category = "fact"
    ; basis = Keeper_memory_os_types.Observed Keeper_memory_os_types.Transcript
    ; store = Source_bound_current
    ; first_seen = fact.first_seen
    ; lexical_match
    }
  in
  let whole_match = if String.equal query "" then Unfiltered else Whole_query in
  let _, reversed, duplicates_removed =
    List.fold_left (fun (seen, kept, duplicates) (matched : fact_match) ->
      match matched.identity with
      | File_source _ -> seen, matched :: kept, duplicates
      | Ordinary_memory_id {memory_id; _} ->
        if StringSet.mem memory_id seen then seen, kept, duplicates + 1
        else StringSet.add memory_id seen, matched :: kept, duplicates)
      (StringSet.empty, [], 0)
      (List.map (ordinary_match whole_match) ordinary.whole
       @ List.map (source_match whole_match) source_whole
       @ List.map (ordinary_match All_terms) ordinary.all_terms
       @ List.map (source_match All_terms) source_all
       @ List.map (ordinary_match Query_terms) ordinary.fragments
       @ List.map (source_match Query_terms) source_fragments)
  in
  let matches = List.rev reversed in
  Ok
    { facts
    ; matches = (match limit with None -> matches | Some limit -> List.take limit matches)
    ; total = total_candidates
    ; coverage = Query_match.combine ordinary.coverage source_selection.coverage
    ; verification =
        { Keeper_memory_search_verification.deferred = deferred_sources
        ; invalidated = source_projection.invalidated_sources
        }
    ; changed_sources
    ; duplicates_removed
    (* Only paged current search needs a corpus revision. Capture this read's
       immutable values; combined all-store search never serializes or hashes
       the corpus merely to discard its revision. *)
    ; corpus_revision = (fun () -> Snapshot_protocol.revision_of_json ~namespace:"keeper-current-memory-corpus"
        (`Assoc
           [ "ordinary", `List (List.map Keeper_memory_os_types.fact_to_json facts)
           ; "source", (match source_projection.snapshot with
               | None -> `Null
               | Some snapshot -> Keeper_memory_source_current.to_json snapshot)
           ; "unverified_paths", `List (List.map (fun path -> `String path)
               source_projection.unverified_paths)
           ])) }
;;

let read_observed ~config ~keepers_dir ~keeper_id =
  Observation.read ~config ~keepers_dir ~keeper_id
  |> Result.map_error (fun detail -> Snapshot_read_failed detail)
;;

let search_current ~config ~keepers_dir ~(meta : keeper_meta) ~query ~limit =
  match read_observed ~config ~keepers_dir ~keeper_id:meta.name with
  | Error _ as error -> error
  | Ok read ->
    let facts = current_facts (Option.map fst (Observation.snapshot read)) in
    Result.map (fun answer -> read, answer)
      (search_durable_facts ~config ~keepers_dir ~meta ~facts ~query ~limit)
;;

(* [first_seen] and [last_seen] are absolute UTC ISO 8601, the form of the
   [Temporal] line the keeper compares them with. A relative age would be
   wrong in every later turn that rereads this result from history. *)
let fact_match_fields (m : fact_match) =
  match m.identity with
  | Ordinary_memory_id { memory_id; origin; last_seen } ->
    Keeper_memory_os_fact_version.fields ~claim:m.claim ~category:m.category ~basis:m.basis
      ~first_seen:m.first_seen ~memory_id ~origin ~last_seen
  | File_source source ->
    [ "text", `String m.claim
    ; "category", `String m.category
    ; "basis", Keeper_memory_os_types.basis_to_json m.basis
    ; "store", `String (fact_store_to_string m.store)
    ; "first_seen", Keeper_memory_time.json m.first_seen
    ; "source_path", `String source.path
    ; "source_sha256", `String source.sha256
    ]
;;

let fact_match_to_json matched : Yojson.Safe.t = `Assoc (fact_match_fields matched)
;;

type retrieved_memory =
  { memory_id : string
  ; fact_version : string
  }

let ordinary_fact_version = Keeper_memory_os_fact_version.of_fact

let emitted_fact (matched : fact_match) =
  let fields = fact_match_fields matched in
  match matched.identity with
  | File_source _ -> `Assoc fields, None
  | Ordinary_memory_id { memory_id; last_seen; _ } ->
    let fact_version =
      Keeper_memory_os_fact_version.of_fields ~first_seen:matched.first_seen ~last_seen fields
    in
    `Assoc (("fact_version", `String fact_version) :: fields),
    Some { memory_id; fact_version }
;;

(* --- Facts that left Memory (RFC librarian-call-only-proposes §11.5) --- *)

let read_left ~keepers_dir ~keeper_id ~current =
  match
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_memory_left.read_with_journal ~keepers_dir ~keeper_id ~current)
  with
  | Error detail -> Error (Memory_log_read_failed detail)
  | Ok left -> Ok left
;;

let absorbed_claim (absorbed : Keeper_memory_left.absorbed) =
  absorbed.left.fact.Keeper_memory_os_types.claim
;;

let dropped_claim (dropped : Keeper_memory_left.dropped) =
  dropped.left.fact.Keeper_memory_os_types.claim
;;

(* The absorbed facts that answer the query the way current facts do
   ({!Query_match.select}). [answered_by] names the current facts that answer this
   search themselves. An absorbed fact that went into one of them says the
   same thing again, so it is left out before [limit] is taken: the facts
   that went into one answering claim do not take the places of facts that
   went somewhere else. *)
let answering_absorbed ~answered_by ~query ~limit absorbed =
  let selection = Query_match.search ~claim_of:absorbed_claim ~query absorbed in
  let rows =
    Query_match.items selection
    |> List.filter (fun (absorbed : Keeper_memory_left.absorbed) -> not (StringSet.mem absorbed.into answered_by))
    |> List.take limit in
  rows, selection.coverage
;;

let answering_dropped ~query ~limit dropped =
  let selection = Query_match.search ~claim_of:dropped_claim ~query dropped in
  List.take limit (Query_match.items selection), selection.coverage
;;

let left_guidance =
  "Historical removed claims, not current facts. Check the removal reason and original evidence before using or explicitly writing a current claim. Search never restores a fact. A fact removed before the Memory commit log started is not here."
;;

(* --- History search (checkpoint + current trace) --- *)
type history_search =
  { matches : Keeper_memory_recall.said list
  ; conversation_unread : string option
    (* Why nobody can say which rows of the history files belong to the running
       conversation. None of them was searched. *)
  ; saved_history_unread : Keeper_checkpoint_store.checkpoint_ref_load_error option
  ; unreadable_rows : int
  ; unavailable_traces : (string * Keeper_memory_recall_exn_class.t) list
  }

let empty_history_search =
  { matches = []
  ; conversation_unread = None
  ; saved_history_unread = None
  ; unreadable_rows = 0
  ; unavailable_traces = []
  }
;;

let history_has_read_errors history =
  Option.is_some history.conversation_unread
  || Option.is_some history.saved_history_unread
  || history.unreadable_rows > 0
  || history.unavailable_traces <> []
;;

let history_read_error_fields history =
  if not (history_has_read_errors history) then []
  else
    [ ( "history_read_errors"
      , `Assoc
          [ "conversation_start", Json_encode.string_opt history.conversation_unread
          ; ( "saved_history"
            , Json_encode.string_opt
                (Option.map Keeper_checkpoint_store.checkpoint_ref_load_error_to_string
                   history.saved_history_unread) )
          ; "unreadable_rows", `Int history.unreadable_rows
          ; ( "unavailable_traces"
            , `List
                (List.map
                   (fun (trace_id, error) ->
                      `Assoc
                        [ "trace_id", `String trace_id
                        ; "error_kind", `String (Keeper_memory_recall_exn_class.to_label error)
                        ])
                   history.unavailable_traces) )
          ] )
    ]
;;

(* What one side said that matches, each text once and in the order it was
   read. *)
type side =
  { whole : Keeper_memory_recall.said list (* Holds the query in one piece. *)
  ; apart : Keeper_memory_recall.said list (* Holds its words, but apart. *)
  }

let nothing_said = { whole = []; apart = [] }

(* No answer shows more than [limit] texts, so no more of a kind are kept. *)
let add_match ~query ~limit side (said : Keeper_memory_recall.said) =
  let add_to kept =
    let same (other : Keeper_memory_recall.said) = String.equal other.text said.text in
    if List.length kept >= limit || List.exists same kept then kept else kept @ [ said ]
  in
  if String_util.contains_query_term_ci said.text query
  then { side with whole = add_to side.whole }
  else if String_util.contains_all_query_terms_ci said.text query
  then { side with apart = add_to side.apart }
  else side
;;

let search_history
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(ctx_work : working_context)
      ~query
      ~limit
  =
  if query = "" || limit <= 0 then empty_history_search
  else
    (* One job reads the messages in hand and the files behind them: each
       message is looked at as it is read, until enough of them match. *)
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
    let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let others = ref nothing_said in
    let own = ref nothing_said in
    let look_at (said : Keeper_memory_recall.said) =
      let side = match said.author with
        | Keeper_memory_recall.Other_side -> others
        | Keeper_memory_recall.This_keeper -> own
      in
      side := add_match ~query ~limit !side said
    in
    (* What was said to this Keeper takes the places first, and its own words
       get the ones left. Its newer replies would otherwise crowd out the words
       they answer. *)
    let others_fill_all () = List.length !others.whole >= limit in
    let own_fill_the_rest () =
      List.length !others.whole + List.length !others.apart + List.length !own.whole >= limit
    in
    let told text = look_at { Keeper_memory_recall.author = Other_side; text } in
    List.iter told
      (Keeper_memory_recall.user_messages_newest_first (messages_of_context ctx_work));
    (* A turn that read only the end of its history has the rest on disk. The
       store gives it back newest first, the messages in hand among them. *)
    let saved_history_unread =
      if ctx_work.first_message = 0 || others_fill_all ()
      then None
      else
        Keeper_checkpoint_store.find_last_agent_core_message
          ~session_dir:(Keeper_types_support.keeper_session_dir config trace_id)
          ~session_id:trace_id
          (fun message ->
             List.iter told (Keeper_memory_recall.user_messages_newest_first [ message ]);
             if others_fill_all () then Some () else None)
        |> Result.fold ~ok:(fun (_ : unit option) -> None) ~error:Option.some
    in
    (* The messages above are what was said to this Keeper. The files also hold
       what it said itself: its replies in the first, and what it wrote in turns
       of its own in the second. A clear takes the messages above away and
       leaves the files, whose rows of the ended conversation are not this
       one's. *)
    let conversation_unread, reads =
      match
        Keeper_session_record.conversation ~trace_id:meta.runtime.trace_id
          (Keeper_session_record.place ~base_path:config.base_path ~keeper_name:meta.name)
      with
      | Error detail -> Some detail, []
      | Ok conversation ->
        let read path ~enough =
          if enough ()
          then (Ok None, 0)
          else
            Keeper_memory_recall.find_last_said ~path
              ~in_conversation:(fun turn ->
                Keeper_session_record.holds_row conversation ~turn ~chat_at:None)
              (fun said ->
                 look_at said;
                 if enough () then Some () else None)
        in
        let replies =
          read (Keeper_types_support.keeper_history_path config trace_id)
            ~enough:others_fill_all
        in
        let own_turns =
          read (Keeper_types_support.keeper_internal_history_path config trace_id)
            ~enough:own_fill_the_rest
        in
        None, [ replies; own_turns ]
    in
    { matches = List.take limit (!others.whole @ !others.apart @ !own.whole @ !own.apart)
    ; conversation_unread
    ; saved_history_unread
    ; unreadable_rows =
        List.fold_left (fun rows (_, unreadable) -> rows + unreadable) 0 reads
    ; unavailable_traces =
        List.filter_map
          (fun (outcome, _) ->
             match outcome with
             | Ok _ -> None
             | Error error -> Some (trace_id, error))
          reads
    }
;;

let said_fields (said : Keeper_memory_recall.said) =
  [ "author", `String (Keeper_memory_recall.author_to_string said.author)
  ; "text", `String said.text
  ]
;;

type all_search_match =
  | All_fact of fact_match
  | All_absorbed of Keeper_memory_left.absorbed
  | All_dropped of Keeper_memory_left.dropped
  | All_history of Keeper_memory_recall.said

let all_search_match_text = function
  | All_fact match_ -> fact_match_lookup_text match_
  | All_absorbed match_ -> absorbed_claim match_
  | All_dropped match_ -> dropped_claim match_
  | All_history said -> said.text
;;

let all_search_match_file_path = function
  | All_fact { identity = File_source source; _ } -> Some source.path
  | All_fact { identity = Ordinary_memory_id _; _ }
  | All_absorbed _ | All_dropped _ | All_history _ -> None
;;

let emitted_all_match = function
  | All_fact matched -> emitted_fact matched
  | All_absorbed matched -> Keeper_memory_left.absorbed_to_json matched, None
  | All_dropped matched -> Keeper_memory_left.dropped_to_json matched, None
  | All_history said ->
    `Assoc
      (("source", `String (memory_search_source_to_string History)) :: said_fields said),
    None
;;

(* The memory a delivered result names: a current fact, or a fact that left
   Memory and came back in this answer. A history message and a source file
   are not memories. *)
let memory_id_of_all_match = function
  | All_fact { identity = Ordinary_memory_id { memory_id; _ }; _ } -> Some memory_id
  | All_absorbed absorbed -> Some (Keeper_memory_os_types.memory_id absorbed.left.fact)
  | All_dropped dropped -> Some (Keeper_memory_os_types.memory_id dropped.left.fact)
  | All_fact { identity = File_source _; _ } | All_history _ -> None
;;

(* Append one memory use event per id to the keeper's events sidecar.
   The caller's result is already decided; a failed append is
   reported in the log and does not change it. *)
let record_memory_events ~keepers_dir ~(meta : keeper_meta) events =
  let errors =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_memory_os_events.append_all ~keepers_dir ~keeper_id:meta.name events)
  in
  List.iter
    (fun error ->
      Log.Keeper.warn ~keeper_name:meta.name "%s"
        (Keeper_memory_os_events.append_error_to_string error))
    errors;
  List.is_empty errors
;;

(* --- Unified keeper_memory_search dispatch --- *)

(* How one search ended, counted per source so the share of searches that
   found nothing is visible without reading the decision logs. A search that
   found nothing while a store or history file could not be read is its own
   case: better ranking cannot answer it, so it stays out of the misses a
   ranking change is measured against. *)
type memory_search_outcome =
  | Matched
  | No_match
  | No_match_partial_read
  | Store_unavailable

let memory_search_outcome_to_string = function
  | Matched -> "matched"
  | No_match -> "no_match"
  | No_match_partial_read -> "no_match_partial_read"
  | Store_unavailable -> "store_unavailable"
;;

(* What one search answered, before it is recorded. [durable_candidates]
   counts the durable facts and absorbed rows searched; history has no such
   count, so a source=all search can match more than it counts. *)
type observed_search =
  { snapshot_revision : int
  ; snapshot_updated_at : float
  ; snapshot_digest : unit -> Agent_core.Checkpoint_objects.digest
  ; matches : retrieved_memory list
  }

let observed_search snapshot matches =
  match snapshot, List.filter_map Fun.id matches with
  | Some ((snapshot : Keeper_memory_os_current.t), snapshot_digest), (_ :: _ as matches) ->
    Some
      { snapshot_revision = snapshot.revision
      ; snapshot_updated_at = snapshot.updated_at
      ; snapshot_digest
      ; matches
      }
  | (Some _ | None), [] | None, _ :: _ -> None
;;

type search_answer =
  { output : (string * Yojson.Safe.t) list
  ; match_count : int
  ; durable_candidates : int option
  ; read_errors : bool
  ; matched_memory_ids : string list
  ; verification_report : Keeper_memory_search_verification.report
  ; observed_search : observed_search option
  }

(* The cursor names a current corpus and a position in its ordered answer.
   It carries no fact bodies and never authorizes mutation. *)
let current_cursor_of_json = function
  | None -> Ok None
  | Some (`String raw) ->
    (match Base64.decode ~pad:false ~alphabet:Base64.uri_safe_alphabet raw with
     | Error _ -> Error Cursor_invalid
     | Ok bytes ->
       (match Yojson.Safe.from_string bytes with
        | exception Yojson.Json_error _ -> Error Cursor_invalid
        | json ->
          (match
             Json_decode_fields.object_fields
               ~context:"memory search cursor"
               ~required:[ "revision"; "offset" ]
               json
           with
           | Error _ -> Error Cursor_invalid
           | Ok fields ->
             (match List.assoc "revision" fields, List.assoc "offset" fields with
              | `String previous, `Int offset when offset > 0 -> Ok (Some (previous, offset))
              | _ -> Error Cursor_invalid))))
  | _ -> Error Cursor_invalid
;;

let ranking_coverage_fields = function
  | Query_match.Complete -> []
  | Query_match.Index_unavailable -> ["ranking_unavailable", `Bool true]
;;

let current_page_revision ~corpus ~keeper ~workspace ~query ~matches ~coverage =
  Snapshot_protocol.revision_of_json ~namespace:"keeper-current-memory-search-page"
    (`Assoc
       ([ "corpus", `String corpus
        ; "keeper", `String keeper
        ; "workspace", `String workspace
        ; "query", `String query
        ; "matches", `List matches
        ] @ ranking_coverage_fields coverage))
;;

let current_page_offset ~revision ~count ~verification = function
  | None -> Ok 0
  | Some (previous, offset) ->
    if not (String.equal previous revision) || offset >= count then Error (Cursor_stale verification)
    else Ok offset
;;

let current_page_cursor ~revision ~offset =
  Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
    (Yojson.Safe.to_string
       (`Assoc [ "revision", `String revision; "offset", `Int offset ]))
;;

(* A blank query deliberately browses the stores. Treating a missing or
   malformed query as blank could revalidate and withdraw unrelated files. *)
let search_request args =
  let open Result.Syntax in
  let invalid message =
    error_json ~fields:[ "error_kind", `String "invalid_memory_search_arguments" ] message
  in
  let* fields =
    Json_decode_fields.object_fields ~context:"keeper_memory_search"
      ~required:[ "query" ] ~optional:[ "source"; "limit"; "cursor" ] args
    |> Result.map_error invalid
  in
  let* query =
    match List.assoc "query" fields with
    | `String text -> Ok (String.trim text)
    | _ -> Error (invalid "query must be a string")
  in
  let* limit =
    match List.assoc_opt "limit" fields with
    | None -> Ok 5
    | Some (`Int n) when n >= 1 && n <= 10 -> Ok n
    | Some _ -> Error (invalid "limit must be an integer from 1 through 10")
  in
  let* source =
    match List.assoc_opt "source" fields with
    | None -> Ok Current
    | Some value ->
      let parsed, raw =
        match value with
        | `String text -> memory_search_source_of_string_opt text, text
        | _ -> None, Yojson.Safe.to_string value
      in
      (match parsed with
       | Some scope -> Ok scope
       | None ->
         Error
           (error_json
              ~fields:
                [ "error_kind", `String "invalid_memory_search_source"
                ; "provided_source", `String raw
                ; "supported_sources", `List (List.map (fun s -> `String s) valid_memory_search_source_strings)
                ]
              "invalid keeper_memory_search source"))
  in
  Ok (query, limit, source, List.assoc_opt "cursor" fields)
;;

let keeper_memory_search_with_outcome
      ?turn_ref
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(ctx_work : working_context)
      ~(args : Yojson.Safe.t)
      ()
  =
  match search_request args with
  | Error message -> Keeper_tool_execution.refused message
  | Ok (query, limit, source, cursor_arg) ->
    let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
    let keepers_dir = binding.keepers_dir in
    let source_label = memory_search_source_to_string source in
    let durable_answer ?journal read ~fact_jsons ~fact_total ~coverage ~read_errors ~read_error_fields
        ~matched_memory_ids ~verification_report ~observed_search =
      let match_count = List.length fact_jsons in
      let writer = Observation.finish ?journal read in
      let read_errors =
        writer.incomplete || read_errors || coverage = Query_match.Index_unavailable
      in
      let output =
        [ "query", `String query
        ; "source", `String source_label
        ; "total_candidates", `Int fact_total
        ; "match_count", `Int match_count
        ; "matches", `List fact_jsons
        ]
        @ (if match_count = 0 && not read_errors then ["no_match", `Bool true] else [])
        @ ranking_coverage_fields coverage
        @ read_error_fields @ Observation.fields writer in
      Ok { output; match_count; durable_candidates = Some fact_total; read_errors; matched_memory_ids
         ; verification_report; observed_search }
    in
    (* A commit log line that does not decode is left out of the results, and
       both the model and the operator are told: what it removed is not known,
       so an empty answer is not proof. The log is append-only, so the same
       count comes back on every search. For source=all, a log that cannot be
       read at all is named beside the stores that answered rather than taking
       their results with it. *)
    let left_fields ~(left : Keeper_memory_left.t option) ~unavailable =
      (match left with
       | None -> []
       | Some { unreadable = 0; _ } -> []
       | Some { unreadable; _ } ->
         Log.Keeper.warn
           ~keeper_name:meta.name
           "keeper_memory_search left out %d Memory commit log line(s) it could not read"
           unreadable;
         [ "memory_log_unreadable_lines", `Int unreadable ])
      @
      match unavailable with
      | None -> []
      | Some error ->
        Log.Keeper.warn
          ~keeper_name:meta.name
          "keeper_memory_search answered source=%s without the Memory commit log: %s"
          source_label
          (durable_search_error_detail error);
        [ ( "unavailable_stores"
          , `List
              [ `Assoc
                  [ "store", `String "memory_log"
                  ; "error_kind", `String (durable_search_error_kind_to_string error)
                  ; "detail", `String (durable_search_error_detail error)
                  ]
              ] )
        ]
    in
    let report = Keeper_memory_search_verification.report
      ~base_path:config.base_path ~keeper_name:meta.name ~limit in
    let current_stores cursor =
      match search_current ~config ~keepers_dir ~meta ~query ~limit:None with
      | Error _ as error -> error
      | Ok (read, { matches; total = fact_total; verification; coverage; corpus_revision
                     ; changed_sources; duplicates_removed; _ }) ->
        (* Rank the complete current answer before slicing. The per-page bound
           must not discard the facts later pages need. *)
        let revision =
          Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
            current_page_revision ~corpus:(corpus_revision ()) ~keeper:meta.name
              ~workspace:config.base_path ~query ~matches:(List.map fact_match_to_json matches)
              ~coverage)
        in
        (match current_page_offset ~revision ~count:(List.length matches) ~verification cursor with
         | Error _ as error -> error
         | Ok offset ->
           let fact_matches = List.take limit (List.drop offset matches) in
           let facts, observations = List.map emitted_fact fact_matches |> List.split in
           let next_offset = offset + List.length fact_matches in
           let truncated = next_offset < List.length matches in
           let selection_evidence =
             `Assoc
               [ "eligible_matches", `Int (List.length matches)
               ; "page_offset", `Int offset
               ; "source_unverified", `Int (List.length verification.deferred)
               ; "source_changed", `Int changed_sources
               ; "duplicate_matches_removed", `Int duplicates_removed
               ; "match_reasons", `List (List.map (fun (matched : fact_match) ->
                 `String (lexical_match_to_string matched.lexical_match)) fact_matches)
               ]
           in
           let page_fields =
             [ "truncated", `Bool truncated; "revision", `String revision
             ; "selection_evidence", selection_evidence ]
             @ (if truncated then
                  [ "next_cursor", `String (current_page_cursor ~revision ~offset:next_offset) ]
                else []) in
           let verification_report = report verification in
           let matched_memory_ids = List.filter_map (fun (matched : fact_match) ->
             match matched.identity with
             | Ordinary_memory_id { memory_id; _ } -> Some memory_id
             | File_source _ -> None) fact_matches in
           durable_answer read ~fact_jsons:facts
             ~fact_total ~coverage ~read_errors:(verification.deferred <> [])
             ~read_error_fields:(page_fields @ verification_report.fields) ~matched_memory_ids ~verification_report
             ~observed_search:(observed_search (Observation.snapshot read) observations))
    in
    (* Source=all combines current facts, absorbed/dropped rows, and history. The match
       tier before the store order ({!Query_match.select}): a weaker current fact does
       not take a slot from an absorbed row holding the whole query. The
       explicit all scope is the only combined view. The default current scope
       never silently widens into absorbed history. Every memory in the answer,
       current or one that left, is a retrieval. *)
    let all_stores () =
      match search_current ~config ~keepers_dir ~meta ~query ~limit:(Some limit) with
      | Error _ as error -> error
      | Ok (read, { facts; matches = fact_matches; total = fact_total; verification; coverage = current_coverage; _ }) ->
        (
           (* An absorbed fact names the claim that now says it. When that
              claim answers this search too, the absorbed fact says the same
              thing again and is left out, so the claim is not crowded out
              of the limit by the facts it took in. An absorbed fact whose
              claim does not answer is the only way to what it says and
              stays. A claim answers here only when it holds the whole query
              or every term of it: one that shares a single term was found,
              but it does not say what the absorbed fact says. *)
           let answering_claims =
             List.fold_left
               (fun ids (m : fact_match) ->
                  match m.identity with
                  | Ordinary_memory_id { memory_id; _ } ->
                    (match m.lexical_match with
                     | Whole_query | All_terms -> StringSet.add memory_id ids
                     | Unfiltered | Query_terms -> ids)
                  | File_source _ -> ids)
               StringSet.empty
               fact_matches
           in
           let left, journal, unavailable =
             match read_left ~keepers_dir ~keeper_id:meta.name ~current:facts with
             | Ok (left, journal) -> Some left, Some journal, None
             | Error error -> None, None, Some error
           in
           let absorbed, dropped, left_coverage = match left with
             | None -> [], [], Query_match.Complete
             | Some (left : Keeper_memory_left.t) ->
               let absorbed, absorbed_coverage = answering_absorbed ~answered_by:answering_claims ~query ~limit left.absorbed in
               let dropped, dropped_coverage = answering_dropped ~query ~limit left.dropped in
               absorbed, dropped, Query_match.combine absorbed_coverage dropped_coverage in
           let left_total =
             match left with
             | None -> 0
             | Some left -> List.length left.absorbed + List.length left.dropped
           in
           let history = search_history ~config ~meta ~ctx_work ~query ~limit in
           let candidates =
             List.map (fun match_ -> All_fact match_) fact_matches
             @ List.map (fun match_ -> All_absorbed match_) absorbed
             @ List.map (fun match_ -> All_dropped match_) dropped
             @ List.map (fun said -> All_history said) history.matches
           in
           let selection =
             Query_match.search ~file_path_of:all_search_match_file_path
               ~claim_of:all_search_match_text ~query candidates
           in
           let selected = List.take limit (Query_match.items selection) in
           let facts, observations = List.map emitted_all_match selected |> List.split in
           let coverage = Query_match.combine current_coverage (Query_match.combine left_coverage selection.coverage) in
           let verification_report = report verification in
           let read_errors =
             verification.deferred <> []
             || history_has_read_errors history
             || (match left with Some { unreadable; _ } -> unreadable > 0 | None -> false)
             || unavailable <> None
           in
           durable_answer ?journal read ~fact_jsons:facts
             ~fact_total:(fact_total + left_total) ~coverage ~read_errors
             ~read_error_fields:(["left_guidance", `String left_guidance]
               @ left_fields ~left ~unavailable @ history_read_error_fields history
               @ verification_report.fields)
             ~matched_memory_ids:(List.filter_map memory_id_of_all_match selected)
             ~verification_report ~observed_search:(observed_search (Observation.snapshot read) observations))
    in
    (* source=absorbed and source=dropped. A fact that left and comes back in
       the answer is a retrieval like a current one, so a later reader can
       tell whether it was needed after it left. [page] picks the facts of one
       source, names them, and counts them. *)
    let left_answer page =
      match read_observed ~config ~keepers_dir ~keeper_id:meta.name with
      | Error _ as error -> error
      | Ok read ->
        let current = current_facts (Option.map fst (Observation.snapshot read)) in
        (match read_left ~keepers_dir ~keeper_id:meta.name ~current with
         | Error _ as error -> error
         | Ok (left, journal) ->
           let fact_jsons, memory_ids, total, coverage = page left in
           durable_answer ~journal read ~fact_jsons ~fact_total:total ~coverage
             ~read_errors:(left.Keeper_memory_left.unreadable > 0)
             ~read_error_fields:(["left_guidance", `String left_guidance] @ left_fields ~left:(Some left) ~unavailable:None)
             ~matched_memory_ids:memory_ids ~verification_report:Keeper_memory_search_verification.empty ~observed_search:None)
    in
    let result =
      match source, cursor_arg with
      | (Absorbed | Dropped | History | All), Some _ -> Error Cursor_scope_unsupported
      | Current, _ | (Absorbed | Dropped | History | All), None ->
      match source with
      | History ->
        let history = search_history ~config ~meta ~ctx_work ~query ~limit in
        let matches = history.matches in
        let no_match = matches = [] && not (history_has_read_errors history) in
        let match_jsons = List.map (fun said -> `Assoc (said_fields said)) matches in
        Ok
          { output =
              [ "query", `String query
              ; "source", `String source_label
              ; "match_count", `Int (List.length matches)
              ; "matches", `List match_jsons
              ]
              @ (if no_match then [ "no_match", `Bool true ] else [])
              @ history_read_error_fields history
          ; match_count = List.length matches
          ; durable_candidates = None
          ; read_errors = history_has_read_errors history
          ; matched_memory_ids = []
          ; verification_report = Keeper_memory_search_verification.empty
          ; observed_search = None
          }
      | All -> all_stores ()
      | Dropped ->
        left_answer (fun (left : Keeper_memory_left.t) ->
          let rows, coverage = answering_dropped ~query ~limit left.dropped in
          ( List.map Keeper_memory_left.dropped_to_json rows
          , List.map (fun (row : Keeper_memory_left.dropped) -> Keeper_memory_os_types.memory_id row.left.fact) rows
          , List.length left.dropped
          , coverage ))
      | Absorbed ->
        left_answer (fun (left : Keeper_memory_left.t) ->
          let rows, coverage = answering_absorbed ~answered_by:StringSet.empty ~query ~limit left.absorbed in
          ( List.map Keeper_memory_left.absorbed_to_json rows
          , List.map (fun (row : Keeper_memory_left.absorbed) -> Keeper_memory_os_types.memory_id row.left.fact) rows
          , List.length left.absorbed
          , coverage ))
      | Current ->
        (match current_cursor_of_json cursor_arg with
         | Error _ as error -> error
         | Ok cursor -> current_stores cursor)
    in
    let record_search_outcome outcome =
      Otel_metric_store.inc_counter
        Keeper_metrics.(to_string MemorySearch)
        ~labels:
          [ "source", source_label; "outcome", memory_search_outcome_to_string outcome ]
        ()
    in
    let store_changed { Keeper_memory_search_verification.removals; artifacts; _ } =
      record_search_outcome Store_unavailable;
      (* Revalidation may already have changed the old file. Do not record
         retrieval or publish either matches or absence for another table. *)
      Keeper_tool_execution.failure
        ~class_:Tool_result.Dependency_unavailable
        ~effect_disposition:(match removals with
          | [] -> Tool_result.Effect_outcome_unknown
          | _ :: _ -> Tool_result.Proven_post_effect)
        (error_json
           ~fields:([ "error_kind", `String "memory_store_changed"; "source", `String source_label ] @ removals)
           "The memory store changed during the search. Search the current store again.")
      |> Keeper_tool_execution.with_retained_artifacts artifacts
    in
    match result with
    | Error (Cursor_stale verification)
      when not (Keeper_memory_writers.current ~base_path:config.base_path binding) ->
      store_changed (report verification)
    | Error
        (( Cursor_invalid | Cursor_stale _ | Cursor_scope_unsupported
         | Snapshot_read_failed _ | Source_revalidate_failed _
         | Memory_log_read_failed _ ) as error) ->
      let rejection = match error with
        | Cursor_invalid | Cursor_stale _ | Cursor_scope_unsupported -> true
        | Snapshot_read_failed _ | Source_revalidate_failed _
        | Memory_log_read_failed _ -> false in
      if not rejection then record_search_outcome Store_unavailable;
      let effects, source_fields, artifacts = match error with
        | Cursor_stale verification ->
          let { Keeper_memory_search_verification.fields; artifacts; _ } = report verification in
          let disposition = match verification.invalidated with
            | [] -> Tool_result.Effect_outcome_unknown
            | _ :: _ -> Tool_result.Proven_post_effect in
          disposition, fields, artifacts
        | Cursor_invalid | Cursor_scope_unsupported
        | Snapshot_read_failed _ | Source_revalidate_failed _ | Memory_log_read_failed _ ->
          Tool_result.Proven_pre_effect, [], [] in
      Keeper_tool_execution.failure
        ~class_:(if rejection then Tool_result.Policy_rejection else Tool_result.Dependency_unavailable)
        ~effect_disposition:effects
        (error_json
           ~fields:
             ([ "error_kind", `String (durable_search_error_kind_to_string error)
              ; "source", `String source_label
              ; "detail", `String (durable_search_error_detail error)
              ] @ source_fields)
           (if rejection then "keeper_memory_search refused the page cursor"
            else "keeper_memory_search could not read the durable memory store"))
      |> Keeper_tool_execution.with_retained_artifacts artifacts
    | Ok { verification_report; _ }
      when source <> History && not (Keeper_memory_writers.current ~base_path:config.base_path binding) ->
      store_changed verification_report
    | Ok { output = result; match_count; durable_candidates; read_errors; matched_memory_ids
         ; verification_report = { artifacts = retained_artifacts; _ }
         ; observed_search } ->
    record_search_outcome
      (match match_count > 0, read_errors with
       | true, (true | false) -> Matched
       | false, false -> No_match
       | false, true -> No_match_partial_read);
    (* Each memory the model was shown, current or one that left, is a
       retrieval: the event is what later says this memory was used. An
       ordinary current fact also carries the version it was read at, joined
       by [retrieval_id] to this search. A sidecar that cannot be written does
       not take the results away from the model; it is said in the log. *)
    let observed =
      Option.map
        (fun (search : observed_search) ->
           let snapshot_sha256 =
             Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ search.snapshot_digest
           in
           Random_id.uuid_v7 (), snapshot_sha256, search)
        observed_search
    in
    let observed_version memory_id =
      match observed with
      | None -> None
      | Some (id, snapshot_sha256, search) ->
        List.find_map
          (fun (hit : retrieved_memory) ->
             if String.equal hit.memory_id memory_id
             then
               Some
                 { Keeper_memory_os_events.retrieval_id = id
                 ; fact_version = hit.fact_version
                 ; snapshot_revision = search.snapshot_revision
                 ; snapshot_updated_at = search.snapshot_updated_at
                 ; snapshot_sha256 = Some snapshot_sha256
                 }
             else None)
          search.matches
    in
    let recorded_at = Time_compat.now () in
    let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let kind =
      if String.equal query ""
      then Keeper_memory_os_events.Browsed
      else Keeper_memory_os_events.Retrieved { query }
    in
    let events =
      List.map
        (fun memory_id : Keeper_memory_os_events.event ->
           { recorded_at
           ; memory_id
           ; trace_id
           ; kind
           ; observed_version = observed_version memory_id
           })
        matched_memory_ids
    in
    (* This sidecar is read as counts/dates outside the owner's memory
       history. Whole-store metadata never goes in generic decisions. The
       answer names [retrieval_id] only when the versions it joins were
       written. *)
    let retrieval_id =
      match events with
      | [] -> None
      | _ :: _ ->
        if record_memory_events ~keepers_dir ~meta events
        then Option.map (fun (id, _, _) -> id) observed
        else None
    in
    (* Day-1 search logging: append search event to decisions log. *)
    (try
       let log_entry =
         `Assoc
           ([ "ts_unix", `Float (Time_compat.now ())
            ; "event", `String "memory_search"
            ; "query", `String query
            ; "source", `String source_label
            ; "match_count", `Int match_count
            ; ( "matched_memory_ids"
              , `List (List.map (fun id -> `String id) matched_memory_ids) )
            ; "read_errors", `Bool read_errors
            ]
            @ (match retrieval_id with
                | Some id -> [ "retrieval_id", `String id ]
                | None -> [])
            @ (* History reads messages, not a store with a candidate count. *)
            (match durable_candidates with
             | Some total -> [ "durable_candidates", `Int total ]
             | None -> [])
            @
            (* The turn that searched, so searches per turn can be counted. A
               direct call outside a Keeper turn has none. *)
            match turn_ref with
            | Some turn_ref -> [ "turn_ref", `String (Ids.Turn_ref.to_string turn_ref) ]
            | None -> [])
       in
       Keeper_types_support.append_decision_record config meta.name log_entry
     with
     | Eio.Cancel.Cancelled _ as e -> raise e
     | exn ->
       Otel_metric_store.inc_counter
         Keeper_metrics.(to_string DecisionAuditFlushFailures)
         ~labels:[ "keeper", meta.name ]
         ();
       Log.Keeper.warn ~keeper_name:meta.name
         "memory_search decision-log append failed: %s"
         (Printexc.to_string exn));
    let result =
      match retrieval_id with
      | Some id -> ("retrieval_id", `String id) :: result
      | None -> result in
    Keeper_tool_execution.success (Yojson.Safe.to_string (`Assoc result))
    |> Keeper_tool_execution.with_retained_artifacts retained_artifacts
;;

let keeper_memory_search_json ~config ~meta ~ctx_work ~args =
  (keeper_memory_search_with_outcome ~config ~meta ~ctx_work ~args ()).raw_output
;;

let context_status_invalidation_inline_limit = 5

let keeper_context_status_with_outcome
      ~(config : Workspace.config)
      ~(meta : keeper_meta)
      ~(ctx_work : working_context)
  : Keeper_tool_execution.t
  =
  match Keeper_post_turn.durable_checkpoint_bytes ~config ~meta with
  | Error detail ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Dependency_unavailable
      ~effect_disposition:Tool_result.Proven_pre_effect
      (error_json
         ~fields:
           [ "error_kind", `String "checkpoint_bytes_unavailable"
           ; "detail", `String detail
           ]
         ("checkpoint byte count unavailable: " ^ detail))
  | Ok checkpoint_bytes ->
    let binding = Keeper_memory_writers.binding ~base_path:config.base_path in
    let keepers_dir = binding.keepers_dir in
    let store_changed ~when_empty invalidated =
      let { Keeper_memory_search_verification.removals; artifacts; _ } =
        Keeper_memory_search_verification.report
          ~base_path:config.base_path
          ~keeper_name:meta.name
          ~limit:context_status_invalidation_inline_limit
          { Keeper_memory_search_verification.deferred = []; invalidated }
      in
      Keeper_tool_execution.failure
        ~class_:Tool_result.Dependency_unavailable
        ~effect_disposition:
          (match removals with
           | [] -> when_empty
           | _ :: _ -> Tool_result.Proven_post_effect)
        (error_json
           ~fields:(("error_kind", `String "memory_store_changed") :: removals)
           "The memory store changed while reading context status. Read status again.")
      |> Keeper_tool_execution.with_retained_artifacts artifacts
    in
    (match read_current_facts ~keepers_dir ~keeper_id:meta.name with
     | Error _ when not (Keeper_memory_writers.current ~base_path:config.base_path binding) ->
       store_changed ~when_empty:Tool_result.Proven_pre_effect []
     | Error error ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Dependency_unavailable
         ~effect_disposition:Tool_result.Proven_pre_effect
         (error_json
            ~fields:
              [ "error_kind", `String (durable_search_error_kind_to_string error)
              ; "detail", `String (durable_search_error_detail error)
              ]
            (durable_search_error_detail error))
     | Ok _ when not (Keeper_memory_writers.current ~base_path:config.base_path binding) ->
       store_changed ~when_empty:Tool_result.Proven_pre_effect []
     | Ok memory_facts ->
       let source_memory_facts_total, source_memory_invalidations_total, invalidated_sources =
         match
           Keeper_memory_source_current.revalidate
             ~config
             ~meta
             ~keepers_dir
             ~now:(Time_compat.now ())
             ()
         with
         | Ok projection ->
           ( List.length projection.facts
           , List.length projection.invalidations
           , projection.invalidated_sources )
         | Error detail ->
           Log.Keeper.warn
             ~keeper_name:meta.name
             "source-bound memory status unavailable: %s"
             detail;
           0, 0, []
       in
       if not (Keeper_memory_writers.current ~base_path:config.base_path binding)
       then store_changed ~when_empty:Tool_result.Effect_outcome_unknown invalidated_sources
       else (
         (* Give the keeper sandbox-relative paths from the SSOT so it never needs
            to interpolate host storage paths such as ".masc/playground/<name>/". *)
         let sandbox = Keeper_sandbox.of_meta ~config ~meta in
         (* The tool description promises sandbox health and paths, not checkout
            identity. Inspecting checkouts runs git inside the guest, and a microvm
            guest that does not answer holds every call for the full 5s remote
            timeout before the status comes back as [filesystem_unavailable]: 3,111 of
            3,113 calls in the 2026-11-10..13 ledger, 2,544 of them 4s or longer.
            [masc_keeper_status] leaves the inspection off by default and takes it as
            an opt-in. *)
         let sandbox_live =
           Keeper_sandbox_control.live_status_json
             ~include_preflight:true
             ~include_repository_checkouts:false
             ~config
             ~meta
             ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ())
             ~verbose:false
             ()
         in
         if not (Keeper_memory_writers.current ~base_path:config.base_path binding)
         then store_changed ~when_empty:Tool_result.Effect_outcome_unknown invalidated_sources
         else
           Keeper_tool_execution.success
             (Yojson.Safe.to_string
                (`Assoc
                    ([ "name", `String meta.name
                     ; "trace_id", `String (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
                     ; "checkpoint_bytes", Json_encode.int_opt checkpoint_bytes
                     ; "message_count", `Int (message_count ctx_work)
                     ]
                     @ Keeper_sandbox.context_status_fields sandbox
                     @ [ "sandbox_live", sandbox_live
                       ; "memory_facts_total", `Int (List.length memory_facts)
                       ; "source_memory_facts_total", `Int source_memory_facts_total
                       ; ( "source_memory_invalidations_total"
                         , `Int source_memory_invalidations_total )
                       ])))))
;;
