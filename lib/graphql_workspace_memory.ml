module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module StringMap = Map.Make (String)

let workspace_memory_cache_ttl_s = 60.0
let workspace_memory_cache_max_entries = 64

type 'a cached_workspace_memory_entry = {
  wm_cached_at : float;
  wm_entry_id : int;
  wm_value : 'a;
}

type 'a workspace_memory_cache_state = {
  wmc_gen : int;
  wmc_entries : 'a cached_workspace_memory_entry StringMap.t;
}

let workspace_memory_ledger_cache :
    Workspace_memory_ledger_view.view workspace_memory_cache_state Atomic.t =
  Atomic.make { wmc_gen = 0; wmc_entries = StringMap.empty }

let workspace_memory_context_cache :
    Workspace_memory_context.view workspace_memory_cache_state Atomic.t =
  Atomic.make { wmc_gen = 0; wmc_entries = StringMap.empty }

let rec atomic_update_workspace_memory_cache_committed cache f =
  let cur = Atomic.get cache in
  match f cur with
  | None -> false
  | Some next ->
      if Atomic.compare_and_set cache cur next then true
      else atomic_update_workspace_memory_cache_committed cache f

let is_workspace_memory_entry_live ~now entry =
  now >= entry.wm_cached_at
  && now -. entry.wm_cached_at <= workspace_memory_cache_ttl_s

let insert_bounded_workspace_memory_cache ~now key entry entries =
  let live_entries =
    StringMap.filter
      (fun _ e -> now -. e.wm_cached_at <= workspace_memory_cache_ttl_s)
      entries
  in
  let with_entry =
    match StringMap.find_opt key live_entries with
    | Some existing when existing.wm_cached_at > entry.wm_cached_at ->
        live_entries
    | Some _ | None -> StringMap.add key entry live_entries
  in
  let rec trim_to_max map =
    if StringMap.cardinal map <= workspace_memory_cache_max_entries then map
    else
      let victim =
        StringMap.fold
          (fun k e best ->
            if String.equal k key then best
            else
              match best with
              | None -> Some (k, e)
              | Some (best_k, best_e) ->
                  let cmp_ts = Float.compare e.wm_cached_at best_e.wm_cached_at in
                  if cmp_ts < 0 || (cmp_ts = 0 && String.compare k best_k < 0) then
                    Some (k, e)
                  else best)
          map None
      in
      match victim with
      | None -> map
      | Some (victim_k, _) -> trim_to_max (StringMap.remove victim_k map)
  in
  trim_to_max with_entry

let invalidate_workspace_memory_cache_cell cache ?base_path () =
  ignore
    (atomic_update_workspace_memory_cache_committed cache (fun cur ->
         let wmc_entries =
           match base_path with
           | None -> StringMap.empty
           | Some path -> StringMap.remove path cur.wmc_entries
         in
         Some { wmc_gen = cur.wmc_gen + 1; wmc_entries }))

let invalidate_workspace_memory_cache ?base_path () =
  invalidate_workspace_memory_cache_cell workspace_memory_ledger_cache
    ?base_path ();
  invalidate_workspace_memory_cache_cell workspace_memory_context_cache
    ?base_path ()

(* The shared World Memory ledger the Curator writes. A missing ledger is a
   status, not an error; a corrupt one fails the read. Claims and conflicts are
   both an id with a text, so they share one row type. *)
type workspace_memory_ledger_status_word =
  | Ledger_status_missing
  | Ledger_status_available

let workspace_memory_ledger_status_word = function
  | Workspace_memory_ledger_view.Ledger_missing -> Ledger_status_missing
  | Workspace_memory_ledger_view.Ledger_available _ -> Ledger_status_available

let workspace_memory_ledger_status_typ =
  Schema.enum "WorkspaceMemoryLedgerStatus"
    ~values:
      [ Schema.enum_value "MISSING" ~value:Ledger_status_missing
      ; Schema.enum_value "AVAILABLE" ~value:Ledger_status_available
      ]

let workspace_memory_ledger_source_state_typ =
  Schema.enum "WorkspaceMemoryLedgerSourceState"
    ~values:
      [ Schema.enum_value "PRESENT"
          ~value:Workspace_memory_ledger_view.Source_present
      ; Schema.enum_value "ABSENT"
          ~value:Workspace_memory_ledger_view.Source_absent
      ; Schema.enum_value "UNAVAILABLE"
          ~value:Workspace_memory_ledger_view.Source_unavailable
      ]

type workspace_memory_ledger_disposition_word =
  | Ledger_disposition_claim
  | Ledger_disposition_conflict
  | Ledger_disposition_excluded

let workspace_memory_ledger_disposition_word = function
  | Workspace_memory_ledger.Claim_member _ -> Ledger_disposition_claim
  | Workspace_memory_ledger.Conflict_member _ -> Ledger_disposition_conflict
  | Workspace_memory_ledger.Excluded _ -> Ledger_disposition_excluded

let workspace_memory_ledger_disposition_kind_typ =
  Schema.enum "WorkspaceMemoryLedgerDispositionKind"
    ~values:
      [ Schema.enum_value "CLAIM" ~value:Ledger_disposition_claim
      ; Schema.enum_value "CONFLICT" ~value:Ledger_disposition_conflict
      ; Schema.enum_value "EXCLUDED" ~value:Ledger_disposition_excluded
      ]

let workspace_memory_ledger_entry_typ =
  Schema.obj "WorkspaceMemoryLedgerEntry"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:"The claim id or the conflict id."
          ~resolve:(fun _ ((id, _) : string * string) -> id)
      ; Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:"The claim, or the conflict description."
          ~resolve:(fun _ ((_, text) : string * string) -> text)
      ]

let workspace_memory_ledger_disposition_typ =
  Schema.obj "WorkspaceMemoryLedgerDisposition"
    ~fields:
      [ Schema.field "kind"
          ~typ:(Schema.non_null workspace_memory_ledger_disposition_kind_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (d : Workspace_memory_ledger.disposition) ->
            workspace_memory_ledger_disposition_word d)
      ; Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:
            "The claim id, the conflict id, or the Curator's reason for \
             leaving the fact out, by kind."
          ~resolve:(fun _ (d : Workspace_memory_ledger.disposition) ->
            match d with
            | Workspace_memory_ledger.Claim_member id -> id
            | Workspace_memory_ledger.Conflict_member id -> id
            | Workspace_memory_ledger.Excluded reason -> reason)
      ]

let workspace_memory_ledger_fact_typ =
  Schema.obj "WorkspaceMemoryLedgerFact"
    ~fields:
      [ Schema.field "disposition"
          ~typ:(Schema.non_null workspace_memory_ledger_disposition_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Workspace_memory_ledger_view.fact_row) ->
            f.disposition)
      ; Schema.field "currentClaim"
          ~typ:Schema.string
          ~args:Arg.[]
          ~doc:"The claim the fact's Keeper store holds now, when it holds one."
          ~resolve:(fun _ (f : Workspace_memory_ledger_view.fact_row) ->
            f.current_claim)
      ; Schema.field "sourceState"
          ~typ:(Schema.non_null workspace_memory_ledger_source_state_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (f : Workspace_memory_ledger_view.fact_row) ->
            f.source_state)
      ]

let workspace_memory_ledger_typ =
  Schema.obj "WorkspaceMemoryLedger"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null workspace_memory_ledger_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            workspace_memory_ledger_status_word v)
      ; Schema.field "ledgerSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> None
            | Workspace_memory_ledger_view.Ledger_available { ledger_sha256; _ }
              -> Some ledger_sha256)
      ; Schema.field "claims"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> []
            | Workspace_memory_ledger_view.Ledger_available { ledger; _ } ->
                Workspace_memory_ledger.claims ledger)
      ; Schema.field "conflicts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> []
            | Workspace_memory_ledger_view.Ledger_available { ledger; _ } ->
                Workspace_memory_ledger.conflicts ledger)
      ; Schema.field "facts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_fact_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_ledger_view.view) ->
            match v with
            | Workspace_memory_ledger_view.Ledger_missing -> []
            | Workspace_memory_ledger_view.Ledger_available { facts; _ } -> facts)
      ]

(* What each Keeper's two memory stores hold now, read store by store. A store
   with no file is its own answer, a store that could not be read carries why,
   and one that was read carries its revision and how many facts it holds. The
   Keeper inventory can fail as a whole, which leaves no Keeper rows. *)
type workspace_memory_context_store =
  | Context_store_missing
  | Context_store_unavailable of string
  | Context_store_available of { revision : int; fact_count : int }

let workspace_memory_context_store_missing_typ =
  Schema.obj "WorkspaceMemoryContextStoreMissing"
    ~fields:
      [ Schema.field "missing"
          ~typ:(Schema.non_null Schema.bool)
          ~args:Arg.[]
          ~doc:"Always true: the store has no file, which reads as empty state."
          ~resolve:(fun _ () -> true)
      ]

let workspace_memory_context_store_unavailable_typ =
  Schema.obj "WorkspaceMemoryContextStoreUnavailable"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let workspace_memory_context_store_available_typ =
  Schema.obj "WorkspaceMemoryContextStoreAvailable"
    ~fields:
      [ Schema.field "revision"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((revision, _) : int * int) -> revision)
      ; Schema.field "factCount"
          ~typ:(Schema.non_null Schema.int)
          ~args:Arg.[]
          ~resolve:(fun _ ((_, fact_count) : int * int) -> fact_count)
      ]

let workspace_memory_context_store_typ :
    (Graphql_request_context.ctx, [ `WorkspaceMemoryContextStore ]) Schema.abstract_typ =
  Schema.union "WorkspaceMemoryContextStore"

let context_store_as_missing =
  Schema.add_type workspace_memory_context_store_typ
    workspace_memory_context_store_missing_typ

let context_store_as_unavailable =
  Schema.add_type workspace_memory_context_store_typ
    workspace_memory_context_store_unavailable_typ

let context_store_as_available =
  Schema.add_type workspace_memory_context_store_typ
    workspace_memory_context_store_available_typ

let wrap_workspace_memory_context_store = function
  | Context_store_missing -> context_store_as_missing ()
  | Context_store_unavailable detail -> context_store_as_unavailable detail
  | Context_store_available { revision; fact_count } ->
      context_store_as_available (revision, fact_count)

let workspace_memory_context_store_of_observation ~revision ~fact_count =
  function
  | Workspace_memory_context.Missing -> Context_store_missing
  | Workspace_memory_context.Unavailable detail ->
      Context_store_unavailable detail
  | Workspace_memory_context.Available snapshot ->
      Context_store_available
        { revision = revision snapshot; fact_count = fact_count snapshot }

let workspace_memory_context_keeper_typ =
  Schema.obj "WorkspaceMemoryContextKeeper"
    ~fields:
      [ Schema.field "keeperId"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Workspace_memory_context.keeper) -> k.keeper_id)
      ; Schema.field "ordinary"
          ~typ:(Schema.non_null workspace_memory_context_store_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Workspace_memory_context.keeper) ->
            wrap_workspace_memory_context_store
              (workspace_memory_context_store_of_observation
                 ~revision:(fun (s : Keeper_memory_os_current.t) -> s.revision)
                 ~fact_count:(fun (s : Keeper_memory_os_current.t) ->
                   List.length s.facts)
                 k.ordinary))
      ; Schema.field "sourceBound"
          ~typ:(Schema.non_null workspace_memory_context_store_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (k : Workspace_memory_context.keeper) ->
            wrap_workspace_memory_context_store
              (workspace_memory_context_store_of_observation
                 ~revision:(fun (s : Keeper_memory_source_current.t) ->
                   s.revision)
                 ~fact_count:(fun (s : Keeper_memory_source_current.t) ->
                   List.length s.facts)
                 k.source_bound))
      ]

let workspace_memory_context_discovered_typ =
  Schema.obj "WorkspaceMemoryContextDiscovered"
    ~fields:
      [ Schema.field "keepers"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_context_keeper_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (keepers : Workspace_memory_context.keeper list) ->
            keepers)
      ]

let workspace_memory_context_discovery_failed_typ =
  Schema.obj "WorkspaceMemoryContextDiscoveryFailed"
    ~fields:
      [ Schema.field "detail"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~resolve:(fun _ detail -> detail)
      ]

let workspace_memory_context_discovery_typ :
    (Graphql_request_context.ctx, [ `WorkspaceMemoryContextDiscovery ]) Schema.abstract_typ =
  Schema.union "WorkspaceMemoryContextDiscovery"

let context_discovery_as_discovered =
  Schema.add_type workspace_memory_context_discovery_typ
    workspace_memory_context_discovered_typ

let context_discovery_as_failed =
  Schema.add_type workspace_memory_context_discovery_typ
    workspace_memory_context_discovery_failed_typ

let workspace_memory_context_typ =
  Schema.obj "WorkspaceMemoryContext"
    ~fields:
      [ Schema.field "generatedAt"
          ~typ:(Schema.non_null Schema.float)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_context.view) -> v.generated_at)
      ; Schema.field "discovery"
          ~typ:(Schema.non_null workspace_memory_context_discovery_typ)
          ~args:Arg.[]
          ~resolve:(fun _ (v : Workspace_memory_context.view) ->
            match v.discovery with
            | Ok keepers -> context_discovery_as_discovered keepers
            | Error detail -> context_discovery_as_failed detail)
      ]
