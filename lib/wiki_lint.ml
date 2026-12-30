type finding =
  | Broken_link of
      { page : string
      ; line : int
      ; target : string
      }
  | Unsupported_link of
      { page : string
      ; line : int
      ; form : string
      ; target : string
      }
  | Broken_media_embed of
      { page : string
      ; line : int
      ; target : string
      }
  | Broken_wiki_embed of
      { page : string
      ; line : int
      ; target : string
      }
  | Broken_artifact_embed of
      { page : string
      ; line : int
      ; target : string
      }
  | Invalid_embed of
      { page : string
      ; line : int
      ; embed_kind : Wiki_link.embed_kind
      ; target : string
      }
  | Unsupported_embed of
      { page : string
      ; line : int
      ; scheme : string
      ; target : string
      }
  | Orphan of { page : string }
  | Orphan_unconfirmed of { page : string }
  | Missing_sources of { page : string }
  | Hearsay_only of { page : string }
  | Unreadable_page of
      { file : string
      ; reason : string
      }
  | Revision_log_gap of
      { page : string
      ; log_revision : int
      ; page_revision : int
      }
  | Revision_log_hole of
      { page : string
      ; missing : int
      }

type kind =
  | Broken_link_kind
  | Unsupported_link_kind
  | Broken_media_embed_kind
  | Broken_wiki_embed_kind
  | Broken_artifact_embed_kind
  | Invalid_embed_kind
  | Unsupported_embed_kind
  | Orphan_kind
  | Orphan_unconfirmed_kind
  | Missing_sources_kind
  | Hearsay_only_kind
  | Unreadable_page_kind
  | Revision_log_gap_kind
  | Revision_log_hole_kind

let kind_of_finding = function
  | Broken_link _ -> Broken_link_kind
  | Unsupported_link _ -> Unsupported_link_kind
  | Broken_media_embed _ -> Broken_media_embed_kind
  | Broken_wiki_embed _ -> Broken_wiki_embed_kind
  | Broken_artifact_embed _ -> Broken_artifact_embed_kind
  | Invalid_embed _ -> Invalid_embed_kind
  | Unsupported_embed _ -> Unsupported_embed_kind
  | Orphan _ -> Orphan_kind
  | Orphan_unconfirmed _ -> Orphan_unconfirmed_kind
  | Missing_sources _ -> Missing_sources_kind
  | Hearsay_only _ -> Hearsay_only_kind
  | Unreadable_page _ -> Unreadable_page_kind
  | Revision_log_gap _ -> Revision_log_gap_kind
  | Revision_log_hole _ -> Revision_log_hole_kind

let kind_to_string = function
  | Broken_link_kind -> "broken_link"
  | Unsupported_link_kind -> "unsupported_link"
  | Broken_media_embed_kind -> "broken_media_embed"
  | Broken_wiki_embed_kind -> "broken_wiki_embed"
  | Broken_artifact_embed_kind -> "broken_artifact_embed"
  | Invalid_embed_kind -> "invalid_embed"
  | Unsupported_embed_kind -> "unsupported_embed"
  | Orphan_kind -> "orphan"
  | Orphan_unconfirmed_kind -> "orphan_unconfirmed"
  | Missing_sources_kind -> "missing_sources"
  | Hearsay_only_kind -> "hearsay_only"
  | Unreadable_page_kind -> "unreadable_page"
  | Revision_log_gap_kind -> "revision_log_gap"
  | Revision_log_hole_kind -> "revision_log_hole"
;;

let all_kinds =
  [ Broken_link_kind
  ; Unsupported_link_kind
  ; Broken_media_embed_kind
  ; Broken_wiki_embed_kind
  ; Broken_artifact_embed_kind
  ; Invalid_embed_kind
  ; Unsupported_embed_kind
  ; Orphan_kind
  ; Orphan_unconfirmed_kind
  ; Missing_sources_kind
  ; Hearsay_only_kind
  ; Unreadable_page_kind
  ; Revision_log_gap_kind
  ; Revision_log_hole_kind
  ]

let kind_of_string label =
  List.find_opt (fun k -> String.equal (kind_to_string k) label) all_kinds
;;

let subject = function
  | Broken_link { page; _ }
  | Unsupported_link { page; _ }
  | Broken_media_embed { page; _ }
  | Broken_wiki_embed { page; _ }
  | Broken_artifact_embed { page; _ }
  | Invalid_embed { page; _ }
  | Unsupported_embed { page; _ }
  | Orphan { page }
  | Orphan_unconfirmed { page }
  | Missing_sources { page }
  | Hearsay_only { page }
  | Revision_log_gap { page; _ }
  | Revision_log_hole { page; _ } -> page
  | Unreadable_page { file; _ } -> file
;;

let line_of = function
  | Broken_link { line; _ }
  | Unsupported_link { line; _ }
  | Broken_media_embed { line; _ }
  | Broken_wiki_embed { line; _ }
  | Broken_artifact_embed { line; _ }
  | Invalid_embed { line; _ }
  | Unsupported_embed { line; _ } -> line
  | Orphan _
  | Orphan_unconfirmed _
  | Missing_sources _
  | Hearsay_only _
  | Revision_log_gap _
  | Revision_log_hole _
  | Unreadable_page _ -> 0
;;

module String_map = Map.Make (String)
module Int_set = Set.Make (Int)

let compare_finding_payload left right =
  match left, right with
  | Broken_link l, Broken_link r -> String.compare l.target r.target
  | Unsupported_link l, Unsupported_link r ->
    let c = String.compare l.form r.form in
    if c <> 0 then c else String.compare l.target r.target
  | Broken_media_embed l, Broken_media_embed r -> String.compare l.target r.target
  | Broken_wiki_embed l, Broken_wiki_embed r -> String.compare l.target r.target
  | Broken_artifact_embed l, Broken_artifact_embed r -> String.compare l.target r.target
  | Invalid_embed l, Invalid_embed r ->
    let c =
      String.compare
        (Wiki_link.embed_kind_to_string l.embed_kind)
        (Wiki_link.embed_kind_to_string r.embed_kind)
    in
    if c <> 0 then c else String.compare l.target r.target
  | Unsupported_embed l, Unsupported_embed r ->
    let c = String.compare l.scheme r.scheme in
    if c <> 0 then c else String.compare l.target r.target
  | Orphan l, Orphan r -> String.compare l.page r.page
  | Orphan_unconfirmed l, Orphan_unconfirmed r -> String.compare l.page r.page
  | Missing_sources l, Missing_sources r -> String.compare l.page r.page
  | Hearsay_only l, Hearsay_only r -> String.compare l.page r.page
  | Unreadable_page l, Unreadable_page r -> String.compare l.reason r.reason
  | Revision_log_gap l, Revision_log_gap r ->
    let c = Int.compare l.log_revision r.log_revision in
    if c <> 0 then c else Int.compare l.page_revision r.page_revision
  | Revision_log_hole l, Revision_log_hole r -> Int.compare l.missing r.missing
  | ( ( Broken_link _
      | Unsupported_link _
      | Broken_media_embed _
      | Broken_wiki_embed _
      | Broken_artifact_embed _
      | Invalid_embed _
      | Unsupported_embed _
      | Orphan _
      | Orphan_unconfirmed _
      | Missing_sources _
      | Hearsay_only _
      | Unreadable_page _
      | Revision_log_gap _
      | Revision_log_hole _ )
    , _ ) ->
      String.compare
        (kind_to_string (kind_of_finding left))
        (kind_to_string (kind_of_finding right))
;;

let compare_findings left right =
  match String.compare (subject left) (subject right) with
  | 0 ->
    (match Int.compare (line_of left) (line_of right) with
     | 0 ->
       (match
          String.compare
            (kind_to_string (kind_of_finding left))
            (kind_to_string (kind_of_finding right))
        with
        | 0 -> compare_finding_payload left right
        | order -> order)
     | order -> order)
  | order -> order
;;

let link_findings graph page =
  List.filter_map
    (fun (link : Wiki_link.link) ->
       match link.target with
       | Wiki_link.Page name ->
         if Wiki_graph.file_exists graph name
         then None
         else Some (Broken_link { page; line = link.line; target = link.raw })
       | Wiki_link.Invalid_name raw ->
         Some (Broken_link { page; line = link.line; target = raw })
       | Wiki_link.Unsupported form ->
         Some (Unsupported_link { page; line = link.line; form; target = link.raw })
       | Wiki_link.Own_file _ | Wiki_link.External _ -> None)
    (Wiki_graph.links_of graph page)
;;

let embed_findings ~media_exists ~artifact_exists graph page =
  List.filter_map
    (fun (embed : Wiki_link.embed) ->
       match embed.target with
       | Wiki_link.Wiki_embed slug ->
         if Wiki_graph.file_exists graph slug
         then None
         else Some (Broken_wiki_embed { page; line = embed.line; target = embed.raw })
       | Wiki_link.Media_embed reference ->
         (match media_exists with
          | None -> None
          | Some check ->
            (match check reference with
             | Ok true | Error _ -> None
             | Ok false ->
               Some (Broken_media_embed { page; line = embed.line; target = embed.raw })))
       | Wiki_link.Artifact_embed id ->
         (match artifact_exists with
          | None -> None
          | Some check ->
            (match check id with
             | Ok true | Error _ -> None
             | Ok false ->
               Some (Broken_artifact_embed { page; line = embed.line; target = embed.raw })))
       | Wiki_link.Invalid_embed { kind = embed_kind; raw = _ } ->
         Some (Invalid_embed { page; line = embed.line; embed_kind; target = embed.raw })
       | Wiki_link.Unsupported_embed { scheme; raw = _ } ->
         Some (Unsupported_embed { page; line = embed.line; scheme; target = embed.raw }))
    (Wiki_graph.embeds_of graph page)
;;

let page_findings ~media_exists ~artifact_exists graph ~has_unreadable page =
  let source_findings =
    match Wiki_graph.sources_of graph page with
    | None -> []
    | Some { Wiki_sources.references = _ :: _; hearsay = _; unread = _ } -> []
    | Some { Wiki_sources.references = []; hearsay; unread = _ } ->
      if hearsay > 0 then [ Hearsay_only { page } ] else [ Missing_sources { page } ]
  in
  let orphan_findings =
    if Wiki_graph.incoming graph page > 0
    then []
    else if has_unreadable
    then [ Orphan_unconfirmed { page } ]
    else [ Orphan { page } ]
  in
  link_findings graph page
  @ embed_findings ~media_exists ~artifact_exists graph page
  @ source_findings
  @ orphan_findings
;;

(* One finding per page, not per log line: a page four revisions behind its
   log would otherwise be reported four times. The highest revision the log
   records for the page is the one it must have reached. *)
let log_gap_findings graph (log : Wiki_log.t) =
  let highest =
    List.fold_left
      (fun acc (line : Wiki_log.line) ->
         let seen = Option.value (String_map.find_opt line.page acc) ~default:0 in
         if line.revision > seen
         then String_map.add line.page line.revision acc
         else acc)
      String_map.empty
      log.lines
  in
  String_map.fold
    (fun page log_revision acc ->
       match Wiki_graph.revision_of graph page with
       | Some page_revision when page_revision < log_revision ->
         Revision_log_gap { page; log_revision; page_revision } :: acc
       | Some _ | None -> acc)
    highest
    []
;;

(* A page's log lines are r1, r2, ... with no skips: the create writes r1 and
   every update writes one more. So a value missing below the highest one the
   log records for the page is a line that was written to the page and never
   made it to the log (an [append_log] that failed leaves exactly this). A
   write in flight only leaves the top of the column empty, never a hole.

   Two things would make this rule lie, and both are refused rather than
   guessed at:
   - A line the parser dropped (an unknown action word, or a line it could not
     read) may have carried an r<N> for this page, in a place we cannot read,
     so a log with any dropped line is not a log whose columns are complete.
   - A page whose log starts at r3 and never had a create line would be
     reported as hole r1 forever. The column starts where the log's own
     lowest line for the page starts, not at 1. *)
(* The one predicate that turns the hole rule off. The report names it too,
   so a response can say the check was skipped rather than leave a caller to
   read "no findings" as "no holes". *)
let log_hole_suppressed (log : Wiki_log.t) =
  log.unknown_action > 0 || log.unreadable_line > 0
;;

let log_hole_findings graph (log : Wiki_log.t) =
  if log_hole_suppressed log
  then []
  else (
    let seen =
      List.fold_left
        (fun acc (line : Wiki_log.line) ->
           let revisions =
             Option.value
               (String_map.find_opt line.page acc)
               ~default:Int_set.empty
           in
           String_map.add line.page (Int_set.add line.revision revisions) acc)
        String_map.empty
        log.lines
    in
    String_map.fold
      (fun page revisions acc ->
         match Int_set.min_elt_opt revisions, Int_set.max_elt_opt revisions with
         | Some lowest, Some highest ->
           let rec first_missing k =
             if k >= highest
             then None
             else if Int_set.mem k revisions
             then first_missing (k + 1)
             else Some k
           in
           (match Wiki_graph.revision_of graph page, first_missing lowest with
            | Some _, Some missing -> Revision_log_hole { page; missing } :: acc
            | Some _, None | None, _ -> acc)
         | None, _ | _, None -> acc)
      seen
      [])
;;

let run ?media_exists ?artifact_exists graph ~log =
  let unreadable = Wiki_graph.unreadable_files graph in
  let has_unreadable = unreadable <> [] in
  let from_pages =
    List.concat_map
      (page_findings ~media_exists ~artifact_exists graph ~has_unreadable)
      (Wiki_graph.readable_pages graph)
  in
  let from_files =
    List.map (fun (file, reason) -> Unreadable_page { file; reason }) unreadable
  in
  List.sort
    compare_findings
    (from_pages @ from_files @ log_gap_findings graph log @ log_hole_findings graph log)
;;

let counts findings =
  List.map
    (fun kind ->
       ( kind
       , List.length
           (List.filter (fun finding -> kind_of_finding finding = kind) findings) ))
    all_kinds
;;
