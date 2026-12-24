(* The wiki index, read for the GraphQL field [Query.wikiIndex]. *)

open Wiki_pages

type sort_order =
  | Sort_title
  | Sort_updated
  | Sort_rank

type page_row =
  { slug : string
  ; file : string
  ; title : string
  ; summary : string
  ; source : Wiki_page.wiki_source
  ; author : string
  ; created : string
  ; updated : string
  ; revision : int
  ; tags : string list
  ; backlink_count : int
  ; outgoing_link_count : int
  ; sources_count : int
  ; hearsay_count : int
  ; sha256 : string
  }

type t =
  { pages_total : int
  ; pages_readable : int
  ; pages_unreadable : int
  ; pages : page_row list
  ; unreadable_pages : unreadable_page list
  ; tags : (string * int) list
  ; sources : (string * int) list
  ; lint : Wiki_lint_page.t
  }

type error = Unavailable of string

let page_row_of_readable graph (p : readable_page) =
  { slug = p.slug
  ; file = p.file
  ; title = (p.fm.title :> string)
  ; summary = (p.fm.summary :> string)
  ; source = p.fm.source
  ; author = (p.fm.author :> string)
  ; created = (p.fm.created :> string)
  ; updated = p.updated
  ; revision = p.fm.revision
  ; tags = List.map (fun (t : Wiki_page.Tag.t) -> (t :> string)) p.fm.tags
  ; backlink_count = Wiki_graph.incoming graph p.slug
  ; outgoing_link_count = List.length p.links
  ; sources_count = p.sources.references
  ; hearsay_count = p.sources.hearsay
  ; sha256 = p.sha256
  }

let select_pages ?tag ?source ?(sort = Sort_title) rows =
  let filtered =
    List.filter
      (fun (row : page_row) ->
         let tag_ok =
           match tag with
           | None -> true
           | Some wanted ->
             let wanted_lc = String.lowercase_ascii wanted in
             List.exists
               (fun candidate ->
                  String.equal (String.lowercase_ascii candidate) wanted_lc)
               row.tags
         in
         let source_ok =
           match source with
           | None -> true
           | Some wanted -> row.source = wanted
         in
         tag_ok && source_ok)
      rows
  in
  let by_slug a b = String.compare a.slug b.slug in
  List.sort
    (fun a b ->
       match sort with
       | Sort_title ->
         let c =
           String.compare
             (String.lowercase_ascii a.title)
             (String.lowercase_ascii b.title)
         in
         if c <> 0 then c else by_slug a b
       | Sort_updated ->
         let c = String.compare b.updated a.updated in
         if c <> 0 then c else by_slug a b
       | Sort_rank ->
         let c = Int.compare b.backlink_count a.backlink_count in
         if c <> 0 then c else by_slug a b)
    filtered

let of_analysis ~base_path ?tag ?source ?(sort = Sort_title)
    ({ Wiki_lint_page.loaded = pages; graph; log; all_findings = findings } as analysis) =
  let readable =
    List.filter_map
      (function
        | Loaded_readable p -> Some p
        | Loaded_unreadable _ -> None)
      pages
  in
  let unreadable =
    List.filter_map
      (function
        | Loaded_unreadable u -> Some u
        | Loaded_readable _ -> None)
      pages
  in
  let duplicates = Wiki_lint_page.duplicate_titles_for_analysis ~base_path analysis in
  let tag_counts = Hashtbl.create 32 in
  let source_counts = Hashtbl.create 8 in
  List.iter
    (fun p ->
       let src_key = Wiki_page.source_to_string p.fm.source in
       let prev_src =
         match Hashtbl.find_opt source_counts src_key with
         | Some n -> n
         | None -> 0
       in
       Hashtbl.replace source_counts src_key (prev_src + 1);
       List.iter
         (fun (t : Wiki_page.Tag.t) ->
            let key = (t :> string) in
            let prev =
              match Hashtbl.find_opt tag_counts key with
              | Some n -> n
              | None -> 0
            in
            Hashtbl.replace tag_counts key (prev + 1))
         p.fm.tags)
    readable;
  let page_rows =
    List.map (page_row_of_readable graph) readable
    |> select_pages ?tag ?source ~sort
  in
  let tags =
    Hashtbl.fold (fun k v acc -> (k, v) :: acc) tag_counts []
    |> List.sort (fun (ka, va) (kb, vb) ->
         let c = Int.compare vb va in
         if c <> 0 then c else String.compare ka kb)
  in
  let sources =
    Wiki_page.valid_source_strings
    |> List.map (fun k ->
         let count =
           match Hashtbl.find_opt source_counts k with
           | Some n -> n
           | None -> 0
         in
         k, count)
  in
  { pages_total = List.length pages
  ; pages_readable = List.length readable
  ; pages_unreadable = List.length unreadable
  ; pages = page_rows
  ; unreadable_pages = unreadable
  ; tags
  ; sources
  ; lint =
      { Wiki_lint_page.pages_total = List.length pages
      ; pages_unreadable = List.length unreadable
      ; log_hole_suppressed = Wiki_lint.log_hole_suppressed log
      ; log_unknown_action = log.unknown_action
      ; log_unreadable_line = log.unreadable_line
      ; counts = Wiki_lint.counts findings
      ; duplicate_title_candidates = duplicates
      ; findings
      }
  }

let read ?tag ?source ?(sort = Sort_title) ~base_path () =
  (* The log is read before the pages, as {!Tool_wiki} does. *)
  match Wiki_lint_page.analyse ~base_path with
  | Error msg -> Error (Unavailable msg)
  | Ok analysis -> Ok (of_analysis ~base_path ?tag ?source ~sort analysis)
;;
