module Names = Set.Make (String)

type coverage = Complete | Index_unavailable
type reason = Unfiltered | Whole_query | All_terms | Query_terms | Index_only

let reason_to_string = function
  | Unfiltered -> "unfiltered"
  | Whole_query -> "whole_query"
  | All_terms -> "all_terms"
  | Query_terms -> "query_terms"
  | Index_only -> "index_only"
;;

let covers_all_terms = function
  | Whole_query | All_terms -> true
  | Query_terms | Index_only | Unfiltered -> false
;;

type 'a t =
  { hits : ('a * reason) list
  ; coverage : coverage
  }

let items result = List.map fst result.hits

let combine left right =
  match left, right with
  | Complete, Complete -> Complete
  | Index_unavailable, _ | Complete, Index_unavailable -> Index_unavailable

let last_ranking_failure = Atomic.make None

let select ?file_path_of ~rank ~claim_of ~query items =
  if String.equal query "" || List.is_empty items
  then { hits = List.map (fun item -> item, Unfiltered) items; coverage = Complete }
  else
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
    let terms = String_util.query_tokens query in
    let names = match file_path_of with None -> Names.empty | Some _ -> Names.of_list terms in
    let names_file item matches = match file_path_of with
      | None -> false
      | Some path_of ->
        match path_of item with
        | None -> false
        | Some path -> matches path || matches (Filename.basename path) in
    let direct item = names_file item (String.equal query) in
    let locator item = names_file item (fun name -> Names.mem name names) in
    let explain item =
      let claim = claim_of item in
      let holds term =
        String_util.Memory_term.contains_ci claim term || names_file item (String.equal term)
      in
      let reason =
        if direct item || String_util.Memory_term.contains_ci claim query then Whole_query
        else if terms <> [] && List.for_all holds terms then All_terms
        else if List.exists holds terms then Query_terms
        else Index_only
      in
      item, reason
    in
    match rank () with
    | Error error ->
      let failure = Some error in
      if Atomic.exchange last_ranking_failure failure <> failure then
        Log.Keeper.warn "keeper_memory_search has partial index coverage: %s"
          (Keeper_memory_search_index.error_to_string error);
      let hits = List.filter_map (fun item ->
        if direct item || locator item || List.exists (String_util.Memory_term.contains_ci (claim_of item)) terms
        then Some (explain item) else None) items in
      { hits; coverage = Index_unavailable }
    | Ok ranked ->
      let previous = Atomic.get last_ranking_failure in
      if Option.is_some previous then
        ignore (Atomic.compare_and_set last_ranking_failure previous None);
      let rows = Array.of_list items in
      (* An entire path or basename addresses a file. For ordinary text the
         index alone establishes membership and order, including ties. *)
      let hits = match file_path_of with
        | None -> List.map (fun (i, _) -> explain rows.(i)) ranked
        | Some _ ->
          let seen = Array.make (Array.length rows) false in
          let scored = List.filter_map (fun (i, _) ->
            seen.(i) <- true;
            let item = rows.(i) in
            if direct item then None else Some (explain item)) ranked in
          let addressed, named, _ =
            Array.fold_left (fun (addressed, named, i) item ->
              if direct item then explain item :: addressed, named, i + 1
              else if not seen.(i) && locator item then addressed, explain item :: named, i + 1
              else addressed, named, i + 1) ([], [], 0) rows
          in
          List.rev_append addressed (scored @ List.rev named)
      in
      { hits; coverage = Complete }
;;

let search ?file_path_of ~claim_of ~query items =
  select ?file_path_of
    ~rank:(fun () -> Keeper_memory_search_index.rank_by ~query ~claim_of items)
    ~claim_of ~query items
