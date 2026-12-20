open Result.Syntax
open World_memory_types

type content =
  { scope : scope
  ; claim : string
  ; facets : string list
  }

let content ~proposer ~redaction ~scope ~claim ~facets =
  let* scope = scope_of_string scope in
  let* () =
    match proposer, private_scope_owner scope with
    | Some keeper_id, Some owner
      when not (String.equal (Keeper_id.Keeper_name.to_string owner) keeper_id) ->
      Error
        (Printf.sprintf "keeper %s cannot promote into private scope %s"
           keeper_id (scope_to_string scope))
    | Some _, _ | None, _ -> Ok ()
  in
  let* facets = validate_facets facets in
  let* claim = validate_claim (Keeper_secret_redaction.redact_text redaction claim) in
  Ok { scope; claim; facets }
;;

type fact =
  { content : content
  ; provenance : provenance
  ; encoded_provenance : string
  }

let fact ~scope ~claim ~facets ~provenance =
  let* content =
    content ~scope ~claim ~facets ~proposer:None ~redaction:Keeper_secret_redaction.empty
  in
  let* () = validate_provenance provenance in
  let encoded_provenance = Yojson.Safe.to_string (provenance_to_json provenance) in
  Ok { content; provenance; encoded_provenance }
;;

type promotion =
  { content : content
  ; category : Keeper_memory_os_types.category
  ; source_fact_ids : string list
  ; receipt : Librarian_lifecycle.world_promotion_receipt option
  }

let promotion_receipt (promo : Librarian_lifecycle.world_promotion) =
  Option.bind promo.receipt (fun receipt ->
    match receipt.sources with
    | [] -> None
    | _ :: _ ->
      let source_ids =
        List.map (fun (source : Librarian_lifecycle.world_promotion_source) -> source.memory_id)
          receipt.sources in
      if List.equal String.equal promo.source_fact_ids source_ids then Some receipt else None)
;;

let promotions ~keeper_id ~redaction items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (item : Librarian_lifecycle.world_promotion) :: rest ->
      let* content =
        content ~proposer:(Some keeper_id) ~redaction
          ~scope:item.scope ~claim:item.claim ~facets:item.facets
      in
      let receipt = promotion_receipt item in
      let source_fact_ids = List.sort_uniq String.compare item.source_fact_ids in
      loop ({ content; category = item.category; source_fact_ids; receipt } :: acc) rest
  in
  match items with
  | [] -> Error "a world promotion batch requires a proposal"
  | _ :: _ -> loop [] items
;;

let reached provenance ~corroborated =
  match provenance with
  | Proposed_by_keepers _ -> Canonical
  | Proposed_by _ -> if corroborated then Consolidated else Working
;;
