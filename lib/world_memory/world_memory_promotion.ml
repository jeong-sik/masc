open Result.Syntax
open World_memory_types

type shared_claims = World_memory_sources.shared_claims

type update =
  | Added_only of { keeper : string }
  | Recheck

type batch_report =
  { upserted_facts : world_fact list
  ; edges_added : world_edge list
  ; digest : world_digest
  ; digest_changed : bool
  ; update : update option
  }

let curator = "world_curator"

(* A fact keeps its own facets; the others take the places that are left. *)
let union_facets ~own ~others =
  let own = List.sort_uniq String.compare own in
  let added =
    List.sort_uniq String.compare others
    |> List.filter (fun facet -> not (List.mem facet own))
    |> List.take (max 0 (max_facets_per_fact - List.length own))
  in
  List.sort_uniq String.compare (own @ added)
;;

let is_claim (a : shared_claim) (b : shared_claim) = String.equal a.claim_id b.claim_id

(* Writes one fact out of the stored one, a promotion, and the facts that fold
   into it. What is stored comes first: it keeps its category and its facets,
   and the fact never stands below itself or a fact it folds. [None], and no
   write, when nobody proposes it. *)
let put_joined ?promotion db ~now ~actor ~fact_id ~(stored : world_fact option) ~proposal ~folding
      ~corroborated ~scope ~claim ~facets ~category =
  let proposals (fact : world_fact) = proposals_of_provenance fact.provenance in
  let held = Option.fold stored ~none:[] ~some:proposals in
  match held @ Option.to_list proposal @ List.concat_map proposals folding with
  | [] -> Ok None
  | first :: rest ->
    let provenance = List.fold_left add_proposal (Proposed_by first) rest in
    let lifecycle =
      List.fold_left
        (fun lifecycle (fact : world_fact) -> stronger_lifecycle lifecycle fact.lifecycle)
        (World_memory_write.reached provenance ~corroborated)
        (Option.to_list stored @ folding)
    in
    let own, category =
      match stored with
      | None -> facets, category
      | Some stored -> union_facets ~own:stored.facets ~others:facets, stored.category
    in
    let facets =
      List.fold_left
        (fun own (fact : world_fact) -> union_facets ~own ~others:fact.facets)
        own folding
    in
    let* fact =
      World_memory_write.fact ~scope:(scope_to_string scope) ~claim ~facets ~provenance
      |> World_memory_db.invalid
    in
    World_memory_facts.put_on ?promotion db ~now ~actor ~fact_id ~category ~lifecycle fact
    |> Result.map Option.some
;;

let supersede db ~now ~by ~reason (fact : world_fact) =
  let* (_ : world_fact) =
    World_memory_facts.transition_on db ~now ~actor:curator ~fact_id:fact.fact_id
      ~to_lifecycle:Superseded ~reason
  in
  World_memory_facts.add_edge_on db ~now ~actor:curator ~from_fact_id:by
    ~to_fact_id:fact.fact_id ~kind:Supersedes ~reason
;;

let each_in_order f items =
  let+ results =
    List.fold_left
      (fun results item ->
         let* results = results in
         let+ result = f item in
         result :: results)
      (Ok []) items
  in
  List.rev results
;;

(* A promotion and the text facts whose sources the shared ledger classified
   into one claim join that claim's fact, which shows [claim]. [None] when that
   fact is terminal or nobody proposes it. *)
let join_shared_claim ?promotion db ~now ~actor ~proposal ~(shared : shared_claim) ~folding
      ~scope ~claim ~facets ~category =
  let fact_id = fact_id_of_shared_claim ~scope ~claim_id:shared.claim_id in
  let* stored = World_memory_rows.fact db ~fact_id in
  match stored with
  | Some stored when not (is_active_lifecycle stored.lifecycle) ->
    let+ page = World_memory_settlement.page_on db ~fact_id in
    (match page with
     | Some page ->
       Log.Server.info "world_memory join of shared claim %s left out: wiki page %s holds its fact %s"
         shared.claim_id page fact_id
     | None ->
       Log.Server.warn "world_memory join of shared claim %s dropped: its fact %s is %s"
         shared.claim_id fact_id (lifecycle_to_string stored.lifecycle));
    None
  | Some _ | None ->
    let* joined =
      put_joined ?promotion db ~now ~actor ~fact_id ~stored ~proposal ~folding
        ~corroborated:shared.corroborated ~scope ~claim ~facets ~category
    in
    (match joined with
     | None -> Ok None
     | Some fact ->
       let reason = "joined shared ledger claim " ^ shared.claim_id in
       let+ edges = each_in_order (supersede db ~now ~by:fact_id ~reason) folding in
       Some (fact, edges))
;;

(* A fold retired the old text identity, not every future proposal of
   those words. A replay of the same evidence stays with that old fact.
   A withdrawal without a replacement, a molt, and a text that a wiki page
   holds stay terminal. *)
let new_after_fold db (stored : world_fact) (proposal : proposal) =
  let already_proposed (old : proposal) =
    String.equal old.keeper_id proposal.keeper_id
    && List.for_all (fun id -> List.mem id old.source_fact_ids) proposal.source_fact_ids
  in
  if stored.lifecycle <> Superseded
     || List.exists already_proposed (proposals_of_provenance stored.provenance)
  then Ok false
  else
    let* edges = World_memory_rows.edges ~fact_id:stored.fact_id db in
    let replaced =
      List.exists (fun (edge : world_edge) ->
        edge.kind = Supersedes && String.equal edge.to_fact_id stored.fact_id) edges
    in
    if not replaced
    then Ok false
    else
      let+ page =
        World_memory_settlement.page_of_text db ~scope:stored.scope ~claim:stored.claim
      in
      Option.is_none page
;;

let join_text ~promotion db ~now ~actor ~(proposal : proposal) ~scope ~claim ~facets ~category =
  let fact_id = fact_id_of_claim ~scope ~claim in
  let* stored = World_memory_rows.fact db ~fact_id in
  let* fact_id, stored =
    match stored with
    | Some row when row.scope = scope && String.equal row.claim claim ->
      let* separate = new_after_fold db row proposal in
      if not separate then Ok (fact_id, stored)
      else (
        let id = fact_id_of_reproposal ~scope ~claim proposal in
        let+ previous = World_memory_rows.fact db ~fact_id:id in
        id, previous)
    | Some _ | None -> Ok (fact_id, stored)
  in
  match stored with
  | Some stored when not (is_active_lifecycle stored.lifecycle) ->
    Log.Server.info "world_memory promotion of %s not written: its fact %s is %s" proposal.keeper_id
      fact_id (lifecycle_to_string stored.lifecycle);
    Ok None
  | Some stored when stored.scope <> scope || not (String.equal stored.claim claim) ->
    Error
      (World_memory_db.Invalid_state
         (Printf.sprintf "world fact %s holds another claim than the promotion of its id" fact_id))
  | Some _ | None ->
    put_joined ~promotion db ~now ~actor ~fact_id ~stored ~proposal:(Some proposal) ~folding:[]
      ~corroborated:false ~scope ~claim ~facets ~category
    |> Result.map (Option.map (fun fact -> fact, []))
;;

(* The facts a promotion takes the place of, or [None] when one of them has
   another scope or no longer rests on this Keeper alone. The question showed
   each as such, and a Keeper may have joined it or a write may have ended it
   since. A promotion that is delivered again finds its facts ended here. *)
let to_replace db ~keeper_id ~scope ids =
  let+ stored = each_in_order (fun fact_id -> World_memory_rows.fact db ~fact_id) ids in
  let alone =
    List.filter_map
      (function
        | Some (fact : world_fact)
          when fact.scope = scope && World_memory_own_proposals.alone ~keeper_id fact ->
          Some fact
        | Some _ | None -> None)
      stored
  in
  if List.compare_lengths alone ids = 0 then Some alone else None
;;

(* The joined fact may be one of them, or may have folded one already. *)
let replace db ~now ~actor ~by facts =
  let+ edges =
    each_in_order
      (fun (fact : world_fact) ->
         let* stored = World_memory_rows.fact db ~fact_id:fact.fact_id in
         match stored with
         | Some stored
           when is_active_lifecycle stored.lifecycle && not (String.equal stored.fact_id by) ->
           supersede db ~now ~by ~reason:("replaced by " ^ actor) stored |> Result.map Option.some
         | Some _ | None -> Ok None)
      facts
  in
  List.filter_map Fun.id edges
;;

let join db ~now ~actor ~keeper_id ~shared_claim (item : World_memory_write.promotion) =
  let { World_memory_write.scope; claim; facets } = item.content in
  let { World_memory_write.source_fact_ids; category; receipt; content = _; replaces = _ } = item in
  let board_threads =
    Option.bind receipt (fun proof -> proof.board_threads) |> Option.to_list
  in
  let proposal = { keeper_id; source_fact_ids; board_threads } in
  let promotion = { World_memory_fact_history.keeper_id; receipt } in
  let shared =
    if is_private_scope scope then None else shared_claim ~keeper_id ~source_fact_ids
  in
  match shared with
  | Some shared ->
    let* active = World_memory_rows.facts ~include_inactive:false db in
    let folding =
      List.filter (fun (fact : world_fact) ->
        fact.scope = scope && World_memory_own_proposals.is_text_fact fact
        && Option.exists (is_claim shared) (World_memory_sources.proposed_claim ~shared_claim fact)) active
    in
    join_shared_claim ~promotion db ~now ~actor ~proposal:(Some proposal) ~shared
      ~folding ~scope ~claim ~facets ~category
  | None ->
    join_text ~promotion db ~now ~actor ~proposal ~scope ~claim ~facets ~category
;;

let apply_one db ~now ~actor ~keeper_id ~shared_claim (item : World_memory_write.promotion) =
  let* replaced = to_replace db ~keeper_id ~scope:item.content.scope item.replaces in
  match replaced with
  | None ->
    Log.Server.info
      "world_memory promotion of %s not written: a fact it replaces is not its alone in that scope now (%s)"
      keeper_id (String.concat " " item.replaces);
    Ok None
  | Some replaced ->
    let* joined = join db ~now ~actor ~keeper_id ~shared_claim item in
    (match joined with
     | None -> Ok None
     | Some ((fact : world_fact), folded) ->
       let+ edges = replace db ~now ~actor ~by:fact.fact_id replaced in
       Some (fact, folded @ edges))
;;

module Sequences = Set.Make (Int)

(* A no-op can return an earlier row, even the same insert twice. Account
   for every allocated sequence, not the number of inputs or the digest.
   One revision, relationship or unexplained write rules out an extension. *)
let update_of_batch ~keeper ~first ~after ~digest_changed ~edges facts =
  let written =
    List.filter (fun (fact : world_fact) -> fact.updated_seq >= first) facts
  in
  let inserted (fact : world_fact) =
    fact.created_seq = fact.updated_seq && fact.revision = 1
    && is_active_lifecycle fact.lifecycle && not (is_private_scope fact.scope)
    && keepers_of_provenance fact.provenance = [ keeper ]
  in
  let sequences =
    List.fold_left
      (fun set (fact : world_fact) -> Sequences.add fact.updated_seq set)
      Sequences.empty written
  in
  let accounted =
    List.is_empty edges && after > first
    && Sequences.cardinal sequences = after - first
    && Sequences.for_all (fun seq -> seq < after) sequences
  in
  if accounted && List.for_all inserted written then Some (Added_only { keeper })
  else if digest_changed || not (List.is_empty edges) then Some Recheck
  else if first = after && List.is_empty written then None
  else if accounted && List.for_all (fun (fact : world_fact) -> is_private_scope fact.scope) written
  then None
  else Some Recheck
;;

let apply ~base_path ~now ~keeper_id ~shared_claim items =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* items =
      World_memory_db.invalid
        (let* keeper = Keeper_id.Keeper_name.of_string keeper_id in
         let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper_id in
         World_memory_write.promotions ~keeper ~redaction items)
    in
    let actor = "librarian:" ^ keeper_id in
    World_memory_db.write ~base_path ~now ~actor (fun db ->
      let* first = World_memory_db.cursor db in
      let* joined =
        each_in_order (apply_one db ~now ~actor ~keeper_id ~shared_claim) items
      in
      let* after = World_memory_db.cursor db in
      let upserted_facts, edges = List.split (List.filter_map Fun.id joined) in
      let edges_added = List.concat edges in
      let+ digest, digest_changed = World_memory_digest.commit_on db ~now ~actor:curator in
      let update =
        update_of_batch ~keeper:keeper_id ~first ~after ~digest_changed ~edges:edges_added upserted_facts
      in
      { upserted_facts; edges_added; digest; digest_changed; update }))
;;

module Claim_map = Map.Make (struct
    type t = string * string
    let compare = Stdlib.compare
  end)

type group =
  { shared : shared_claim
  ; latest : world_fact
  ; earlier : world_fact list
  }

(* New support requires all the classifications. An existing claim owns
   its fact by ID even if the ledger has since lost a founding source. *)
let claims_to_fold ~sources active =
  let add groups ~transfer (fact : world_fact) (shared : shared_claim) =
    Claim_map.update (scope_to_string fact.scope, shared.claim_id) (fun previous ->
      let group = Option.value previous ~default:{ shared; latest = fact; earlier = [] } in
      let latest = if fact.updated_seq > group.latest.updated_seq then fact else group.latest in
      let earlier = if transfer then fact :: group.earlier else group.earlier in
      Some { shared; latest; earlier }) groups
  in
  let shared_claim = World_memory_sources.shared_claim sources in
  let owners = Hashtbl.create 64 in
  let scopes = Hashtbl.create 4 in
  let collect groups (fact : world_fact) =
    if is_private_scope fact.scope then groups
    else if World_memory_own_proposals.is_text_fact fact then (
      match World_memory_sources.proposed_claim ~shared_claim fact with
      | None -> groups
      | Some shared -> add groups ~transfer:true fact shared)
    else (
      Hashtbl.replace owners fact.fact_id fact;
      Hashtbl.replace scopes fact.scope ();
      groups)
  in
  let groups = List.fold_left collect Claim_map.empty active in
  Hashtbl.fold (fun scope () groups ->
    List.fold_left (fun groups (shared : shared_claim) ->
      let id = fact_id_of_shared_claim ~scope ~claim_id:shared.claim_id in
      match Hashtbl.find_opt owners id with
      | Some fact when fact.scope = scope -> add groups ~transfer:false fact shared
      | Some _ | None -> groups) groups (World_memory_sources.claims sources))
    scopes groups
  |> Claim_map.bindings |> List.map snd
;;

let fold_on db ~now ~sources =
  let* active = World_memory_rows.facts ~include_inactive:false db in
  let* edges =
    List.fold_left
      (fun result { shared; latest; earlier } ->
         let* edges = result in
         let+ joined =
           join_shared_claim db ~now ~actor:curator ~proposal:None ~shared ~folding:(List.rev earlier)
             ~scope:latest.scope ~claim:latest.claim ~facets:latest.facets ~category:latest.category
         in
         match joined with
         | None -> edges
         | Some ((_ : world_fact), added) -> List.rev_append added edges)
      (Ok []) (claims_to_fold ~sources active)
  in
  let+ (_ : world_digest), digest_changed = World_memory_digest.commit_on db ~now ~actor:curator in
  List.rev edges, digest_changed
;;

let fold ~base_path ~now ~sources =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    World_memory_db.update ~base_path ~now ~actor:curator (fold_on ~now ~sources)
    |> Result.map (Option.value ~default:([], false)))
;;
