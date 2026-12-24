type snippet =
  { line : int
  ; text : string
  }

type hit =
  { page : Wiki_pages.readable_page
  ; tier : Wiki_rank.tier
  ; score : float
  ; snippets : snippet list
  }

type t =
  { query : string
  ; limit : int
  ; hits : hit list
  }

type error = Blank_query

let default_limit = 30
let max_limit = 100
let max_snippets = 3
let snippet_max_bytes = 200

let extract_snippets ~query body =
  let lines = String.split_on_char '\n' body in
  let rec collect idx acc = function
    | [] -> List.rev acc
    | _ when List.length acc >= max_snippets -> List.rev acc
    | line :: rest ->
      let trimmed = String.trim line in
      let matched =
        (not (String.equal trimmed ""))
        && (String_util.contains_query_term_ci trimmed query
            || String_util.contains_all_query_terms_ci trimmed query)
      in
      let acc =
        if matched
        then (
          let clipped =
            if String.length trimmed > snippet_max_bytes
            then String_util.utf8_prefix ~max_bytes:snippet_max_bytes trimmed ^ "..."
            else trimmed
          in
          { line = idx; text = clipped } :: acc)
        else acc
      in
      collect (idx + 1) acc rest
  in
  collect 1 [] lines
;;

let search_loaded ?(limit = default_limit) ~query pages =
  let query = String.trim query in
  if String.equal query ""
  then Error Blank_query
  else (
    let limit = max 1 (min max_limit limit) in
    let searchable =
      List.map
        (fun page ->
           let text =
             match page with
             | Wiki_pages.Loaded_readable p -> Wiki_rank.search_text p.fm ~body:p.body
             | Loaded_unreadable u -> u.file
           in
           page, text)
        pages
    in
    (* A page whose header does not read is ranked by its file name, so it
       takes part in the scores of the others, but it is never a hit. It is
       dropped before the cut, or it would use up a place of [limit]. *)
    let hits =
      Wiki_rank.rank_matches ~query searchable
      |> List.filter_map (fun (page, tier, score) ->
        match page with
        | Wiki_pages.Loaded_unreadable _ -> None
        | Loaded_readable p ->
          Some { page = p; tier; score; snippets = extract_snippets ~query p.body })
      |> List.take limit
    in
    Ok { query; limit; hits })
;;
