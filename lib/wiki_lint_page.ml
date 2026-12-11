(* The wiki lint, read for the dashboard route [GET /api/v1/wiki/lint] and the
   GraphQL field [Query.wikiLint]. Both answer from {!read}, so the two cannot
   count or order the same wiki differently. *)

open Wiki_pages

type duplicate_title_candidate =
  { page_a : string
  ; title_a : string
  ; page_b : string
  ; title_b : string
  ; reason : string
  }

let normalize_title title =
  title
  |> String.lowercase_ascii
  |> String.to_seq
  |> Seq.map (fun ch ->
       match ch with
       | 'a' .. 'z' | '0' .. '9' -> ch
       | c when Char.code c >= 128 -> c
       | _ -> ' ')
  |> String.of_seq
  |> String.split_on_char ' '
  |> List.filter (fun s -> not (String.equal s ""))
  |> String.concat " "
;;

module String_set = Set.Make (String)

let token_set text =
  Wiki_rank.terms text |> List.fold_left (fun acc t -> String_set.add t acc) String_set.empty
;;

let jaccard a b =
  let inter = String_set.cardinal (String_set.inter a b) in
  let union = String_set.cardinal (String_set.union a b) in
  if union = 0 then 0.0 else float_of_int inter /. float_of_int union
;;

let detect_duplicate_titles pairs =
  let sorted =
    List.sort (fun (pa, _) (pb, _) -> String.compare pa pb) pairs
    |> List.map (fun (slug, title) -> slug, title, normalize_title title, token_set title)
  in
  let rec walk acc = function
    | [] -> List.rev acc
    | (pa, ta, na, sa) :: rest ->
      let acc =
        List.fold_left
          (fun acc (pb, tb, nb, sb) ->
             if (not (String.equal na "")) && String.equal na nb
             then
               { page_a = pa
               ; title_a = ta
               ; page_b = pb
               ; title_b = tb
               ; reason = "exact_normalized_title"
               }
               :: acc
             else if
               String_set.cardinal sa >= 2
               && String_set.cardinal sb >= 2
               && Float.compare (jaccard sa sb) 0.7 >= 0
             then
               { page_a = pa
               ; title_a = ta
               ; page_b = pb
               ; title_b = tb
               ; reason = "near_duplicate_title"
               }
               :: acc
             else acc)
          acc
          rest
      in
      walk acc rest
  in
  walk [] sorted
;;

let duplicate_candidate_to_json c =
  `Assoc
    [ "page_a", `String c.page_a
    ; "title_a", `String c.title_a
    ; "page_b", `String c.page_b
    ; "title_b", `String c.title_b
    ; "reason", `String c.reason
    ]
;;

let graph_of_loaded pages =
  pages
  |> List.map (function
       | Loaded_readable p ->
         Wiki_graph.Readable
           { page = p.slug
           ; links = p.links
           ; embeds = p.embeds
           ; sources = p.sources
           ; revision = p.fm.revision
           }
       | Loaded_unreadable u -> Wiki_graph.Unreadable { file = u.file; reason = u.reason })
  |> Wiki_graph.of_nodes
;;

let artifact_exists_in ~base_path id =
  Published_artifact_store.exists ~base_path ~id
  |> Result.map_error Published_artifact_store.error_message
;;

let finding_to_json finding =
  let base =
    [ "kind", `String (Wiki_lint.kind_to_string (Wiki_lint.kind_of_finding finding))
    ; "subject", `String (Wiki_lint.subject finding)
    ]
  in
  let extra =
    match finding with
    | Wiki_lint.Broken_link { page; line; target }
    | Wiki_lint.Broken_media_embed { page; line; target }
    | Wiki_lint.Broken_wiki_embed { page; line; target }
    | Wiki_lint.Broken_artifact_embed { page; line; target } ->
      [ "page", `String page; "line", `Int line; "target", `String target ]
    | Wiki_lint.Unsupported_link { page; line; form; target } ->
      [ "page", `String page
      ; "line", `Int line
      ; "form", `String form
      ; "target", `String target
      ]
    | Wiki_lint.Invalid_embed { page; line; embed_kind; target } ->
      let kind_name = Wiki_link.embed_kind_to_string embed_kind in
      [ "page", `String page
      ; "line", `Int line
      ; "form", `String kind_name
      ; "embed_kind", `String kind_name
      ; "target", `String target
      ]
    | Wiki_lint.Unsupported_embed { page; line; scheme; target } ->
      let form_field =
        if String.equal (String.trim scheme) "" then [] else [ "form", `String scheme ]
      in
      [ "page", `String page
      ; "line", `Int line
      ; "scheme", `String scheme
      ; "target", `String target
      ]
      @ form_field
    | Wiki_lint.Orphan { page } -> [ "page", `String page ]
    | Wiki_lint.Orphan_unconfirmed { page } -> [ "page", `String page ]
    | Wiki_lint.Missing_sources { page } -> [ "page", `String page ]
    | Wiki_lint.Hearsay_only { page } -> [ "page", `String page ]
    | Wiki_lint.Unreadable_page { file; reason } ->
      [ "file", `String file; "reason", `String reason ]
    | Wiki_lint.Revision_log_gap { page; log_revision; page_revision } ->
      [ "page", `String page
      ; "log_revision", `Int log_revision
      ; "page_revision", `Int page_revision
      ]
    | Wiki_lint.Revision_log_hole { page; missing } ->
      [ "page", `String page; "missing_revision", `Int missing ]
  in
  `Assoc (base @ extra)
;;

type finding_view =
  { kind : Wiki_lint.kind
  ; subject : string
  ; page : string option
  ; file : string option
  ; line : int option
  ; target : string option
  ; form : string option
  ; reason : string option
  ; log_revision : int option
  ; page_revision : int option
  ; missing_revision : int option
  }

let finding_view finding =
  let view =
    { kind = Wiki_lint.kind_of_finding finding
    ; subject = Wiki_lint.subject finding
    ; page = None
    ; file = None
    ; line = None
    ; target = None
    ; form = None
    ; reason = None
    ; log_revision = None
    ; page_revision = None
    ; missing_revision = None
    }
  in
  match finding with
  | Wiki_lint.Broken_link { page; line; target }
  | Wiki_lint.Broken_media_embed { page; line; target }
  | Wiki_lint.Broken_wiki_embed { page; line; target }
  | Wiki_lint.Broken_artifact_embed { page; line; target } ->
    { view with page = Some page; line = Some line; target = Some target }
  | Wiki_lint.Unsupported_link { page; line; form; target } ->
    { view with
      page = Some page
    ; line = Some line
    ; form = Some form
    ; target = Some target
    }
  | Wiki_lint.Invalid_embed { page; line; embed_kind; target } ->
    { view with
      page = Some page
    ; line = Some line
    ; form = Some (Wiki_link.embed_kind_to_string embed_kind)
    ; target = Some target
    }
  | Wiki_lint.Unsupported_embed { page; line; scheme; target } ->
    { view with
      page = Some page
    ; line = Some line
    ; target = Some target
    ; form = (if String.equal (String.trim scheme) "" then None else Some scheme)
    }
  | Wiki_lint.Orphan { page }
  | Wiki_lint.Orphan_unconfirmed { page }
  | Wiki_lint.Missing_sources { page }
  | Wiki_lint.Hearsay_only { page } -> { view with page = Some page }
  | Wiki_lint.Unreadable_page { file; reason } ->
    { view with file = Some file; reason = Some reason }
  | Wiki_lint.Revision_log_gap { page; log_revision; page_revision } ->
    { view with
      page = Some page
    ; log_revision = Some log_revision
    ; page_revision = Some page_revision
    }
  | Wiki_lint.Revision_log_hole { page; missing } ->
    { view with page = Some page; missing_revision = Some missing }
;;

type stored =
  { pages : loaded_page list
  ; log : Wiki_log.t
  }

type analysis =
  { loaded : loaded_page list
  ; graph : Wiki_graph.t
  ; log : Wiki_log.t
  ; all_findings : Wiki_lint.finding list
  }

let load_stored ~base_path =
  match Wiki_log_page.read_raw ~base_path with
  | Error msg -> Error msg
  | Ok (_raw, log) ->
    (match load ~base_path with
     | Error msg -> Error msg
     | Ok pages -> Ok { pages; log })
;;

let lint_stored ~base_path (stored : stored) : analysis =
  let graph = graph_of_loaded stored.pages in
  let all_findings =
    Wiki_lint.run
      ~media_exists:(Workspace_media.exists ~base_path)
      ~artifact_exists:(artifact_exists_in ~base_path)
      graph
      ~log:stored.log
  in
  { loaded = stored.pages; graph; log = stored.log; all_findings }
;;

let analyse ~base_path =
  Result.map (lint_stored ~base_path) (load_stored ~base_path)
;;

type t =
  { pages_total : int
  ; pages_unreadable : int
  ; log_hole_suppressed : bool
  ; log_unknown_action : int
  ; log_unreadable_line : int
  ; counts : (Wiki_lint.kind * int) list
  ; duplicate_title_candidates : duplicate_title_candidate list
  ; findings : Wiki_lint.finding list
  }

type error =
  | Invalid_page of string
  | Unavailable of string

let read ?page ~base_path () =
  let page_valid =
    match page with
    | None -> Ok None
    | Some raw ->
      Wiki_page_name.validate_page_name raw
      |> Result.map Option.some
      |> Result.map_error (fun err ->
           Invalid_page (Wiki_page_name.page_name_error_to_string raw err))
  in
  match page_valid with
  | Error _ as e -> e
  | Ok page_filter ->
    (match analyse ~base_path with
     | Error msg -> Error (Unavailable msg)
     | Ok { loaded = pages; log; all_findings; graph = _ } ->
       let findings =
         match page_filter with
         | None -> all_findings
         | Some slug ->
           List.filter (fun f -> String.equal (Wiki_lint.subject f) slug) all_findings
       in
       let readable =
         List.filter_map
           (function
             | Loaded_readable p -> Some p
             | Loaded_unreadable _ -> None)
           pages
       in
       let duplicates =
         readable
         |> List.map (fun (p : readable_page) -> p.slug, (p.fm.title :> string))
         |> detect_duplicate_titles
         |> List.filter (fun d ->
              match page_filter with
              | None -> true
              | Some slug ->
                String.equal d.page_a slug || String.equal d.page_b slug)
       in
       Ok
         { pages_total = List.length pages
         ; pages_unreadable = List.length pages - List.length readable
         ; log_hole_suppressed = Wiki_lint.log_hole_suppressed log
         ; log_unknown_action = log.unknown_action
         ; log_unreadable_line = log.unreadable_line
         ; counts = Wiki_lint.counts findings
         ; duplicate_title_candidates = duplicates
         ; findings
         })
;;

let to_json t =
  let counts =
    ("duplicate_title_candidates", `Int (List.length t.duplicate_title_candidates))
    :: List.map (fun (k, v) -> Wiki_lint.kind_to_string k, `Int v) t.counts
  in
  `Assoc
    [ "pages_total", `Int t.pages_total
    ; "pages_unreadable", `Int t.pages_unreadable
    ; "log_hole_suppressed", `Bool t.log_hole_suppressed
    ; "log_unknown_action", `Int t.log_unknown_action
    ; "log_unreadable_line", `Int t.log_unreadable_line
    ; "counts", `Assoc counts
    ; ( "duplicate_title_candidates"
      , `List (List.map duplicate_candidate_to_json t.duplicate_title_candidates) )
    ; "findings", `List (List.map finding_to_json t.findings)
    ]
;;
