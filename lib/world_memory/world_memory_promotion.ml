open Result.Syntax
open World_memory_types

type shared_claims = keeper_id:string -> source_fact_ids:string list -> shared_claim option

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

let common_claim ~resolve = function
  | [] -> None
  | first :: rest ->
    Option.bind (resolve first) (fun claim ->
      if List.for_all (fun source -> Option.exists (is_claim claim) (resolve source)) rest
      then Some claim
      else None)
;;

(* A fact keyed on its text, not on a shared claim. *)
let is_text_fact (fact : world_fact) =
  String.equal fact.fact_id (fact_id_of_claim ~scope:fact.scope ~claim:fact.claim)
;;

(* A World fact carries all its proposers into the new fact. Every one
   needs support for that same move, even if the wording already matches. *)
let proposed_claim ~(shared_claim : shared_claims) (fact : world_fact) =
  let resolve (p : proposal) =
    shared_claim ~keeper_id:p.keeper_id ~source_fact_ids:p.source_fact_ids
  in
  if is_private_scope fact.scope then None
  else common_claim ~resolve (proposals_of_provenance fact.provenance)
;;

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
    Log.Server.warn "world_memory join of shared claim %s dropped: its fact %s is %s"
      shared.claim_id fact_id (lifecycle_to_string stored.lifecycle);
    Ok None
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

(* Exact World identity is local to an unclassified statement. Never
   search the text displayed by an independently identified ledger claim. *)
let join_text ~promotion db ~now ~actor ~proposal ~scope ~claim ~facets ~category =
  let fact_id = fact_id_of_claim ~scope ~claim in
  let* stored = World_memory_rows.fact db ~fact_id in
  match stored with
  | Some stored when not (is_active_lifecycle stored.lifecycle) -> Ok None
  | Some stored when stored.scope <> scope || not (String.equal stored.claim claim) ->
    Error
      (World_memory_db.Invalid_state
         (Printf.sprintf "world fact %s holds another claim than the promotion of its id" fact_id))
  | Some _ | None ->
    put_joined ~promotion db ~now ~actor ~fact_id ~stored ~proposal:(Some proposal) ~folding:[]
      ~corroborated:false ~scope ~claim ~facets ~category
    |> Result.map (Option.map (fun fact -> fact, []))
;;

let apply_one db ~now ~actor ~keeper_id ~shared_claim (item : World_memory_write.promotion) =
  let { World_memory_write.scope; claim; facets } = item.content in
  let { World_memory_write.source_fact_ids; category; receipt; content = _ } = item in
  let proposal = { keeper_id; source_fact_ids } in
  let promotion = { World_memory_fact_history.keeper_id; receipt } in
  let shared =
    if is_private_scope scope then None else shared_claim ~keeper_id ~source_fact_ids
  in
  match shared with
  | Some shared ->
    let* active = World_memory_rows.facts ~include_inactive:false db in
    let folding =
      List.filter (fun (fact : world_fact) ->
        fact.scope = scope && is_text_fact fact
        && Option.exists (is_claim shared) (proposed_claim ~shared_claim fact)) active
    in
    join_shared_claim ~promotion db ~now ~actor ~proposal:(Some proposal) ~shared
      ~folding ~scope ~claim ~facets ~category
  | None ->
    join_text ~promotion db ~now ~actor ~proposal ~scope ~claim ~facets ~category
;;

let within_batch_limit items =
  let count = List.length items in
  if count <= max_promotion_batch_size
  then Ok ()
  else
    Error
      (Printf.sprintf "world promotion batch exceeds %d-item limit (%d items)"
         max_promotion_batch_size count)
;;

let apply ~base_path ~now ~keeper_id ~shared_claim items =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* items =
      World_memory_db.invalid
        (let* () = within_batch_limit items in
         let* keeper = Keeper_id.Keeper_name.of_string keeper_id in
         let redaction = Keeper_secret_redaction.snapshot ~base_path ~keeper_name:keeper_id in
         World_memory_write.promotions ~keeper ~redaction items)
    in
    let actor = "librarian:" ^ keeper_id in
    World_memory_db.write ~base_path ~now ~actor (fun db ->
      let* joined =
        each_in_order (apply_one db ~now ~actor ~keeper_id ~shared_claim) items
      in
      let facts, edges = List.split (List.filter_map Fun.id joined) in
      let+ digest, digest_changed = World_memory_digest.commit_on db ~now ~actor:curator in
      facts, List.concat edges, digest, digest_changed))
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

(* Resolve each fact once. A confirmed source belongs to one group, so
   folding a group cannot take a text fact away from another group. *)
let claims_to_fold ~shared_claim active =
  let add groups (fact : world_fact) =
    match proposed_claim ~shared_claim fact with
    | None -> groups
    | Some shared ->
      let text = is_text_fact fact in
      let own = fact_id_of_shared_claim ~scope:fact.scope ~claim_id:shared.claim_id in
      if not (text || String.equal fact.fact_id own) then groups
      else
        Claim_map.update (scope_to_string fact.scope, shared.claim_id) (fun previous ->
          let group = Option.value previous ~default:{ shared; latest = fact; earlier = [] } in
          let latest = if fact.updated_seq > group.latest.updated_seq then fact else group.latest in
          let earlier = if text then fact :: group.earlier else group.earlier in
          Some { shared; latest; earlier }) groups
  in
  List.fold_left add Claim_map.empty active |> Claim_map.bindings |> List.map snd
;;

let fold_on db ~now ~shared_claim =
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
      (Ok []) (claims_to_fold ~shared_claim active)
  in
  let+ (_ : world_digest), digest_changed = World_memory_digest.commit_on db ~now ~actor:curator in
  List.rev edges, digest_changed
;;

let fold ~base_path ~now ~shared_claim =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    World_memory_db.update ~base_path ~now ~actor:curator (fold_on ~now ~shared_claim)
    |> Result.map (Option.value ~default:([], false)))
;;
