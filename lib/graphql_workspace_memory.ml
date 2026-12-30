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

module View = Workspace_memory_ledger_view
module Ledger = Workspace_memory_ledger

(* Per GraphQL request. Only the complete, unfiltered inventory ever goes in
   the shared cache. A proposal can use a complete hit or just the visible
   classification, without opening all Keepers on a miss. *)
type ledger_read =
  { visible : Ledger.t option Lazy.t
  ; full : View.view Lazy.t
  }

let classification = function
  | View.Ledger_missing -> None
  | Ledger_available { ledger; _ } -> Some ledger
;;

let complete = function
  | View.Ledger_missing -> true
  | Ledger_available { source_resolution = Sources_unavailable _; _ } -> false
  | Ledger_available { source_resolution = Sources_resolved; facts; _ } ->
    List.for_all (fun (row : View.fact_row) ->
      match row.source_state with
      | Source_present | Source_absent -> true
      | Source_unavailable -> false) facts
;;

let publish ~base_path ~start_gen ~started view =
  if complete view then (
    let entry = { wm_cached_at = started
                ; wm_entry_id = Graphql_request_context.next_backing_entry_id ()
                ; wm_value = view } in
    let now = Time_compat.now () in
    ignore (atomic_update_workspace_memory_cache_committed workspace_memory_ledger_cache (fun state ->
      if state.wmc_gen <> start_gen then None
      else match StringMap.find_opt base_path state.wmc_entries with
        | Some newer when is_workspace_memory_entry_live ~now newer && newer.wm_cached_at > started -> None
        | Some _ | None ->
          Some { state with wmc_entries =
            insert_bounded_workspace_memory_cache ~now base_path entry state.wmc_entries }))
  )
;;

let resolved ~reads_keeper view =
  let full = View.for_reader ~reads_keeper view in
  { visible = Lazy.from_val (classification full); full = Lazy.from_val full }
;;

(* Plan the read before the first child runs. In a mixed selection the
   proposal must use the same inventory even if it is resolved first.
   This only chooses when to force [full]. GraphQL still controls field
   execution and each field still applies its own permission checks. *)
let inventory_requested (info : _ Schema.resolve_info) =
  let module P = Graphql_parser in
  let included (directive : P.directive) =
    let condition expected =
      match List.assoc_opt "if" directive.arguments with
      | Some (`Variable name) -> Schema.StringMap.find name info.variables = Some (`Bool expected)
      | value -> value = Some (`Bool expected)
    in
    match directive.name with
    | "include" -> condition true
    | "skip" -> condition false
    | _ -> false
  in
  let active = List.for_all included in
  (* A fragment may be reached many times, sometimes through a skipped
     spread. Traverse each active fragment at most once at this level. *)
  let remaining = ref info.fragments in
  let rec selected = function
    | P.Field field ->
      (match field.name with
       | "claims" | "conflicts" | "facts" -> active field.directives
       | _ -> false)
    | P.InlineFragment fragment ->
      (fragment.type_condition = None || fragment.type_condition = Some "WorkspaceMemoryLedger")
      && active fragment.directives && List.exists selected fragment.selection_set
    | P.FragmentSpread spread ->
      active spread.directives
      && (match Schema.StringMap.find spread.name !remaining with
          | Some fragment when String.equal fragment.type_condition "WorkspaceMemoryLedger" ->
            remaining := Schema.StringMap.remove spread.name !remaining;
            List.exists selected fragment.selection_set
          | None | Some _ -> false)
  in
  List.exists selected info.field.selection_set
;;

let ledger_read ~info ~base_path ~reads_keeper =
  let state = Atomic.get workspace_memory_ledger_cache in
  let now = Time_compat.now () in
  match StringMap.find_opt base_path state.wmc_entries with
  | Some entry when is_workspace_memory_entry_live ~now entry ->
    Ok (resolved ~reads_keeper entry.wm_value)
  | None | Some _ ->
    let open Result.Syntax in
    let start_gen = state.wmc_gen and started = now in
    let+ captured = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__
      (fun () -> View.capture ~base_path) in
    match View.classifications captured with
    | None ->
      publish ~base_path ~start_gen ~started View.Ledger_missing;
      resolved ~reads_keeper View.Ledger_missing
    | Some ledger ->
      let full = lazy (
        let whole = Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          let view = View.resolve ~base_path captured in
          publish ~base_path ~start_gen ~started view;
          view)
        in
        View.for_reader ~reads_keeper whole)
      in
      if inventory_requested info then ignore (Lazy.force full);
      let visible = lazy (
        if Lazy.is_val full then classification (Lazy.force full)
        else Some (Ledger.for_reader ~reads_keeper ledger))
      in
      { visible; full }
;;

(* The shared World Memory ledger the Curator writes. A missing ledger is a
   status, not an error; a corrupt one fails the read. Claims and conflicts are
   both an id with a text, so they share one row type. *)
type workspace_memory_ledger_status_word =
  | Ledger_status_missing
  | Ledger_status_available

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

let workspace_memory_ledger_entry_typ =
  Schema.obj "WorkspaceMemoryLedgerEntry"
    ~fields:
      [ Schema.field "id"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:"The claim id or the conflict id."
          ~resolve:(fun _ (e : Workspace_memory_ledger_view.entry) -> e.id)
      ; Schema.field "text"
          ~typ:(Schema.non_null Schema.string)
          ~args:Arg.[]
          ~doc:"The claim, or the conflict description."
          ~resolve:(fun _ (e : Workspace_memory_ledger_view.entry) -> e.text)
      ; Schema.field "members"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null workspace_memory_ledger_fact_typ)))
          ~args:Arg.[]
          ~doc:"The member facts of this classification, with the current state of each source."
          ~resolve:(fun _ (e : Workspace_memory_ledger_view.entry) -> e.members)
      ]

module Sources = World_memory_proposal_view

let world_memory_proposer_typ =
  Schema.obj "WorldMemoryProposer"
    ~fields:
      [ Schema.field "keeperId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
          ~resolve:(fun _ (p : Sources.proposer) -> p.keeper_id)
      ; Schema.field "complete" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
          ~doc:"Every source has a visible ledger entry. A store may still lack the text."
          ~resolve:(fun _ (p : Sources.proposer) -> p.complete)
      ; Schema.field "members"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null workspace_memory_ledger_fact_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (p : Sources.proposer) -> p.members)
      ]

let world_memory_proposal_typ =
  Schema.obj "WorldMemoryProposal"
    ~fields:
      [ Schema.field "factId" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
          ~resolve:(fun _ (r : Sources.comparison) -> r.fact_id)
      ; Schema.field "revision" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
          ~resolve:(fun _ (r : Sources.comparison) -> r.revision)
      ; Schema.field "commonClaim" ~typ:Schema.string ~args:Arg.[]
          ~doc:"The ledger statement when every proposer's sources name the same claim."
          ~resolve:(fun _ (r : Sources.comparison) -> r.common_claim)
      ; Schema.field "proposers"
          ~typ:(Schema.non_null (Schema.list (Schema.non_null world_memory_proposer_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ (r : Sources.comparison) -> r.proposers)
      ]

(* The parent supplies the same reader's filtered ledger as the entries
   above. Only this field also reads the current World revision. *)
let world_proposal_field =
  Schema.io_field "worldProposal"
    ~typ:world_memory_proposal_typ
    ~args:Arg.[ arg "factId" ~typ:(non_null string); arg "revision" ~typ:(non_null int) ]
    ~resolve:(fun info view fact_id revision ->
      match Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"worldMemory" with
      | Error msg -> Error msg
      | Ok live ->
        let base_path = live.Graphql_request_context.workspace_config.base_path in
        let reads_keeper = live.Graphql_request_context.sources.reads_keeper in
        let sources =
          if Lazy.is_val view.full then Sources.Resolved (Lazy.force view.full)
          else Sources.Classified (Lazy.force view.visible)
        in
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Sources.read ~reads_keeper ~base_path ~fact_id ~revision sources)
        |> Result.map_error (fun err -> Gql_field_error.Failed (World_memory_db.error_to_string err)))

let workspace_memory_ledger_typ =
  Schema.obj "WorkspaceMemoryLedger"
    ~fields:
      [ Schema.field "status"
          ~typ:(Schema.non_null workspace_memory_ledger_status_typ)
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            match Lazy.force view.visible with
            | None -> Ledger_status_missing
            | Some _ -> Ledger_status_available)
      ; Schema.field "ledgerSha256"
          ~typ:Schema.string
          ~args:Arg.[]
          ~resolve:(fun _ view -> Option.map Ledger.sha256 (Lazy.force view.visible))
      ; Schema.field "claims"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view -> View.entries Claim (Lazy.force view.full))
      ; Schema.field "conflicts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_entry_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view -> View.entries Conflict (Lazy.force view.full))
      ; Schema.field "facts"
          ~typ:
            (Schema.non_null
               (Schema.list (Schema.non_null workspace_memory_ledger_fact_typ)))
          ~args:Arg.[]
          ~resolve:(fun _ view ->
            match Lazy.force view.full with
            | View.Ledger_missing -> []
            | Ledger_available { facts; _ } -> facts)
      ; world_proposal_field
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
  | Workspace_memory_context.Unavailable { detail; _ } ->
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
