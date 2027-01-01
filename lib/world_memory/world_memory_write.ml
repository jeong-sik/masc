open Result.Syntax
open World_memory_types

module Name = Keeper_id.Keeper_name

let event ~now ~actor =
  if not (Float.is_finite now) then Error "world event time must be finite"
  else if not (String.is_valid_utf_8 actor) then Error "world event actor must be UTF-8"
  else Ok ()
;;

let proposers provenance =
  let rec loop = function
    | [] -> Ok ()
    | (proposal : proposal) :: rest ->
      let* (_ : Name.t) = Name.of_string proposal.keeper_id in
      loop rest
  in
  loop (proposals_of_provenance provenance)
;;

type content =
  { scope : scope
  ; claim : string
  ; facets : string list
  }

let content ~proposer ~redaction ~scope ~claim ~facets =
  let* scope = scope_of_string scope in
  let* () =
    match proposer, private_scope_owner scope with
    | Some keeper, Some owner when not (String.equal owner (Name.to_string keeper)) ->
      Error
        (Printf.sprintf "keeper %s cannot promote into private scope %s"
           (Name.to_string keeper) (scope_to_string scope))
    | Some _, _ | None, _ -> Ok ()
  in
  let* facets = validate_facets facets in
  let* claim = validate_claim (Keeper_secret_redaction.redact_text redaction claim) in
  if String.is_valid_utf_8 claim && String.is_valid_utf_8 (scope_to_string scope)
  then Ok { scope; claim; facets }
  else Error "world fact scope and claim must be UTF-8"
;;

type fact =
  { content : content
  ; provenance : provenance
  }

let fact ~scope ~claim ~facets ~provenance =
  let* content =
    content ~scope ~claim ~facets ~proposer:None ~redaction:Keeper_secret_redaction.empty
  in
  let* () = validate_provenance provenance in
  Ok { content; provenance }
;;

type promotion =
  { content : content
  ; category : Keeper_memory_os_types.category
  ; source_fact_ids : string list
  ; replaces : string list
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

let promotions ~keeper ~redaction items =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | (item : Librarian_lifecycle.world_promotion) :: rest ->
      let* content =
        content ~proposer:(Some keeper) ~redaction
          ~scope:item.scope ~claim:item.claim ~facets:item.facets
      in
      let receipt = promotion_receipt item in
      let source_fact_ids = List.sort_uniq String.compare item.source_fact_ids in
      loop
        ({ content; category = item.category; source_fact_ids; replaces = item.replaces; receipt }
         :: acc)
        rest
  in
  match items with
  | [] -> Error "a world promotion batch requires a proposal"
  | _ :: _ -> loop [] items
;;

(* One proposal is one proof, even if it used several threads. Counting
   distinct threads across both Keepers would accept {A, B} and {A}. *)
let rec independently_supported = function
  | [] -> false
  | (first : proposal) :: rest ->
    List.exists (fun (other : proposal) ->
      List.exists (fun roots ->
        List.exists (World_memory_origins.disjoint roots) other.board_threads)
        first.board_threads) rest
    || independently_supported rest
;;

let reached provenance ~corroborated =
  match provenance with
  | Proposed_by_keepers proposals ->
    if independently_supported proposals then Canonical else Consolidated
  | Proposed_by _ -> if corroborated then Consolidated else Working
;;
