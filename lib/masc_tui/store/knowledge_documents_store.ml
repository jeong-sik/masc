open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let open_doc_tabs_for tab t = (Knowledge_state.doc_tabs_for tab t).Knowledge_state.open_tabs

let active_doc_tab_for tab t = (Knowledge_state.doc_tabs_for tab t).Knowledge_state.active

let has_open_doc_tabs_for tab t = (Knowledge_state.doc_tabs_for tab t).Knowledge_state.open_tabs <> []

let rec trim_doc_tabs_to_cap xs =
  if List.length xs <= Knowledge_state.max_open_doc_tabs then xs
  else
    match xs with
    | [] -> []
    | _ :: rest -> trim_doc_tabs_to_cap rest

let record_doc_tab_in (tabs : Knowledge_state.doc_tabs) (key : Knowledge_state.doc_tab_key) : Knowledge_state.doc_tabs =
  if String.equal (String.trim (Knowledge_state.doc_tab_id key)) "" then tabs
  else if List.exists (Knowledge_state.equal_doc_tab_key key) tabs.Knowledge_state.open_tabs then
    { tabs with Knowledge_state.active = Some key }
  else
    let open_tabs = trim_doc_tabs_to_cap (tabs.Knowledge_state.open_tabs @ [ key ]) in
    { open_tabs; Knowledge_state.active = Some key }

let record_doc_tab (key : Knowledge_state.doc_tab_key) t =
  match key with
  | Knowledge_state.Tab_wiki _ ->
      { t with Knowledge_state.wiki_doc_tabs = record_doc_tab_in t.Knowledge_state.wiki_doc_tabs key }
  | Knowledge_state.Tab_artifact _ ->
      { t with Knowledge_state.artifact_doc_tabs = record_doc_tab_in t.Knowledge_state.artifact_doc_tabs key }

let clear_artifact_doc_tabs t =
  { t with Knowledge_state.artifact_doc_tabs = Knowledge_state.empty_doc_tabs }

let index_of_doc_tab key xs =
  let rec loop i = function
    | [] -> None
    | x :: rest ->
        if Knowledge_state.equal_doc_tab_key x key then Some i else loop (i + 1) rest
  in
  loop 0 xs

let doc_exists_in_backing_list t = function
  | Knowledge_state.Tab_wiki slug -> (
      match Observed.to_option t.Knowledge_state.wiki_index with
      | None -> true
      | Some idx ->
          List.exists
            (fun (p : Wire_wiki.wiki_page_summary) ->
              String.equal p.slug slug)
            idx.pages)
  | Knowledge_state.Tab_artifact id -> (
      match Observed.to_option t.Knowledge_state.artifacts with
      | None -> true
      | Some items ->
          List.exists
            (fun (a : Wire_artifacts.artifact_entry) -> String.equal a.id id)
            items)

let prune_doc_tabs ~exists (tabs : Knowledge_state.doc_tabs) : Knowledge_state.doc_tabs =
  let kept = List.filter exists tabs.Knowledge_state.open_tabs in
  if List.length kept = List.length tabs.Knowledge_state.open_tabs then tabs
  else
    let next_active =
      match tabs.Knowledge_state.active with
      | None -> None
      | Some a -> (
          if exists a && List.exists (Knowledge_state.equal_doc_tab_key a) kept then Some a
          else
            match index_of_doc_tab a tabs.Knowledge_state.open_tabs with
            | None -> List.nth_opt kept 0
            | Some old_idx -> (
                let after =
                  tabs.Knowledge_state.open_tabs
                  |> List.mapi (fun i k -> (i, k))
                  |> List.find_map (fun (i, k) ->
                         if i > old_idx && exists k then Some k else None)
                in
                match after with
                | Some _ -> after
                | None -> (
                    match List.rev kept with
                    | last :: _ -> Some last
                    | [] -> None)))
    in
    { Knowledge_state.open_tabs = kept; active = next_active }

let prune_domain_tabs tab t =
  match tab with
  | Nav.Knowledge_wiki ->
      let wiki_doc_tabs =
        prune_doc_tabs ~exists:(doc_exists_in_backing_list t) t.Knowledge_state.wiki_doc_tabs
      in
      if wiki_doc_tabs == t.Knowledge_state.wiki_doc_tabs then t else { t with Knowledge_state.wiki_doc_tabs }
  | Nav.Knowledge_artifacts ->
      let artifact_doc_tabs =
        prune_doc_tabs ~exists:(doc_exists_in_backing_list t)
          t.Knowledge_state.artifact_doc_tabs
      in
      if artifact_doc_tabs == t.Knowledge_state.artifact_doc_tabs then t
      else { t with Knowledge_state.artifact_doc_tabs }
  | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> t

let wiki_page_for ~slug t =
  match Knowledge_state.String_map.find_opt slug t.Knowledge_state.wiki_pages with
  | Some obs -> obs
  | None -> Observed.unreported

let set_wiki_page ~slug obs t =
  { t with Knowledge_state.wiki_pages = Knowledge_state.String_map.add slug obs t.Knowledge_state.wiki_pages }

let cluster_wiki_pages (pages : Wire_wiki.wiki_page_summary list) :
    (string option * Wire_wiki.wiki_page_summary list) list =
  let order = ref [] in
  let tbl : (string option, Wire_wiki.wiki_page_summary list) Hashtbl.t =
    Hashtbl.create 16
  in
  List.iter
    (fun (p : Wire_wiki.wiki_page_summary) ->
      let topic =
        match p.tags with
        | tag :: _ when not (String.equal (String.trim tag) "") ->
            Some (String.trim tag)
        | _ -> None
      in
      match Hashtbl.find_opt tbl topic with
      | None ->
          order := topic :: !order;
          Hashtbl.add tbl topic [ p ]
      | Some prev -> Hashtbl.replace tbl topic (p :: prev))
    pages;
  List.rev !order
  |> List.filter_map (fun topic ->
         match Hashtbl.find_opt tbl topic with
         | Some rev_xs -> Some (topic, List.rev rev_xs)
         | None -> None)

let wiki_search_matching_query t =
  let q = String.trim t.Knowledge_state.filter_query in
  if String.equal q "" then None
  else
    match Observed.to_option t.Knowledge_state.wiki_search with
    | Some resp
      when String.equal
             (String.lowercase_ascii (String.trim resp.query))
             (String.lowercase_ascii q) ->
        Some resp
    | Some _ | None -> None

let wiki_pages_filtered t =
  let pages =
    match Observed.to_option t.Knowledge_state.wiki_index with Some idx -> idx.pages | None -> []
  in
  let q = String.trim t.Knowledge_state.filter_query in
  if String.equal q "" then pages
  else
    match wiki_search_matching_query t with
    | Some resp ->
        let by_slug =
          List.fold_left
            (fun acc (p : Wire_wiki.wiki_page_summary) ->
              Knowledge_state.String_map.add p.slug p acc)
            Knowledge_state.String_map.empty pages
        in
        List.map
          (fun (r : Wire_wiki.wiki_search_result) ->
            match Knowledge_state.String_map.find_opt r.slug by_slug with
            | Some p -> p
            | None ->
                {
                  Wire_wiki.slug = r.slug;
                  file = r.slug ^ ".md";
                  title = r.title;
                  summary = r.summary;
                  source = r.source;
                  author = "";
                  created = r.updated;
                  updated = r.updated;
                  revision = r.revision;
                  tags = r.tags;
                  backlink_count = 0;
                  outgoing_link_count = 0;
                  sources_count = 0;
                  hearsay_count = 0;
                  sha256 = "";
                })
          resp.results
    | None ->
        List.filter
          (fun (p : Wire_wiki.wiki_page_summary) ->
            Text_util.contains_ci ~needle:q p.title
            || Text_util.contains_ci ~needle:q p.slug
            || Text_util.contains_ci ~needle:q p.summary)
          pages

(* The heading row and the row of the page at [selected_index]. Every cluster
   has a heading above its pages. *)
let wiki_row t ~selected_index =
  let rec walk vis_row item_idx = function
    | [] -> (selected_index, selected_index)
    | (_, ps) :: rest ->
        let n = List.length ps in
        if selected_index < item_idx + n then
          let offset = selected_index - item_idx in
          let row = vis_row + 1 + offset in
          ((if offset = 0 then vis_row else row), row)
        else walk (vis_row + 1 + n) (item_idx + n) rest
  in
  walk 0 0 (cluster_wiki_pages (wiki_pages_filtered t))

let wiki_display_pages t =
  cluster_wiki_pages (wiki_pages_filtered t) |> List.concat_map snd

let selected_wiki_page t =
  if Option.is_some t.Knowledge_state.pending_wiki_jump_slug then None
  else
    let pages = wiki_display_pages t in
    List.nth_opt pages (Text_util.clamp_index (List.length pages) t.Knowledge_state.selected_index)

let selected_wiki_slug t =
  match t.Knowledge_state.pending_wiki_jump_slug with
  | Some _ as target -> target
  | None ->
      Option.map
        (fun (page : Wire_wiki.wiki_page_summary) -> page.slug)
        (selected_wiki_page t)

let index_of_wiki_slug slug (pages : Wire_wiki.wiki_page_summary list) =
  let rec find i = function
    | [] -> None
    | (p : Wire_wiki.wiki_page_summary) :: rest ->
        if String.equal p.slug slug then Some i else find (i + 1) rest
  in
  find 0 pages

let sync_wiki_selection_to_slug ~allow_clear_filter slug t =
  if not (Nav.equal_knowledge_tab t.Knowledge_state.active_tab Nav.Knowledge_wiki) then t
  else
    let already_selected =
      Option.equal String.equal
        (Option.map
           (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
           (selected_wiki_page t))
        (Some slug)
    in
    if already_selected then t
    else
      match Observed.to_option t.Knowledge_state.wiki_index with
      | None ->
          {
            t with
            Knowledge_state.detail_scroll_offset = 0;
            pending_wiki_jump_slug = Some slug;
            pending_wiki_edit_slug = None;
            wiki_reading = None;
          }
      | Some _ -> (
          if not (doc_exists_in_backing_list t (Knowledge_state.Tab_wiki slug)) then t
          else
            let apply_idx base idx =
              let header_row, vis_row =
                wiki_row base ~selected_index:idx
              in
              let scroll_offset =
                Store_scroll.adjust_grouped_scroll ~scroll:base.Knowledge_state.scroll_offset ~header_row
                  vis_row
              in
              {
                base with
                Knowledge_state.selected_index = idx;
                scroll_offset;
                detail_scroll_offset = 0;
                pending_wiki_jump_slug = None;
                pending_wiki_edit_slug = None;
                wiki_reading = None;
              }
            in
            match index_of_wiki_slug slug (wiki_display_pages t) with
            | Some idx -> apply_idx t idx
            | None -> (
                if not allow_clear_filter then t
                else
                  let cleared = { t with Knowledge_state.filter_query = "" } in
                  match index_of_wiki_slug slug (wiki_display_pages cleared) with
                  | Some idx -> apply_idx cleared idx
                  | None -> t))

let toggle_artifact_view_mode t =
  let artifact_view_mode =
    match t.Knowledge_state.artifact_view_mode with
    | `Document -> `Raw_source
    | `Raw_source -> `Document
  in
  { t with artifact_view_mode; Knowledge_state.detail_scroll_offset = 0 }

let apply_artifact_checks ~observed_at listing t =
  {
    t with
    Knowledge_state.artifact_checks =
      Observed.settle (Observed.answer ~observed_at listing) t.Knowledge_state.artifact_checks;
  }

let is_check_of ~id ~revision (c : Wire_artifacts.artifact_check) =
  String.equal c.id id && Int.equal c.revision revision

let apply_artifact_check_update ~observed_at
    (chk : Wire_artifacts.artifact_check) t =
  match Observed.to_option t.Knowledge_state.artifact_checks with
  | None -> t
  | Some listing ->
      let others =
        List.filter
          (fun c -> not (is_check_of ~id:chk.id ~revision:chk.revision c))
          listing.checks
      in
      apply_artifact_checks ~observed_at { listing with checks = chk :: others } t

type artifact_check_reading =
  | Check_known of Wire_artifacts.artifact_check option
  | Check_unreadable of { file : string; error : string }
  | Check_not_read

let artifact_check_for ~id ~revision t =
  match Observed.to_option t.Knowledge_state.artifact_checks with
  | None -> Check_not_read
  | Some listing -> (
      match
        (List.find_opt (is_check_of ~id ~revision) listing.checks, listing.unreadable)
      with
      | None, (file, error) :: _ -> Check_unreadable { file; error }
      | ((Some _ | None) as check), _ -> Check_known check)

let set_pending_artifact_revision pending_artifact_revision t =
  { t with Knowledge_state.pending_artifact_revision }

let clear_pending_artifact_revision t =
  { t with Knowledge_state.pending_artifact_revision = None }

let is_json_artifact (a : Wire_artifacts.artifact_entry) =
  String.starts_with ~prefix:"application/json"
    (String.lowercase_ascii (String.trim a.body.mime))
  || Filename.check_suffix (String.lowercase_ascii (String.trim a.title)) ".json"

let matches_pending_artifact_revision ~id ~revision t =
  match t.Knowledge_state.pending_artifact_revision with
  | None -> true
  | Some (req_id, req_rev_opt) -> (
      String.equal req_id id
      &&
      match req_rev_opt with
      | None -> true
      | Some req_rev -> Int.equal req_rev revision)

(* Share versions belong to a publication, across every revision. Both a
   delayed document read and a delayed write response can predate a revoke. *)
let newer_share (detail : Wire_artifacts.published_artifact_detail) incoming =
  match detail.sharing, incoming with
  | Some current, Some (next : Wire_artifacts.artifact_sharing) when current.version > next.version ->
      Some current
  | Some _, Some _ | Some _, None | None, _ -> None

let invalidate_artifact_share ~id t =
  let slot = t.Knowledge_state.active_artifact_detail in
  match Observed.to_option slot with
  | Some d when String.equal d.artifact.id id ->
      { t with Knowledge_state.active_artifact_detail = Observed.invalidate slot }
  | Some _ | None -> t

(* The viewer can leave a publication and return while a write or an earlier
   copy is still in flight. Retain only the ordering of the local writes, never
   a second copy of their links or share flags. *)
let note_artifact_share_change ~id change t =
  let artifact_share_changes =
    Knowledge_state.String_map.add id change t.Knowledge_state.artifact_share_changes
  in
  let next = { t with Knowledge_state.artifact_share_changes } in
  match change with
  | Knowledge_state.Share_pending _ -> invalidate_artifact_share ~id next
  | Share_answered_at _ -> next

let artifact_read_after_share ~id ~epoch ~requested_at t =
  match Knowledge_state.String_map.find_opt id t.Knowledge_state.artifact_share_changes with
  | None -> true
  | Some (Knowledge_state.Share_pending sending) -> not (Epoch.equal sending epoch)
  | Some (Share_answered_at at) -> Clock.Mono.compare requested_at at > 0

let apply_artifact_share_result ~observed_at
    (res : Wire_artifacts.artifact_share_result) t =
  let slot = t.Knowledge_state.active_artifact_detail in
  match Observed.to_option slot with
  | None -> Some t
  | Some d when not (String.equal d.artifact.id res.id) -> Some t
  | Some d when Option.is_some (newer_share d (Some res.current)) -> None
  | Some d ->
      let active_artifact_detail =
        Observed.settle
          (Observed.answer ~observed_at { d with sharing = Some res.current }) slot
      in
      Some { t with Knowledge_state.active_artifact_detail }

let set_artifact_search query t =
  { t with Knowledge_state.artifact_search_query = query; artifact_search_match_idx = 0 }

let step_artifact_search_match ~delta ~match_count t =
  if match_count <= 0 then { t with Knowledge_state.artifact_search_match_idx = 0 }
  else
    let next = (t.Knowledge_state.artifact_search_match_idx + delta) mod match_count in
    let idx = if next < 0 then next + match_count else next in
    { t with Knowledge_state.artifact_search_match_idx = idx }

let apply_wiki_index ~observed_at idx t =
  let on_wiki = Nav.equal_knowledge_tab t.Knowledge_state.active_tab Nav.Knowledge_wiki in
  let was_unloaded = Option.is_none (Observed.to_option t.Knowledge_state.wiki_index) in
  let prev_slug = if on_wiki then selected_wiki_slug t else None in
  let next =
    {
      t with
      Knowledge_state.wiki_index = Observed.settle (Observed.answer ~observed_at idx) t.Knowledge_state.wiki_index;
    }
    |> prune_domain_tabs Nav.Knowledge_wiki
  in
  if not on_wiki then next
  else
    let display = wiki_display_pages next in
    let len = List.length display in
    let jumped =
      Option.bind next.Knowledge_state.pending_wiki_jump_slug (fun sl ->
          index_of_wiki_slug sl display)
    in
    let selected_index =
      match jumped with
      | Some idx -> idx
      | None -> (
          match
            Option.bind prev_slug (fun sl -> index_of_wiki_slug sl display)
          with
          | Some idx -> idx
          | None -> Text_util.clamp_index len next.Knowledge_state.selected_index)
    in
    let header_row, vis_row = wiki_row next ~selected_index in
    let scroll_offset =
      Store_scroll.adjust_grouped_scroll ~scroll:next.Knowledge_state.scroll_offset ~header_row vis_row
    in
    let pending_wiki_jump_slug =
      match jumped with
      | Some _ -> None
      | None -> next.Knowledge_state.pending_wiki_jump_slug
    in
    let updated = { next with Knowledge_state.selected_index; scroll_offset; pending_wiki_jump_slug } in
    let updated =
      if Option.equal String.equal prev_slug (selected_wiki_slug updated)
      then updated
      else { updated with Knowledge_state.detail_scroll_offset = 0 }
    in
    let should_record =
      Option.is_some jumped
      || (was_unloaded && updated.Knowledge_state.wiki_doc_tabs.Knowledge_state.open_tabs = [])
    in
    if should_record then
      match selected_wiki_page updated with
      | Some p -> record_doc_tab (Knowledge_state.Tab_wiki p.slug) updated
      | None -> updated
    else if Option.is_some pending_wiki_jump_slug then updated
    else
      match active_doc_tab_for Nav.Knowledge_wiki updated with
      | Some (Knowledge_state.Tab_wiki slug) ->
          sync_wiki_selection_to_slug ~allow_clear_filter:false slug updated
      | Some (Knowledge_state.Tab_artifact _) | None -> updated

let apply_wiki_log ~observed_at log t =
  { t with Knowledge_state.wiki_log = Observed.settle (Observed.answer ~observed_at log) t.Knowledge_state.wiki_log }

let apply_wiki_search ~observed_at search t =
  let updated =
    {
      t with
      Knowledge_state.wiki_search =
        Observed.settle (Observed.answer ~observed_at search) t.Knowledge_state.wiki_search;
    }
  in
  if Nav.equal_knowledge_tab updated.Knowledge_state.active_tab Nav.Knowledge_wiki then
    let display = wiki_display_pages updated in
    let selected_index = Text_util.clamp_index (List.length display) updated.Knowledge_state.selected_index in
    { updated with selected_index; Knowledge_state.scroll_offset = Int.min updated.Knowledge_state.scroll_offset selected_index }
  else updated

let apply_wiki_lint ~observed_at lint t =
  { t with Knowledge_state.wiki_lint = Observed.settle (Observed.answer ~observed_at lint) t.Knowledge_state.wiki_lint }

type wiki_lint = {
  tally : Wire_wiki.wiki_lint_tally;
  duplicates : Wire_wiki.wiki_duplicate_candidate list;
  orphans : string list;
}

let orphan_of (finding : Wire_wiki.wiki_lint_finding) =
  match finding.kind with
  | Wire_wiki.Orphan_page | Wire_wiki.Orphan_unconfirmed -> (
      match finding.page with
      | Some page when not (String.equal (String.trim page) "") -> Some page
      | Some _ | None -> Some finding.subject)
  | Wire_wiki.Broken_link
  | Wire_wiki.Unsupported_link
  | Wire_wiki.Broken_media_embed
  | Wire_wiki.Broken_wiki_embed
  | Wire_wiki.Broken_artifact_embed
  | Wire_wiki.Invalid_embed
  | Wire_wiki.Unsupported_embed
  | Wire_wiki.Missing_sources
  | Wire_wiki.Hearsay_only
  | Wire_wiki.Unreadable_page
  | Wire_wiki.Revision_log_gap
  | Wire_wiki.Revision_log_hole ->
      None

let wiki_lint t =
  let in_index =
    Option.map
      (fun (index : Wire_wiki.wiki_index) -> index.lint)
      (Observed.to_option t.Knowledge_state.wiki_index)
  in
  match Observed.to_option t.Knowledge_state.wiki_lint, in_index with
  | None, None -> None
  | None, Some lint ->
      Some
        {
          tally = Wire_wiki.wiki_lint_tally lint.counts;
          duplicates = lint.duplicate_title_candidates;
          orphans = lint.orphans;
        }
  | Some report, in_index ->
      let orphans =
        match Text_util.unique_strings (List.filter_map orphan_of report.findings) with
        | _ :: _ as named -> named
        | [] ->
            Option.fold in_index ~none:[]
              ~some:(fun (lint : Wire_wiki.wiki_index_lint) -> lint.orphans)
      in
      Some
        {
          tally = Wire_wiki.wiki_lint_tally report.counts;
          duplicates = report.duplicate_title_candidates;
          orphans;
        }

let wiki_log_entries t =
  Option.fold (Observed.to_option t.Knowledge_state.wiki_log) ~none:[]
    ~some:(fun (log : Wire_wiki.wiki_log_response) -> log.entries)

let invalidate_artifacts t =
  { t with
    Knowledge_state.artifacts = Observed.invalidate t.Knowledge_state.artifacts;
    artifact_list_generation = t.Knowledge_state.artifact_list_generation + 1 }

let request_wiki_edit ~slug t = { t with Knowledge_state.pending_wiki_edit_slug = Some slug }

let clear_pending_wiki_edit t = { t with Knowledge_state.pending_wiki_edit_slug = None }

let begin_wiki_edit (page : Wire_wiki.wiki_page_detail) t =
  {
    t with
    Knowledge_state.pending_wiki_edit_slug = None;
    wiki_edit_base =
      Some
        {
          Knowledge_state.slug = page.slug;
          replaces =
            Some { revision = page.frontmatter.revision; sha256 = page.sha256 };
          source = page.frontmatter.source;
          tags = page.frontmatter.tags;
        };
  }

let continue_wiki_edit (save : Wire_wiki.wiki_save) now_there t =
  match now_there with
  | Some page -> begin_wiki_edit page t
  | None ->
      {
        t with
        Knowledge_state.wiki_edit_base =
          Some
            {
              Knowledge_state.slug = save.slug;
              replaces = None;
              source = save.source;
              tags = save.tags;
            };
      }

let end_wiki_edit t =
  { t with Knowledge_state.wiki_edit_base = None; pending_wiki_edit_slug = None }

let artifacts_filtered t =
  let items =
    match Observed.to_option t.Knowledge_state.artifacts with Some xs -> xs | None -> []
  in
  let q = String.trim t.Knowledge_state.filter_query in
  if String.equal q "" then items
  else
    List.filter
      (fun (a : Wire_artifacts.artifact_entry) ->
        Text_util.contains_ci ~needle:q a.title
        || Text_util.contains_ci ~needle:q a.id
        || Text_util.contains_ci ~needle:q a.body.sha256
        || Text_util.contains_ci ~needle:q a.body.mime
        || Text_util.contains_ci ~needle:q a.author)
      items

let selected_artifact t =
  let items = artifacts_filtered t in
  List.nth_opt items (Text_util.clamp_index (List.length items) t.Knowledge_state.selected_index)

let index_of_artifact_id id (items : Wire_artifacts.artifact_entry list) =
  let rec loop i = function
    | [] -> None
    | (a : Wire_artifacts.artifact_entry) :: rest ->
        if String.equal a.id id then Some i else loop (i + 1) rest
  in
  loop 0 items

(* The list can move a publication to another row, or replace it at the same
   row. A pending revision and the reading position belong to the publication. *)
let position_artifact_selection ~same_publication selected_index (t : Knowledge_state.t) =
  let scroll_offset =
    Store_scroll.adjust_scroll ~viewport_rows:Store_scroll.default_viewport_rows
      ~scroll:t.scroll_offset selected_index
  in
  let next = { t with selected_index; scroll_offset } in
  if same_publication then next
  else
    { next with
      detail_scroll_offset = 0;
      artifact_search_query = "";
      artifact_search_match_idx = 0;
      pending_artifact_revision = None }

let sync_artifact_selection_to_id ~allow_clear_filter id t =
  if not (Nav.equal_knowledge_tab t.Knowledge_state.active_tab Nav.Knowledge_artifacts) then t
  else
    let already_selected =
      Option.equal String.equal
        (Option.map
           (fun (a : Wire_artifacts.artifact_entry) -> a.id)
           (selected_artifact t))
        (Some id)
    in
    if already_selected then t
    else
      match Observed.to_option t.Knowledge_state.artifacts with
      | None -> t
      | Some _ -> (
          if not (doc_exists_in_backing_list t (Knowledge_state.Tab_artifact id)) then t
          else
            match index_of_artifact_id id (artifacts_filtered t) with
            | Some idx -> position_artifact_selection ~same_publication:false idx t
            | None -> (
                if not allow_clear_filter then t
                else
                  let cleared = { t with Knowledge_state.filter_query = "" } in
                  match index_of_artifact_id id (artifacts_filtered cleared) with
                  | Some idx -> position_artifact_selection ~same_publication:false idx cleared
                  | None -> t))

let apply_artifacts ?(freshness = Observed.Fresh) ~observed_at artifacts t =
  let on_artifacts =
    Nav.equal_knowledge_tab t.Knowledge_state.active_tab Nav.Knowledge_artifacts
  in
  let was_unloaded = Option.is_none (Observed.to_option t.Knowledge_state.artifacts) in
  let prev_art_id =
    if on_artifacts then
      Option.map
        (fun (a : Wire_artifacts.artifact_entry) -> a.id)
        (selected_artifact t)
    else None
  in
  let settled =
    Observed.settle (Observed.answer ~observed_at artifacts) t.Knowledge_state.artifacts
  in
  let artifacts =
    match freshness with
    | Observed.Fresh -> settled
    | Observed.Stale -> Observed.invalidate settled
  in
  let next =
    { t with Knowledge_state.artifacts } |> prune_domain_tabs Nav.Knowledge_artifacts
  in
  if not on_artifacts then next
  else
    let visible = artifacts_filtered next in
    let selected_index =
      match
        Option.bind prev_art_id (fun id -> index_of_artifact_id id visible)
      with
      | Some idx -> idx
      | None -> Text_util.clamp_index (List.length visible) next.Knowledge_state.selected_index
    in
    let next_art_id =
      Option.map
        (fun (a : Wire_artifacts.artifact_entry) -> a.id)
        (List.nth_opt visible selected_index)
    in
    let updated =
      position_artifact_selection
        ~same_publication:(Option.equal String.equal prev_art_id next_art_id)
        selected_index next
    in
    if was_unloaded && updated.Knowledge_state.artifact_doc_tabs.Knowledge_state.open_tabs = [] then
      match selected_artifact updated with
      | Some a -> record_doc_tab (Knowledge_state.Tab_artifact a.id) updated
      | None -> updated
    else
      match active_doc_tab_for Nav.Knowledge_artifacts updated with
      | Some (Knowledge_state.Tab_artifact id) ->
          sync_artifact_selection_to_id ~allow_clear_filter:false id updated
      | Some (Knowledge_state.Tab_wiki _) | None -> updated

let sync_active_doc_tab_to_selection t =
  match t.Knowledge_state.active_tab with
  | Nav.Knowledge_wiki ->
      if t.Knowledge_state.wiki_doc_tabs.Knowledge_state.open_tabs = [] then t
      else
        let next_active =
          match selected_wiki_page t with
          | Some p
            when List.exists
                   (Knowledge_state.equal_doc_tab_key (Knowledge_state.Tab_wiki p.slug))
                   t.Knowledge_state.wiki_doc_tabs.Knowledge_state.open_tabs ->
              Some (Knowledge_state.Tab_wiki p.slug)
          | Some _ | None -> None
        in
        if Option.equal Knowledge_state.equal_doc_tab_key t.Knowledge_state.wiki_doc_tabs.Knowledge_state.active next_active
        then t
        else
          { t with Knowledge_state.wiki_doc_tabs = { t.Knowledge_state.wiki_doc_tabs with Knowledge_state.active = next_active } }
  | Nav.Knowledge_artifacts ->
      if t.Knowledge_state.artifact_doc_tabs.Knowledge_state.open_tabs = [] then t
      else
        let next_active =
          match selected_artifact t with
          | Some a
            when List.exists
                   (Knowledge_state.equal_doc_tab_key (Knowledge_state.Tab_artifact a.id))
                   t.Knowledge_state.artifact_doc_tabs.Knowledge_state.open_tabs ->
              Some (Knowledge_state.Tab_artifact a.id)
          | Some _ | None -> None
        in
        if
          Option.equal Knowledge_state.equal_doc_tab_key t.Knowledge_state.artifact_doc_tabs.Knowledge_state.active next_active
        then t
        else
          {
            t with
            Knowledge_state.artifact_doc_tabs =
              { t.Knowledge_state.artifact_doc_tabs with Knowledge_state.active = next_active };
          }
  | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> t

let select_wiki_slug ~slug t =
  let base0 = Knowledge_state.set_tab_raw Nav.Knowledge_wiki t in
  let base1 =
    match index_of_wiki_slug slug (wiki_display_pages base0) with
    | Some _ -> base0
    | None -> { base0 with Knowledge_state.filter_query = "" }
  in
  let selected_index =
    match index_of_wiki_slug slug (wiki_display_pages base1) with
    | Some idx -> idx
    | None -> base1.Knowledge_state.selected_index
  in
  let pending_wiki_jump_slug =
    match index_of_wiki_slug slug (wiki_display_pages base1) with
    | Some _ -> None
    | None -> Some slug
  in
  let wiki_index =
    match pending_wiki_jump_slug, base1.Knowledge_state.wiki_index with
    | Some _, (Observed.Value { freshness = Observed.Fresh; _ } as index) ->
        Observed.invalidate index
    | None, _
    | Some _, (Observed.Value { freshness = Observed.Stale; _ }
              | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _) ->
        base1.Knowledge_state.wiki_index
  in
  let header_row, vis_row = wiki_row base1 ~selected_index in
  let scroll_offset =
    Store_scroll.adjust_grouped_scroll ~scroll:base1.Knowledge_state.scroll_offset ~header_row vis_row
  in
  let updated =
    {
      base1 with
      selected_index;
      scroll_offset;
      Knowledge_state.detail_scroll_offset = 0;
      pending_wiki_jump_slug;
      wiki_index;
      Knowledge_state.wiki_reading = None;
    }
  in
  if doc_exists_in_backing_list updated (Knowledge_state.Tab_wiki slug) then
    record_doc_tab (Knowledge_state.Tab_wiki slug) updated
  else sync_active_doc_tab_to_selection updated

(* A page embed is drawn as a link written the way a body link to that page
   is, so picking, following and the subtitle treat both alike. *)
let wiki_embed_uri slug = slug ^ ".md"

let wiki_page_links (detail : Wire_wiki.wiki_page_detail) =
  List.filter_map
    (fun (link : Wire_wiki.wiki_outgoing_link) ->
      match link.target with
      | Wire_wiki.Link_page { slug; exists = true } ->
          Some (link.raw, slug)
      | Wire_wiki.Link_page { exists = false; _ }
      | Wire_wiki.Link_own_file _
      | Wire_wiki.Link_external _
      | Wire_wiki.Link_invalid_name _
      | Wire_wiki.Link_unsupported _ ->
          None)
    detail.outgoing_links
  @ List.filter_map
      (fun (embed : Wire_wiki.wiki_embed) ->
        match embed.target with
        | Wire_wiki.Embed_wiki { slug; exists = true } ->
            Some (wiki_embed_uri slug, slug)
        | Wire_wiki.Embed_wiki _
        | Wire_wiki.Embed_media _
        | Wire_wiki.Embed_artifact _
        | Wire_wiki.Embed_invalid
        | Wire_wiki.Embed_unsupported ->
            None)
      detail.embeds

(* Rows a retained image takes under its label, as in the chat transcript. *)
let wiki_image_rows = 6

let artifact_by_id t id =
  match Observed.to_option t.Knowledge_state.artifacts with
  | Some items ->
      List.find_opt
        (fun (a : Wire_artifacts.artifact_entry) -> String.equal a.id id)
        items
  | None -> None

(* An embed without its own label is named by the artifact's title. A missing
   artifact is not in the list, so its title cannot be read there. *)
let wiki_page_names_artifacts_by_title (detail : Wire_wiki.wiki_page_detail) =
  List.exists
    (fun (embed : Wire_wiki.wiki_embed) ->
      match (embed.target, embed.label) with
      | Wire_wiki.Embed_artifact { exists = Some true | None; _ }, None -> true
      | Wire_wiki.Embed_artifact { exists = Some false; _ }, None
      | Wire_wiki.Embed_artifact _, Some _
      | ( ( Wire_wiki.Embed_wiki _
          | Wire_wiki.Embed_media _
          | Wire_wiki.Embed_invalid
          | Wire_wiki.Embed_unsupported ),
          (Some _ | None) ) ->
          false)
    detail.embeds

let wiki_markdown_embeds ~lang t (detail : Wire_wiki.wiki_page_detail) =
  let say ~ko ~en = Say.resolve lang (Say.make ~ko ~en) in
  let named ~ko ~en name = Printf.sprintf "%s: %s" (say ~ko ~en) name in
  let title_of slug =
    Option.bind (Observed.to_option t.Knowledge_state.wiki_index) (fun (idx : Wire_wiki.wiki_index) ->
        List.find_map
          (fun (p : Wire_wiki.wiki_page_summary) ->
            if String.equal p.slug slug then Some p.title else None)
          idx.pages)
  in
  let graphics =
    match (Masc_tui_term.Probe.current_observation ()).graphics with
    | Some Masc_tui_term.Probe.Graphics_supported -> true
    | Some (Masc_tui_term.Probe.Graphics_refused _) | None -> false
  in
  List.filter_map
    (fun (embed : Wire_wiki.wiki_embed) ->
      let shown : Masc_tui_ui.Markdown.embed_shown option =
        match embed.target with
        | Wire_wiki.Embed_wiki { slug; exists = true } ->
            let label =
              match embed.label with
              | Some label -> label
              | None -> Option.value (title_of slug) ~default:slug
            in
            Some (Embed_link { label; uri = wiki_embed_uri slug })
        | Wire_wiki.Embed_wiki { slug; _ } ->
            Some
              (Embed_note
                 (named ~ko:"없는 쪽" ~en:"Missing page" (Option.value embed.label ~default:slug)))
        | Wire_wiki.Embed_artifact { id; exists } ->
            let name =
              match embed.label with
              | Some label -> label
              | None ->
                  Option.fold (artifact_by_id t id) ~none:id
                    ~some:(fun (entry : Wire_artifacts.artifact_entry) -> entry.title)
            in
            Some
              (Embed_note
                 (match exists with
                 | Some true -> named ~ko:"산출물" ~en:"Artifact" name
                 | Some false -> named ~ko:"없는 산출물" ~en:"Missing artifact" name
                 | None -> named ~ko:"확인하지 못한 산출물" ~en:"Unchecked artifact" name))
        | Wire_wiki.Embed_media { sha256; media = Media_ready { path } } ->
            Some
              (Embed_image
                 {
                   label =
                     named ~ko:"이미지" ~en:"Image"
                       (Option.value embed.label ~default:(String.sub sha256 0 (Int.min 12 (String.length sha256))));
                   path;
                   rows = (if graphics then wiki_image_rows else 0);
                   fallback =
                     say ~ko:"이미지를 불러오는 중입니다."
                       ~en:"Loading the image.";
                 })
        | Wire_wiki.Embed_media { sha256; media = Media_missing } ->
            Some
              (Embed_note
                 (named ~ko:"없는 이미지" ~en:"Missing image" (Option.value embed.label ~default:sha256)))
        | Wire_wiki.Embed_media { sha256; media = Media_unavailable } ->
            Some
              (Embed_note
                 (named ~ko:"확인하지 못한 이미지" ~en:"Unchecked image"
                    (Option.value embed.label ~default:sha256)))
        | Wire_wiki.Embed_invalid | Wire_wiki.Embed_unsupported -> None
      in
      Option.map (fun shown -> { Masc_tui_ui.Markdown.raw = embed.raw; shown }) shown)
    detail.embeds

let selected_wiki_link ~slug t =
  Option.bind (Knowledge_memory_reading.wiki_reading_for ~slug t) (fun reading -> reading.Knowledge_state.selected_link)

let wiki_trail ~slug t =
  match Knowledge_memory_reading.wiki_reading_for ~slug t with
  | Some reading -> reading.Knowledge_state.trail
  | None -> []

let select_wiki_link ~slug link t =
  let trail = wiki_trail ~slug t in
  {
    t with
    Knowledge_state.wiki_reading = Some { Knowledge_state.reading_page = slug; selected_link = link; trail };
  }

let follow_wiki_link ~from ~link ~target t =
  let stop =
    {
      Knowledge_state.stop_page = from;
      stop_scroll = t.Knowledge_state.detail_scroll_offset;
      stop_link = Some link;
    }
  in
  let trail = stop :: wiki_trail ~slug:from t in
  let next = select_wiki_slug ~slug:target t in
  {
    next with
    Knowledge_state.wiki_reading = Some { Knowledge_state.reading_page = target; selected_link = None; trail };
  }

let wiki_link_back ~slug t =
  match wiki_trail ~slug t with
  | [] -> None
  | stop :: trail ->
      let next = select_wiki_slug ~slug:stop.Knowledge_state.stop_page t in
      Some
        {
          next with
          Knowledge_state.detail_scroll_offset = stop.Knowledge_state.stop_scroll;
          wiki_reading =
            Some
              {
                Knowledge_state.reading_page = stop.Knowledge_state.stop_page;
                selected_link = stop.Knowledge_state.stop_link;
                trail;
              };
        }

let select_artifact_by_id ~id_or_sha t =
  let base0 = Knowledge_state.set_tab_raw Nav.Knowledge_artifacts t in
  let find_idx items =
    let rec loop i = function
      | [] -> None
      | (a : Wire_artifacts.artifact_entry) :: rest ->
          if String.equal a.id id_or_sha || String.equal a.body.sha256 id_or_sha
          then Some i
          else loop (i + 1) rest
    in
    loop 0 items
  in
  let base1 =
    match find_idx (artifacts_filtered base0) with
    | Some _ -> base0
    | None -> { base0 with Knowledge_state.filter_query = "" }
  in
  let selected_index =
    match find_idx (artifacts_filtered base1) with
    | Some idx -> idx
    | None -> base1.Knowledge_state.selected_index
  in
  let scroll_offset =
    Store_scroll.adjust_scroll ~viewport_rows:Store_scroll.default_viewport_rows
      ~scroll:base1.Knowledge_state.scroll_offset selected_index
  in
  let updated =
    {
      base1 with
      selected_index;
      scroll_offset;
      Knowledge_state.detail_scroll_offset = 0;
      Knowledge_state.artifact_search_query = "";
      Knowledge_state.artifact_search_match_idx = 0;
    }
  in
  match
    List.find_opt
      (fun (a : Wire_artifacts.artifact_entry) ->
        String.equal a.id id_or_sha || String.equal a.body.sha256 id_or_sha)
      (artifacts_filtered base1)
  with
  | Some a -> record_doc_tab (Knowledge_state.Tab_artifact a.id) updated
  | None -> (
      match active_doc_tab_for Nav.Knowledge_artifacts updated with
      | Some (Knowledge_state.Tab_artifact act) ->
          sync_artifact_selection_to_id ~allow_clear_filter:false act updated
      | Some (Knowledge_state.Tab_wiki _) | None -> updated)

let doc_tab_label t = function
  | Knowledge_state.Tab_wiki slug -> (
      let title_opt =
        Option.bind (Observed.to_option t.Knowledge_state.wiki_index)
          (fun (idx : Wire_wiki.wiki_index) ->
            List.find_map
              (fun (p : Wire_wiki.wiki_page_summary) ->
                if String.equal p.slug slug then Some p.title else None)
              idx.pages)
      in
      match title_opt with
      | Some title when not (String.equal (String.trim title) "") -> title
      | Some _ | None -> slug)
  | Knowledge_state.Tab_artifact id -> (
      match artifact_by_id t id with
      | Some a when not (String.equal (String.trim a.title) "") -> a.title
      | Some _ | None -> id)

let sync_selection_to_doc_tab ~allow_clear_filter (key : Knowledge_state.doc_tab_key) t =
  match (key, t.Knowledge_state.active_tab) with
  | Knowledge_state.Tab_wiki slug, Nav.Knowledge_wiki ->
      sync_wiki_selection_to_slug ~allow_clear_filter slug t
  | Knowledge_state.Tab_artifact id, Nav.Knowledge_artifacts ->
      sync_artifact_selection_to_id ~allow_clear_filter id t
  | Knowledge_state.Tab_wiki _, (Nav.Knowledge_board | Nav.Knowledge_artifacts | Nav.Knowledge_memory | Nav.Knowledge_studio)
  | Knowledge_state.Tab_artifact _, (Nav.Knowledge_board | Nav.Knowledge_wiki | Nav.Knowledge_memory | Nav.Knowledge_studio) ->
      t

let open_doc_tab (key : Knowledge_state.doc_tab_key) t =
  if
    String.equal (String.trim (Knowledge_state.doc_tab_id key)) ""
    || not (doc_exists_in_backing_list t key)
  then t
  else
    let t1 = record_doc_tab key t in
    sync_selection_to_doc_tab ~allow_clear_filter:true key t1

let close_doc_tab (key : Knowledge_state.doc_tab_key) t =
  let domain, tabs =
    match key with
    | Knowledge_state.Tab_wiki _ -> (Nav.Knowledge_wiki, t.Knowledge_state.wiki_doc_tabs)
    | Knowledge_state.Tab_artifact _ -> (Nav.Knowledge_artifacts, t.Knowledge_state.artifact_doc_tabs)
  in
  match index_of_doc_tab key tabs.Knowledge_state.open_tabs with
  | None -> t
  | Some idx -> (
      let remaining =
        List.filter (fun k -> not (Knowledge_state.equal_doc_tab_key k key)) tabs.Knowledge_state.open_tabs
      in
      let closing_active =
        Option.equal Knowledge_state.equal_doc_tab_key tabs.Knowledge_state.active (Some key)
      in
      let next_active =
        if not closing_active then tabs.Knowledge_state.active
        else if remaining = [] then None
        else if idx < List.length remaining then List.nth_opt remaining idx
        else List.nth_opt remaining (idx - 1)
      in
      let next_tabs = { Knowledge_state.open_tabs = remaining; active = next_active } in
      let t1 =
        match key with
        | Knowledge_state.Tab_wiki _ -> { t with Knowledge_state.wiki_doc_tabs = next_tabs }
        | Knowledge_state.Tab_artifact _ -> { t with Knowledge_state.artifact_doc_tabs = next_tabs }
      in
      let t2 = prune_domain_tabs domain t1 in
      if closing_active then
        match active_doc_tab_for domain t2 with
        | Some fallback ->
            sync_selection_to_doc_tab ~allow_clear_filter:true fallback t2
        | None -> t2
      else t2)

let activate_doc_tab (key : Knowledge_state.doc_tab_key) t =
  let tabs =
    match key with
    | Knowledge_state.Tab_wiki _ -> t.Knowledge_state.wiki_doc_tabs
    | Knowledge_state.Tab_artifact _ -> t.Knowledge_state.artifact_doc_tabs
  in
  if not (List.exists (Knowledge_state.equal_doc_tab_key key) tabs.Knowledge_state.open_tabs) then t
  else if not (doc_exists_in_backing_list t key) then close_doc_tab key t
  else
    let t1 =
      if Option.equal Knowledge_state.equal_doc_tab_key tabs.Knowledge_state.active (Some key) then t
      else
        let next_tabs = { tabs with Knowledge_state.active = Some key } in
        match key with
        | Knowledge_state.Tab_wiki _ -> { t with Knowledge_state.wiki_doc_tabs = next_tabs }
        | Knowledge_state.Tab_artifact _ -> { t with Knowledge_state.artifact_doc_tabs = next_tabs }
    in
    sync_selection_to_doc_tab ~allow_clear_filter:true key t1

let cycle_doc_tab dir t =
  match t.Knowledge_state.active_tab with
  | Nav.Knowledge_wiki | Nav.Knowledge_artifacts -> (
      let t0 = prune_domain_tabs t.Knowledge_state.active_tab t in
      let tabs = Knowledge_state.doc_tabs_for t0.Knowledge_state.active_tab t0 in
      let len = List.length tabs.Knowledge_state.open_tabs in
      if len = 0 then t0
      else
        let next_idx =
          match tabs.Knowledge_state.active with
          | Some act ->
              let cur_idx =
                Option.value ~default:0 (index_of_doc_tab act tabs.Knowledge_state.open_tabs)
              in
              let delta = match dir with Keymap.Next -> 1 | Keymap.Prev -> -1 in
              ((cur_idx + delta) mod len + len) mod len
          | None -> (
              match dir with
              | Keymap.Next -> 0
              | Keymap.Prev -> len - 1)
        in
        match List.nth_opt tabs.Knowledge_state.open_tabs next_idx with
        | Some target -> activate_doc_tab target t0
        | None -> t0)
  | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> t

let close_active_doc_tab t =
  match t.Knowledge_state.active_tab with
  | Nav.Knowledge_wiki | Nav.Knowledge_artifacts -> (
      match active_doc_tab_for t.Knowledge_state.active_tab t with
      | Some key -> close_doc_tab key t
      | None -> t)
  | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> t

let artifact_observation_for_entry (a : Wire_artifacts.artifact_entry) t =
  let slot = t.Knowledge_state.active_artifact_detail in
  let matches =
    match slot with
    | Observed.Value { data; _ } -> String.equal data.artifact.id a.id
    | Observed.Loading _ | Observed.Failed _ | Observed.Absent | Observed.Unreported ->
        Option.equal String.equal t.active_artifact_detail_target (Some a.id)
  in
  if matches then slot else Observed.unreported

let artifact_detail_for_entry a t =
  Observed.to_option (artifact_observation_for_entry a t)

let artifact_detail_for_sharing a t =
  let slot = artifact_observation_for_entry a t in
  if Observed.is_stale slot then None else Observed.to_option slot

let shown_artifact t =
  Option.map
    (fun (listed : Wire_artifacts.artifact_entry) ->
      match artifact_detail_for_entry listed t with
      | Some detail -> detail.artifact
      | None -> listed)
    (selected_artifact t)

let artifact_revision_to_read (a : Wire_artifacts.artifact_entry) t =
  match t.Knowledge_state.pending_artifact_revision with
  | Some (id, revision) when String.equal id a.id -> revision
  | Some _ | None -> (
      match artifact_detail_for_entry a t with
      | Some detail
        when List.exists
               (fun (r : Wire_artifacts.artifact_revision_summary) ->
                 r.revision > detail.artifact.revision)
               detail.revisions ->
          Some detail.artifact.revision
      | Some _ | None -> None)

let artifact_detail_failure_for_entry a t =
  match artifact_observation_for_entry a t with
  | Observed.Failed { reason; _ } -> Some reason
  | Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Unreported -> None

let selected_artifact_detail t =
  match selected_artifact t with
  | Some a -> artifact_observation_for_entry a t
  | None -> Observed.unreported

let artifact_revision_step ~delta t =
  match Observed.to_option (selected_artifact_detail t) with
  | None -> None
  | Some d ->
      let revs =
        d.revisions
        |> List.map (fun (r : Wire_artifacts.artifact_revision_summary) -> r.revision)
        |> List.sort_uniq Int.compare
      in
      let rec index_of i = function
        | [] -> None
        | r :: rest ->
            if Int.equal r d.artifact.revision then Some i else index_of (i + 1) rest
      in
      (match index_of 0 revs with
      | None -> None
      | Some idx ->
          let target_idx = idx + delta in
          if target_idx < 0 || target_idx >= List.length revs then None
          else
            Option.map
              (fun rev -> (d.artifact.id, rev))
              (List.nth_opt revs target_idx))

let apply_artifact_detail ~observed_at (detail : Wire_artifacts.published_artifact_detail) t =
  let detail =
    match Observed.to_option (artifact_observation_for_entry detail.artifact t) with
    | None -> detail
    | Some previous ->
        match newer_share previous detail.sharing with
        | Some newer -> { detail with sharing = Some newer }
        | None -> detail
  in
  {
    t with
    Knowledge_state.active_artifact_detail =
      Observed.settle (Observed.answer ~observed_at detail) t.Knowledge_state.active_artifact_detail;
    active_artifact_detail_target = Some detail.artifact.id;
    pending_artifact_revision = None;
  }

let apply_earlier_artifact_body ~observed_at
    (detail : Wire_artifacts.published_artifact_detail) t =
  (* A reader may have stepped to another revision during the write. Keep
     that body, but never take sharing from a read that predates the reply. *)
  let previous = artifact_detail_for_sharing detail.artifact t in
  let sharing = Option.bind previous (fun d -> d.sharing) in
  let next = apply_artifact_detail ~observed_at { detail with sharing } t in
  match previous with
  | Some _ -> next
  | None -> invalidate_artifact_share ~id:detail.artifact.id next

let mark_artifact_detail_failed ~target ~at ~reason ~retryable t =
  let target = Some target in
  {
    t with
    Knowledge_state.active_artifact_detail =
      Knowledge_state.settle_failed ~reason ~retryable ~at
        (if Option.equal String.equal t.Knowledge_state.active_artifact_detail_target target then
           t.Knowledge_state.active_artifact_detail
         else Observed.unreported);
    active_artifact_detail_target = target;
    pending_artifact_revision = None;
  }
