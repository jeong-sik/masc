type tier =
  | Whole_query
  | Every_term
[@@deriving enumerate]

let tier_label = function
  | Whole_query -> "whole_query"
  | Every_term -> "every_term"
;;

type snippet =
  { line : int
  ; text : string
  }

type hit =
  { page : Wiki_pages.readable_page
  ; tier : tier
  ; score : float
  ; snippets : snippet list
  }

type t =
  { query : string
  ; limit : int
  ; hits : hit list
  }

type error =
  | Blank_query
  | Pages_unavailable of string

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

let search_text ~title ~summary ~tags ~body =
  String.concat "\n" [ title; summary; String.concat " " tags; body ]
;;

let rank_matches ~query searchable =
  let scores = Wiki_rank.scores ~query (List.map snd searchable) in
  let hits =
    List.combine searchable scores
    |> List.filter_map (fun ((page, text), score) ->
      let tier =
        if String_util.contains_query_term_ci text query
        then Some Whole_query
        else if String_util.contains_all_query_terms_ci text query
        then Some Every_term
        else None
      in
      Option.map (fun tier -> page, tier, score) tier)
  in
  let whole, every_term =
    List.partition
      (fun (_, tier, _) ->
         match tier with
         | Whole_query -> true
         | Every_term -> false)
      hits
  in
  let by_score_desc =
    List.stable_sort (fun (_, _, left) (_, _, right) -> Float.compare right left)
  in
  by_score_desc whole @ by_score_desc every_term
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
             | Wiki_pages.Loaded_readable p ->
               search_text
                 ~title:(p.fm.title :> string)
                 ~summary:(p.fm.summary :> string)
                 ~tags:(List.map (fun (t : Wiki_page.Tag.t) -> (t :> string)) p.fm.tags)
                 ~body:p.body
             | Loaded_unreadable u -> u.file
           in
           page, text)
        pages
    in
    (* A page whose header does not read is ranked by its file name, so it
       takes part in the scores of the others, but it is never a hit. It is
       dropped before the cut, or it would use up a place of [limit]. *)
    let hits =
      rank_matches ~query searchable
      |> List.filter_map (fun (page, tier, score) ->
        match page with
        | Wiki_pages.Loaded_unreadable _ -> None
        | Loaded_readable p ->
          Some { page = p; tier; score; snippets = extract_snippets ~query p.body })
      |> List.take limit
    in
    Ok { query; limit; hits })
;;

let search ?(limit = default_limit) ~base_path ~query () =
  match Wiki_pages.load ~base_path with
  | Error msg -> Error (Pages_unavailable msg)
  | Ok pages -> search_loaded ~limit ~query pages
;;

let to_json (t : t) =
  let results =
    List.map
      (fun (h : hit) ->
         let p = h.page in
         `Assoc
           [ "slug", `String p.slug
           ; "title", `String (p.fm.title :> string)
           ; "summary", `String (p.fm.summary :> string)
           ; "source", `String (Wiki_page.source_to_string p.fm.source)
           ; "updated", `String p.updated
           ; "revision", `Int p.fm.revision
           ; ( "tags"
             , `List
                 (List.map
                    (fun (t : Wiki_page.Tag.t) -> `String (t :> string))
                    p.fm.tags) )
           ; "score", `Float h.score
           ; "match_tier", `String (tier_label h.tier)
           ; ( "snippets"
             , `List
                 (List.map
                    (fun (s : snippet) ->
                       `Assoc [ "line", `Int s.line; "text", `String s.text ])
                    h.snippets) )
           ])
      t.hits
  in
  `Assoc
    [ "query", `String t.query
    ; "count", `Int (List.length results)
    ; "limit", `Int t.limit
    ; "results", `List results
    ]
;;
