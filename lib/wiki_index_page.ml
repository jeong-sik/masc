(* The wiki index, read for the dashboard route [GET /api/v1/wiki] and the
   GraphQL field [Query.wikiIndex]. Both answer from {!read}, so the two cannot
   count, filter or order the same wiki differently. *)

open Wiki_pages

type sort_order =
  | Sort_title
  | Sort_updated
  | Sort_rank

let sort_order_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "title" -> Some Sort_title
  | "updated" -> Some Sort_updated
  | "rank" -> Some Sort_rank
  | _ -> None
;;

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

type lint =
  { total_findings : int
  ; counts : (Wiki_lint.kind * int) list
  ; log_hole_suppressed : bool
  ; orphans : string list
  ; duplicate_title_candidates : Wiki_lint_page.duplicate_title_candidate list
  ; findings : Wiki_lint.finding list
  }

type t =
  { pages_total : int
  ; pages_readable : int
  ; pages_unreadable : int
  ; pages : page_row list
  ; unreadable_pages : unreadable_page list
  ; tags : (string * int) list
  ; sources : (string * int) list
  ; lint : lint
  }

type error = Unavailable of string

let read ?tag ?source ?(sort = Sort_title) ~base_path () =
  (* The log is read before the pages, as {!Tool_wiki} does. *)
  match Wiki_lint_page.analyse ~base_path with
  | Error msg -> Error (Unavailable msg)
  | Ok { Wiki_lint_page.loaded = pages; graph; log; all_findings = findings } ->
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
    let duplicates =
      readable
      |> List.map (fun (p : readable_page) -> p.slug, (p.fm.title :> string))
      |> Wiki_lint_page.detect_duplicate_titles
    in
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
    let filtered =
      readable
      |> List.filter (fun (p : readable_page) ->
           let tag_ok =
             match tag with
             | None -> true
             | Some wanted ->
               let wanted_lc = String.lowercase_ascii wanted in
               List.exists
                 (fun (t : Wiki_page.Tag.t) ->
                    String.equal (String.lowercase_ascii (t :> string)) wanted_lc)
                 p.fm.tags
           in
           let source_ok =
             match source with
             | None -> true
             | Some wanted -> p.fm.source = wanted
           in
           tag_ok && source_ok)
    in
    let sorted =
      match sort with
      | Sort_title ->
        List.sort
          (fun (a : readable_page) (b : readable_page) ->
             String.compare
               (String.lowercase_ascii (a.fm.title :> string))
               (String.lowercase_ascii (b.fm.title :> string)))
          filtered
      | Sort_updated ->
        List.sort
          (fun (a : readable_page) (b : readable_page) ->
             let c = String.compare b.updated a.updated in
             if c <> 0 then c else String.compare a.slug b.slug)
          filtered
      | Sort_rank ->
        List.sort
          (fun (a : readable_page) (b : readable_page) ->
             let c =
               Int.compare
                 (Wiki_graph.incoming graph b.slug)
                 (Wiki_graph.incoming graph a.slug)
             in
             if c <> 0 then c else String.compare a.slug b.slug)
          filtered
    in
    let page_rows =
      List.map
        (fun (p : readable_page) ->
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
           })
        sorted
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
    let orphans =
      List.filter_map
        (function
          | Wiki_lint.Orphan { page } | Wiki_lint.Orphan_unconfirmed { page } -> Some page
          | Wiki_lint.Broken_link _
          | Wiki_lint.Unsupported_link _
          | Wiki_lint.Broken_media_embed _
          | Wiki_lint.Broken_wiki_embed _
          | Wiki_lint.Broken_artifact_embed _
          | Wiki_lint.Invalid_embed _
          | Wiki_lint.Unsupported_embed _
          | Wiki_lint.Missing_sources _
          | Wiki_lint.Hearsay_only _
          | Wiki_lint.Unreadable_page _
          | Wiki_lint.Revision_log_gap _
          | Wiki_lint.Revision_log_hole _ -> None)
        findings
    in
    Ok
      { pages_total = List.length pages
      ; pages_readable = List.length readable
      ; pages_unreadable = List.length unreadable
      ; pages = page_rows
      ; unreadable_pages = unreadable
      ; tags
      ; sources
      ; lint =
          { total_findings = List.length findings
          ; counts = Wiki_lint.counts findings
          ; log_hole_suppressed = Wiki_lint.log_hole_suppressed log
          ; orphans
          ; duplicate_title_candidates = duplicates
          ; findings
          }
      }
;;

let page_row_to_json (r : page_row) =
  `Assoc
    [ "slug", `String r.slug
    ; "file", `String r.file
    ; "title", `String r.title
    ; "summary", `String r.summary
    ; "source", `String (Wiki_page.source_to_string r.source)
    ; "author", `String r.author
    ; "created", `String r.created
    ; "updated", `String r.updated
    ; "revision", `Int r.revision
    ; "tags", `List (List.map (fun t -> `String t) r.tags)
    ; "backlink_count", `Int r.backlink_count
    ; "outgoing_link_count", `Int r.outgoing_link_count
    ; "sources_count", `Int r.sources_count
    ; "hearsay_count", `Int r.hearsay_count
    ; "sha256", `String r.sha256
    ]
;;

let to_json t =
  `Assoc
    [ "pages_total", `Int t.pages_total
    ; "pages_readable", `Int t.pages_readable
    ; "pages_unreadable", `Int t.pages_unreadable
    ; "pages", `List (List.map page_row_to_json t.pages)
    ; ( "unreadable_pages"
      , `List
          (List.map
             (fun (u : unreadable_page) ->
                `Assoc [ "file", `String u.file; "reason", `String u.reason ])
             t.unreadable_pages) )
    ; "tags", `List (List.map (fun (k, v) -> `Assoc [ "tag", `String k; "count", `Int v ]) t.tags)
    ; "sources", `Assoc (List.map (fun (k, v) -> k, `Int v) t.sources)
    ; ( "lint"
      , `Assoc
          [ "total_findings", `Int t.lint.total_findings
          ; ( "counts"
            , `Assoc
                (( "duplicate_title_candidates"
                 , `Int (List.length t.lint.duplicate_title_candidates) )
                 :: List.map
                      (fun (k, v) -> Wiki_lint.kind_to_string k, `Int v)
                      t.lint.counts) )
          ; "log_hole_suppressed", `Bool t.lint.log_hole_suppressed
          ; "orphans", `List (List.map (fun p -> `String p) t.lint.orphans)
          ; ( "duplicate_title_candidates"
            , `List
                (List.map
                   Wiki_lint_page.duplicate_candidate_to_json
                   t.lint.duplicate_title_candidates) )
          ; "findings", `List (List.map Wiki_lint_page.finding_to_json t.lint.findings)
          ] )
    ]
;;
