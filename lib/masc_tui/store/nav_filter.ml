open Masc_tui_core

let current_filter_query (m : Model.t) =
  match m.nav.overlay with
  | Some Nav.Incidents -> m.incidents.filter_query
  | Some (Nav.Settings _) -> m.config.search_query
  | Some Nav.Help -> m.nav.help_filter_query
  | Some
      ( Nav.Palette
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.System_gate _ )
  | None ->
      if Pane_focus.is_artifact_doc_search_active m then
        m.knowledge.artifact_search_query
      else if Pane_focus.is_keeper_config_active m then m.config.search_query
      else
        match m.nav.workspace with
        | Nav.Pulse | Nav.Keepers -> m.fleet.filter_query
        | Nav.Work -> m.work.filter_query
        | Nav.Knowledge -> m.knowledge.filter_query
        | Nav.Runtime -> m.runtime.filter_query
        | Nav.Infra -> m.infra.filter_query

(* The changes panel answers for one repository. When a step leaves the
   Repos cursor on a repository the slot does not answer for (a cursor move,
   a filter edit), point the slot at it and ask for its activity. *)
let follow_selected_repository (m : Model.t) =
  let shown =
    Nav.equal_workspace m.nav.workspace Nav.Infra
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_repos_changes
  in
  let slot_answers_for repo_id =
    match m.infra.repo_activity with
    | Some slot -> String.equal slot.repo_id repo_id
    | None -> false
  in
  match Infra_store.selected_repository m.infra with
  | Some repo when shown && not (slot_answers_for repo.id) ->
      let detail_cmds =
        let obs = Infra_store.repository_detail_for ~repo_id:repo.id m.infra in
        if Observed.is_value obs && not (Observed.is_stale obs) then []
        else
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req = Cmd.Get_repository_detail { repo_id = repo.id };
              };
          ]
      in
      ( {
          m with
          infra = Infra_store.request_repo_activity ~repo_id:repo.id m.infra;
        },
        Cmd.Http_get
          {
            epoch = m.epoch;
            req = Cmd.Get_repository_activity { repo_id = repo.id };
          }
        :: detail_cmds )
  | Some _ | None -> (m, [])

let set_active_filter_query q (m : Model.t) =
  let updated =
    match m.nav.overlay with
    | Some Nav.Incidents ->
        { m with incidents = Incidents.set_filter q m.incidents }
    | Some (Nav.Settings _) ->
        { m with config = Config_store.set_search_query q m.config }
    | Some Nav.Help ->
        {
          m with
          nav = { m.nav with help_filter_query = q; help_scroll_offset = 0 };
        }
    | Some
        ( Nav.Palette
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Account
        | Nav.System_gate _ )
    | None ->
        if Pane_focus.is_artifact_doc_search_active m then
          { m with knowledge = Knowledge_documents_store.set_artifact_search q m.knowledge }
        else if Pane_focus.is_keeper_config_active m then
          {
            m with
            nav = { m.nav with keeper_detail_scroll_offset = 0 };
            config = Config_store.set_search_query q m.config;
          }
        else
          match m.nav.workspace with
          | Nav.Pulse | Nav.Keepers ->
              { m with fleet = Fleet_roster.set_filter q m.fleet }
          | Nav.Work ->
              let work = Work_store.set_filter q m.work in
              let attention =
                if Nav.equal_work_tab work.active_tab Nav.Work_inbox then
                  Attention.sync_selection ~query:work.filter_query m.attention
                else m.attention
              in
              { m with work; attention }
          | Nav.Knowledge ->
              { m with knowledge = Knowledge_store.set_filter q m.knowledge }
          | Nav.Runtime ->
              { m with runtime = Runtime_store.set_filter q m.runtime }
          | Nav.Infra -> { m with infra = Infra_store.set_filter q m.infra }
  in
  let max_pane = max 0 (Pane_layout.focusable_pane_count updated - 1) in
  let next, commands =
    follow_selected_repository
      (if updated.nav.pane_index > max_pane then
         { updated with nav = { updated.nav with pane_index = max_pane } }
       else updated)
  in
  if View_fetches.sandbox_selection_changed ~before:m next then
    next, commands @ View_fetches.sandbox_detail_fetch next
  else next, commands

(* The server searches the Wiki pages. Its answer stays with the filter, so a
   filter that already has one is not asked again. *)
let wiki_search (m : Model.t) =
  let query = String.trim m.knowledge.filter_query in
  let filters_wiki =
    Option.is_none m.nav.overlay
    && Nav.equal_workspace m.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_wiki
  in
  if
    filters_wiki
    && (not (String.equal query ""))
    && Option.is_none
         (Knowledge_documents_store.wiki_search_matching_query m.knowledge)
  then
    [
      Cmd.Http_get
        { epoch = m.epoch; req = View_fetches.wiki_search_read query };
    ]
  else []

let edit change m =
  let same_search a b =
    let words text = String.lowercase_ascii (String.trim text) in
    String.equal (words a) (words b)
  in
  let before = current_filter_query m in
  let after = change before in
  let m, cmds = set_active_filter_query after m in
  (m, if same_search before after then cmds else cmds @ wiki_search m)
