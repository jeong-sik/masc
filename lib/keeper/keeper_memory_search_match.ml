module Int_map = Map.Make (Int)
module Names = Set.Make (String)

type coverage = Complete | Index_unavailable

type 'a t =
  { whole : 'a list
  ; all_terms : 'a list
  ; fragments : 'a list
  ; coverage : coverage
  }

let items result = result.whole @ result.all_terms @ result.fragments

let combine left right =
  match left, right with
  | Complete, Complete -> Complete
  | Index_unavailable, _ | Complete, Index_unavailable -> Index_unavailable

let last_ranking_failure = Atomic.make None

let select ?file_path_of ~rank ~claim_of ~query items =
  let complete whole = { whole; all_terms = []; fragments = []; coverage = Complete } in
  if String.equal query "" || List.is_empty items then complete items
  else
    (* Every claim is read for the query, and most are read again for its
       words. *)
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
    let names_file item matches = match file_path_of with
      | None -> false
      | Some path_of ->
        match path_of item with
        | None -> false
        | Some path -> matches path || matches (Filename.basename path) in
    let whole, rest =
      List.mapi (fun position item -> position, item) items
      |> List.partition (fun (_, item) ->
        String_util.contains_query_term_ci (claim_of item) query || names_file item (String.equal query)) in
    match rest with
    | [] -> complete items
    | _ :: _ ->
      let terms = String_util.query_tokens query in
      let names = match file_path_of with None -> Names.empty | Some _ -> Names.of_list terms in
      let locator item = names_file item (fun name -> Names.mem name names) in
      let whole = List.map snd whole in
      let grouped coverage ranked =
        let covers item =
          let holds term =
            String_util.contains_query_term_ci (claim_of item) term
            || names_file item (String.equal term)
          in
          List.for_all holds terms
        in
        let all_terms, fragments = List.partition covers ranked in
        { whole; all_terms; fragments; coverage }
      in
      match rank () with
      | Error error ->
        let failure = Some error in
        if Atomic.exchange last_ranking_failure failure <> failure then
          Log.Keeper.warn "keeper_memory_search has partial index coverage: %s"
            (Keeper_memory_search_index.error_to_string error);
        let fragments = List.filter_map (fun (_, item) ->
          if locator item || List.exists (String_util.contains_query_term_ci (claim_of item)) terms
          then Some item else None) rest in
        grouped Index_unavailable fragments
      | Ok ranked ->
        let previous = Atomic.get last_ranking_failure in
        if Option.is_some previous then
          ignore (Atomic.compare_and_set last_ranking_failure previous None);
        let scores = Int_map.of_list ranked in
        let score (position, _) = Int_map.find_opt position scores in
        let best_first a b = match score a, score b with
          | Some x, Some y -> Float.compare x y
          | Some _, None -> -1 | None, Some _ -> 1 | None, None -> 0 in
        let fragments =
          List.filter (fun ((_, item) as entry) ->
            Option.is_some (score entry) || locator item
            || (terms <> [] && List.for_all (String_util.contains_query_term_ci (claim_of item)) terms)) rest
          |> List.stable_sort best_first |> List.map snd in
        grouped Complete fragments

let search ?file_path_of ~claim_of ~query items =
  select ?file_path_of
    ~rank:(fun () -> Keeper_memory_search_index.rank_by ~query ~claim_of items)
    ~claim_of ~query items
