open Masc_tui_core
open Masc_tui_protocol

let keeper_facts_categories (facts : Wire_keeper_memory.keeper_memory_facts) :
    (string * Wire_keeper_memory.keeper_ordinary_fact list) list =
  let ordinary_facts =
    match facts.ordinary with
    | Wire_keeper_memory.Memory_store_present om -> om.facts
    | Wire_keeper_memory.Memory_store_absent
    | Wire_keeper_memory.Memory_store_read_error _ ->
        []
  in
  let tbl : (string, Wire_keeper_memory.keeper_ordinary_fact list) Hashtbl.t =
    Hashtbl.create 8
  in
  List.iter
    (fun (f : Wire_keeper_memory.keeper_ordinary_fact) ->
      let raw_cat = Wire_keeper_memory.memory_fact_category_to_string f.category in
      let cat =
        if String.equal (String.trim raw_cat) "" then "general" else raw_cat
      in
      let prev = Option.value ~default:[] (Hashtbl.find_opt tbl cat) in
      Hashtbl.replace tbl cat (f :: prev))
    ordinary_facts;
  Hashtbl.fold (fun cat xs acc -> (cat, List.rev xs) :: acc) tbl []
  |> List.sort (fun (a, _) (b, _) -> String.compare a b)

type diagram_launch_target =
  | Launch_event of {
      activity : Wire_keeper_memory.keeper_memory_activity;
      selected : Wire_keeper_memory.memory_activity_event;
    }
  | Launch_category_graph of {
      facts : Wire_keeper_memory.keeper_memory_facts;
      internals : Wire_keeper_memory_journal.memory_os_internals option;
      focus_id : string option;
    }
  | Launch_merge_pipeline of {
      activity : Wire_keeper_memory.keeper_memory_activity;
      facts : Wire_keeper_memory.keeper_memory_facts option;
      selected_event_id : string option;
    }
  | Launch_merge_metrics of {
      chart_kind : Masc_tui_ui.Memory_lineage.merge_chart_kind;
      facts : Wire_keeper_memory.keeper_memory_facts option;
      activity : Wire_keeper_memory.keeper_memory_activity option;
    }
  | Launch_world_graph of Wire_world_memory.world_memory

let effective_activity_for ~keeper (k : Knowledge_state.t) =
  Observed.to_option (Knowledge_memory_store.keeper_memory_activity_for ~keeper k)

let effective_facts_for ~keeper (k : Knowledge_state.t) =
  Observed.to_option (Knowledge_memory_store.keeper_memory_facts_for ~keeper k)

let effective_internals_for ~keeper (k : Knowledge_state.t) =
  Observed.to_option (Knowledge_memory_store.memory_os_internals_for ~keeper k)

let ordinary_fact_by_id ~keeper ~memory_id (k : Knowledge_state.t) =
  match effective_facts_for ~keeper k with
  | Some ({ ordinary = Wire_keeper_memory.Memory_store_present om; _ } as facts) ->
      List.find_opt
        (fun (f : Wire_keeper_memory.keeper_ordinary_fact) ->
          String.equal f.memory_id memory_id)
        om.facts
      |> Option.map (fun f -> (facts, f))
  | Some
      {
        ordinary =
          Wire_keeper_memory.Memory_store_absent
          | Wire_keeper_memory.Memory_store_read_error _;
        _;
      }
  | None ->
      None

let present_ordinary_facts_for ~keeper (k : Knowledge_state.t) =
  match effective_facts_for ~keeper k with
  | Some ({ ordinary = Wire_keeper_memory.Memory_store_present om; _ } as facts) ->
      if om.facts = [] then None else Some (facts, om)
  | Some
      {
        ordinary =
          Wire_keeper_memory.Memory_store_absent
          | Wire_keeper_memory.Memory_store_read_error _;
        _;
      }
  | None ->
      None

let selected_facts_tree_category_graph ~keeper (k : Knowledge_state.t) =
  match present_ordinary_facts_for ~keeper k with
  | Some (facts, _) ->
      let cats = keeper_facts_categories facts in
      let focus_id =
        match
          List.nth_opt cats (Text_util.clamp_index (List.length cats) k.facts_selected_index)
        with
        | Some (_, (f : Wire_keeper_memory.keeper_ordinary_fact) :: _) ->
            Some f.memory_id
        | Some (_, []) | None -> None
      in
      Some
        (Launch_category_graph
           {
             facts;
             internals = effective_internals_for ~keeper k;
             focus_id;
           })
  | None -> None

let target_for_ordinary_fact ~keeper ~k ~act_opt ~facts
    (fact : Wire_keeper_memory.keeper_ordinary_fact) =
  match
    Option.bind act_opt (fun act ->
        Memory_diagram.find_latest_event_for_fact ~memory_id:fact.memory_id act
        |> Option.map (fun ev -> (act, ev)))
  with
  | Some (activity, selected) -> Launch_event { activity; selected }
  | None ->
      Launch_category_graph
        {
          facts;
          internals = effective_internals_for ~keeper k;
          focus_id = Some fact.memory_id;
        }

let selected_event_of_activity ~keeper (act : Wire_keeper_memory.keeper_memory_activity)
    (k : Knowledge_state.t) =
  match Knowledge_memory_store.selected_activity_event_for ~keeper k with
  | Some ev -> Some ev
  | None -> (
      match act.events with
      | [] -> None
      | evs ->
          List.nth_opt evs
            (Text_util.clamp_index (List.length evs) k.selected_activity_index))

let equal_merge_chart_kind a b =
  match a, b with
  | Masc_tui_ui.Memory_lineage.Chart_categories,
    Masc_tui_ui.Memory_lineage.Chart_categories
  | Masc_tui_ui.Memory_lineage.Chart_merge_velocity,
    Masc_tui_ui.Memory_lineage.Chart_merge_velocity ->
      true
  | Masc_tui_ui.Memory_lineage.Chart_categories,
    Masc_tui_ui.Memory_lineage.Chart_merge_velocity
  | Masc_tui_ui.Memory_lineage.Chart_merge_velocity,
    Masc_tui_ui.Memory_lineage.Chart_categories ->
      false

let max_activity_revision (act : Wire_keeper_memory.keeper_memory_activity) =
  List.fold_left
    (fun acc (ev : Wire_keeper_memory.memory_activity_event) ->
      Int.max acc ev.revision)
    0 act.events

let launch_memory_diagram_chart ~now ~keeper ~(content_rect : Rect.t) ~kind
    ~mode ~source ~event_identity ~revision ~chart (m : Model.t) =
  let ko = Say.equal_lang m.lang Say.Lang_ko in
  let max_width = Int.max 24 content_rect.w in
  let pele_timeout_s =
    Option.bind (Observed.to_option m.config.preferences)
      (fun prefs -> prefs.Wire_config.pele_timeout_s)
    |> Option.value ~default:Wire_config.default_pele_timeout_s
  in
  let now_unix = m.freshness.last_wall_unix in
  let copy_source =
    Memory_diagram.copy_source_of_chart ~tz_offset_sec:m.tz_offset_sec ~ko
      ~now:now_unix ~keeper_name:keeper ~max_width ~kind ~mode chart
  in
  let request_id =
    Knowledge_memory_store.next_memory_diagram_request_id m.knowledge
  in
  let state : Knowledge_state.memory_diagram_state =
    {
      request_id;
      keeper;
      event_identity;
      source;
      revision;
      kind;
      mode;
      render =
        Knowledge_state.Diagram_rendering
          { phase = Preparing_diagram; started_at = now };
      scroll = 0;
      copy_source;
    }
  in
  let knowledge = Knowledge_memory_store.open_memory_diagram state m.knowledge in
  let nav =
    match Model.active_inspector m, m.nav.workspace with
    | None, (Nav.Knowledge | Nav.Keepers)
      when (not (Model.is_zoomed_active m)) && Pane_layout.focusable_pane_count m > 1 ->
        { m.nav with pane_index = 1 }
    | ( None
      , ( Nav.Pulse
        | Nav.Work
        | Nav.Knowledge
        | Nav.Keepers
        | Nav.Runtime
        | Nav.Infra ) )
    | ( Some _
      , ( Nav.Pulse
        | Nav.Work
        | Nav.Knowledge
        | Nav.Keepers
        | Nav.Runtime
        | Nav.Infra ) ) ->
        m.nav
  in
  let cmd =
    Cmd.Render_memory_diagram
      {
        epoch = m.epoch;
        request_id;
        keeper;
        event_identity;
        kind;
        mode;
        theme_preset = m.theme_preset;
        ko;
        tz_offset_sec = m.tz_offset_sec;
        now_unix;
        max_width;
        pele_timeout_s;
        chart;
      }
  in
  ({ m with nav; knowledge }, [ cmd ])

let launch_memory_diagram_target ~now ~keeper ~(content_rect : Rect.t) ~kind
    ~mode ~target (m : Model.t) =
  match target with
  | Launch_event { activity; selected } -> (
      let facts = effective_facts_for ~keeper m.knowledge in
      match Memory_diagram.chart_of_activity ~keeper ~activity ~facts ~selected with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"선택한 변천 이벤트의 기억 계보를 구성할 수 없습니다"
                 ~en:"Could not build lineage chart for selected evolution event")
              m
          , [] )
      | Some chart ->
          launch_memory_diagram_chart ~now ~keeper ~content_rect ~kind ~mode
            ~source:(Knowledge_state.Diagram_source_event selected.identity)
            ~event_identity:selected.identity ~revision:selected.revision
            ~chart:(Masc_tui_ui.Memory_lineage.Single_lineage chart)
            m)
  | Launch_category_graph { facts; internals; focus_id } -> (
      match
        Memory_diagram.category_graph_of_facts ~keeper ~facts ?internals
          ?focus_id ()
      with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"카테고리 기억 그래프를 구성할 수 없습니다"
                 ~en:"Could not build category memory graph")
              m
          , [] )
      | Some cg ->
          let event_identity =
            match focus_id with
            | Some id -> "category:" ^ id
            | None -> "category:all"
          in
          launch_memory_diagram_chart ~now ~keeper ~content_rect
            ~kind:Knowledge_state.Diagram_category_graph ~mode
            ~source:(Knowledge_state.Diagram_source_category_graph focus_id)
            ~event_identity ~revision:cg.revision
            ~chart:(Masc_tui_ui.Memory_lineage.Category_graph cg) m)
  | Launch_merge_pipeline { activity; facts; selected_event_id } -> (
      match
        Memory_diagram.merge_pipeline_of_activity ~keeper ~activity ?facts
          ?selected_event_id ()
      with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"기억 병합 파이프라인 그래프를 구성할 수 없습니다"
                 ~en:"Could not build memory merge pipeline graph")
              m
          , [] )
      | Some mg ->
          let event_identity =
            match selected_event_id with
            | Some id -> "merge:" ^ id
            | None -> "merge:all"
          in
          launch_memory_diagram_chart ~now ~keeper ~content_rect
            ~kind:Knowledge_state.Diagram_merge_pipeline ~mode
            ~source:
              (Knowledge_state.Diagram_source_merge_pipeline selected_event_id)
            ~event_identity ~revision:(max_activity_revision activity)
            ~chart:(Masc_tui_ui.Memory_lineage.Merge_pipeline mg) m)
  | Launch_merge_metrics { chart_kind; facts; activity } -> (
      match
        Memory_diagram.merge_metrics_of_keeper ~keeper ~kind:chart_kind ~facts
          ~activity
      with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"기억 병합 지표 차트를 구성할 수 없습니다"
                 ~en:"Could not build memory merge metrics chart")
              m
          , [] )
      | Some mc ->
          let event_identity =
            match chart_kind with
            | Masc_tui_ui.Memory_lineage.Chart_categories ->
                "metrics:categories"
            | Masc_tui_ui.Memory_lineage.Chart_merge_velocity ->
                "metrics:velocity"
          in
          let revision =
            match facts with
            | Some { ordinary = Wire_keeper_memory.Memory_store_present om; _ } ->
                om.revision
            | Some
                {
                  ordinary =
                    Wire_keeper_memory.Memory_store_absent
                    | Wire_keeper_memory.Memory_store_read_error _;
                  _;
                }
            | None -> (
                match activity with
                | Some act -> max_activity_revision act
                | None -> 0)
          in
          launch_memory_diagram_chart ~now ~keeper ~content_rect
            ~kind:Knowledge_state.Diagram_merge_metrics ~mode
            ~source:(Knowledge_state.Diagram_source_merge_metrics chart_kind)
            ~event_identity ~revision
            ~chart:(Masc_tui_ui.Memory_lineage.Merge_metrics_chart mc) m)
  | Launch_world_graph wm -> (
      match Memory_diagram.world_graph_of_world_memory wm with
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:"월드 메모리 주장이 없어 그래프를 열 수 없습니다"
                 ~en:"No world memory claims available for graph")
              m
          , [] )
      | Some wg ->
          launch_memory_diagram_chart ~now
            ~keeper:Knowledge_state.world_diagram_scope_key ~content_rect
            ~kind:Knowledge_state.Diagram_world_graph ~mode
            ~source:Knowledge_state.Diagram_source_world_graph
            ~event_identity:"world:graph" ~revision:(List.length wg.claims)
            ~chart:(Masc_tui_ui.Memory_lineage.World_graph wg) m)

let resolve_source_target ~keeper_opt ~source (m : Model.t) =
  match keeper_opt, source with
  | None, Knowledge_state.Diagram_source_world_graph -> (
      match Observed.to_option m.knowledge.world_memory with
      | Some wm when wm.claims <> [] -> Some (Launch_world_graph wm)
      | Some _ | None -> None)
  | ( None
    , ( Knowledge_state.Diagram_source_event _
      | Knowledge_state.Diagram_source_category_graph _
      | Knowledge_state.Diagram_source_merge_pipeline _
      | Knowledge_state.Diagram_source_merge_metrics _ ) ) ->
      None
  | Some _, Knowledge_state.Diagram_source_world_graph -> None
  | Some keeper, Knowledge_state.Diagram_source_event ev_id ->
      let act_opt = effective_activity_for ~keeper m.knowledge in
      Option.bind act_opt (fun activity ->
          List.find_opt
            (fun (ev : Wire_keeper_memory.memory_activity_event) ->
              String.equal ev.identity ev_id)
            activity.events
          |> Option.map (fun selected -> Launch_event { activity; selected }))
  | Some keeper, Knowledge_state.Diagram_source_category_graph focus_id -> (
      match present_ordinary_facts_for ~keeper m.knowledge with
      | Some (facts, _) ->
          Some
            (Launch_category_graph
               {
                 facts;
                 internals = effective_internals_for ~keeper m.knowledge;
                 focus_id;
               })
      | None -> None)
  | Some keeper, Knowledge_state.Diagram_source_merge_pipeline selected_event_id
    -> (
      match effective_activity_for ~keeper m.knowledge with
      | Some activity when activity.events <> [] ->
          Some
            (Launch_merge_pipeline
               {
                 activity;
                 facts = effective_facts_for ~keeper m.knowledge;
                 selected_event_id;
               })
      | Some _ | None -> None)
  | Some keeper, Knowledge_state.Diagram_source_merge_metrics chart_kind ->
      let facts = effective_facts_for ~keeper m.knowledge in
      let activity = effective_activity_for ~keeper m.knowledge in
      let has_facts =
        Option.is_some (present_ordinary_facts_for ~keeper m.knowledge)
      in
      let has_act =
        match activity with Some a -> a.events <> [] | None -> false
      in
      let available =
        match chart_kind with
        | Masc_tui_ui.Memory_lineage.Chart_categories -> has_facts
        | Masc_tui_ui.Memory_lineage.Chart_merge_velocity -> has_act
      in
      if available then
        Some (Launch_merge_metrics { chart_kind; facts; activity })
      else None

let open_memory_diagram ~now ~kind (m : Model.t) =
  let requested_mode_for_multi =
    match kind with
    | Knowledge_state.Diagram_formation_tree ->
        Knowledge_state.Diagram_mode_tree
    | Knowledge_state.Diagram_pele_card
    | Knowledge_state.Diagram_category_graph
    | Knowledge_state.Diagram_merge_pipeline
    | Knowledge_state.Diagram_merge_metrics
    | Knowledge_state.Diagram_world_graph ->
        Knowledge_state.Diagram_mode_auto
  in
  match Memory_diagram.active_memory_scope_rect m with
  | None -> (m, [])
  | Some (None, content_rect) -> (
      match Memory_diagram.active_diagram m with
      | Some d -> (
          match resolve_source_target ~keeper_opt:None ~source:d.source m with
          | Some target ->
              launch_memory_diagram_target ~now
                ~keeper:Knowledge_state.world_diagram_scope_key ~content_rect
                ~kind:d.kind ~mode:requested_mode_for_multi ~target m
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"월드 메모리 주장이 없어 그래프를 열 수 없습니다"
                     ~en:"No world memory claims available for graph")
                  m
              , [] ))
      | None -> (
          match Observed.to_option m.knowledge.world_memory with
          | Some wm when wm.claims <> [] ->
              launch_memory_diagram_target ~now
                ~keeper:Knowledge_state.world_diagram_scope_key ~content_rect
                ~kind:Knowledge_state.Diagram_world_graph
                ~mode:requested_mode_for_multi
                ~target:(Launch_world_graph wm) m
          | Some _ ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"월드 메모리 주장이 없어 그래프를 열 수 없습니다"
                     ~en:"No world memory claims available for graph")
                  m
              , [] )
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:"월드 메모리를 불러오는 중입니다..."
                     ~en:"Loading world memory...")
                  m
              , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_world_memory } ] )))
  | Some (Some keeper, content_rect) -> (
      let act_opt = effective_activity_for ~keeper m.knowledge in
      let facts_opt = effective_facts_for ~keeper m.knowledge in
      let facts_loaded = Option.is_some facts_opt in
      let fetch_missing_cmds () =
        let act_cmd =
          if Option.is_none act_opt then
            [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req = Cmd.Get_keeper_memory_activity { keeper; limit = 50 };
                };
            ]
          else []
        in
        let facts_cmd =
          if not facts_loaded then
            [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req = Cmd.Get_keeper_memory_facts { keeper };
                };
            ]
          else []
        in
        act_cmd @ facts_cmd
      in
      (* [.] draws what the operator selected. With no selected journal
         event there is nothing to draw; the first stored fact is a memory
         nobody chose. *)
      let selected_event_target () =
        Option.bind act_opt (fun activity ->
            selected_event_of_activity ~keeper activity m.knowledge
            |> Option.map (fun selected -> Launch_event { activity; selected }))
      in
      let resolve_diff_flow () =
        match m.knowledge.memory_view_mode with
        | Knowledge_state.View_evolution ->
            ( selected_event_target ()
            , false
            , Say.make ~ko:"다이어그램을 열 기억 변천 이벤트가 없습니다"
                ~en:"No memory evolution event available for diagram" )
        | Knowledge_state.View_facts -> (
            match
              Knowledge_memory_store.selected_memory_fact_row ?captures:(Observed.to_option (Pane_focus.memory_prompt_captures ~keeper m)) ~keeper m.knowledge,
              facts_opt
            with
            | Some (Knowledge_state.Fact_ordinary { fact; _ }), Some facts ->
                ( Some
                    (target_for_ordinary_fact ~keeper ~k:m.knowledge ~act_opt
                       ~facts fact)
                , false
                , Say.make ~ko:"다이어그램을 열 일반 기억 사실을 선택하세요"
                    ~en:"Select an ordinary memory fact to open its diagram" )
            | ( Some
                  ( Knowledge_state.Fact_source _
                  | Knowledge_state.Fact_source_invalidation _ )
              , (Some _ | None) ) ->
                ( None
                , true
                , Say.make ~ko:"다이어그램을 열 일반 기억 사실을 선택하세요"
                    ~en:"Select an ordinary memory fact to open its diagram" )
            | Some (Knowledge_state.Fact_ordinary _), None
            | None, (Some _ | None) ->
                ( None
                , facts_loaded
                , Say.make ~ko:"다이어그램을 열 일반 기억 사실을 선택하세요"
                    ~en:"Select an ordinary memory fact to open its diagram" ))
        | Knowledge_state.View_diff ->
            let diff_target =
              let by_id memory_id =
                match
                  Option.bind act_opt (fun activity ->
                      Memory_diagram.find_latest_event_for_fact ~memory_id
                        activity
                      |> Option.map (fun selected ->
                             Launch_event { activity; selected }))
                with
                | Some _ as t -> t
                | None ->
                    ordinary_fact_by_id ~keeper ~memory_id m.knowledge
                    |> Option.map
                         (fun (facts, (fact : Wire_keeper_memory.keeper_ordinary_fact)) ->
                           Launch_category_graph
                             {
                               facts;
                               internals =
                                 effective_internals_for ~keeper m.knowledge;
                               focus_id = Some fact.memory_id;
                             })
              in
              match
                Knowledge_memory_store.selected_memory_diff_item_for
                  ~keeper_opt:(Some keeper) m.knowledge
              with
              | Some (Knowledge_state.Keeper_added f) -> by_id f.memory_id
              | Some (Knowledge_state.Keeper_updated u) -> (
                  match by_id u.after.memory_id with
                  | Some _ as t -> t
                  | None -> by_id u.before.memory_id)
              | Some (Knowledge_state.Keeper_retracted r) -> by_id r.memory_id
              | Some (Knowledge_state.Keeper_invalidated inv) ->
                  by_id inv.memory_id
              | Some
                  ( Knowledge_state.World_current _
                  | Knowledge_state.World_added _
                  | Knowledge_state.World_updated _
                  | Knowledge_state.World_retracted _ ) ->
                  None
              | None -> selected_event_target ()
            in
            ( diff_target
            , false
            , Say.make ~ko:"선택한 기억의 변천 이력이나 현재 사실을 찾을 수 없습니다"
                ~en:"No activity or current fact available for the selected memory" )
      in
      match Memory_diagram.active_diagram m with
      | Some d -> (
          match
            resolve_source_target ~keeper_opt:(Some keeper) ~source:d.source m
          with
          | Some target ->
              let next_kind, next_mode =
                match d.source with
                | Knowledge_state.Diagram_source_event _ -> (kind, d.mode)
                | Knowledge_state.Diagram_source_category_graph _
                | Knowledge_state.Diagram_source_merge_pipeline _
                | Knowledge_state.Diagram_source_merge_metrics _
                | Knowledge_state.Diagram_source_world_graph ->
                    (d.kind, requested_mode_for_multi)
              in
              launch_memory_diagram_target ~now ~keeper ~content_rect
                ~kind:next_kind ~mode:next_mode ~target m
          | None ->
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make ~ko:"선택한 기억 대상을 찾을 수 없습니다"
                     ~en:"Selected memory diagram subject is no longer available")
                  m
              , [] ))
      | None ->
          let is_keeper_surface =
            match Model.active_inspector m with
            | Some _ -> false
            | None -> Nav.equal_workspace m.nav.workspace Nav.Keepers
          in
          let target_opt, explicit_reject, empty_toast =
            match m.knowledge.memory_reading with
            | Some (Knowledge_state.Reading_ordinary_fact row) when String.equal row.keeper keeper ->
                let target = ordinary_fact_by_id ~keeper ~memory_id:row.fact.memory_id m.knowledge
                  |> Option.map (fun (facts, _) -> Launch_category_graph
                     {facts; internals = effective_internals_for ~keeper m.knowledge;
                      focus_id = Some row.fact.memory_id}) in
                target, true, Say.make ~ko:"이 기억의 관계를 확인할 수 없습니다" ~en:"Relations for this memory are unavailable"
            | Some (Knowledge_state.Reading_ordinary_fact _ | Knowledge_state.Reading_activity _
                    | Knowledge_state.Reading_source_fact _ | Knowledge_state.Reading_source_invalidation _
                    | Knowledge_state.Reading_diff_item _)
            | None when is_keeper_surface -> (
              match m.knowledge.keeper_memory_subview with
              | Knowledge_state.Kmem_diff_flow -> resolve_diff_flow ()
              | Knowledge_state.Kmem_facts_tree -> (
                  match selected_facts_tree_category_graph ~keeper m.knowledge with
                  | Some _ as target ->
                      ( target
                      , false
                      , Say.make ~ko:"다이어그램을 열 기억 사실이 없습니다"
                          ~en:"No ordinary memory fact available for diagram" )
                  | None ->
                      ( selected_event_target ()
                      , false
                      , Say.make ~ko:"다이어그램을 열 기억 사실이 없습니다"
                          ~en:"No ordinary memory fact available for diagram" ))
              | Knowledge_state.Kmem_health | Knowledge_state.Kmem_journal ->
                  ( selected_event_target ()
                  , false
                  , Say.make ~ko:"다이어그램을 열 기억 변천 이벤트가 없습니다"
                      ~en:"No memory evolution event available for diagram"
                  )
              )
            | Some (Knowledge_state.Reading_ordinary_fact _ | Knowledge_state.Reading_activity _
                    | Knowledge_state.Reading_source_fact _ | Knowledge_state.Reading_source_invalidation _
                    | Knowledge_state.Reading_diff_item _)
            | None ->
              match m.knowledge.memory_subview with
              | Knowledge_state.Mem_diff_flow -> resolve_diff_flow ()
              | Knowledge_state.Mem_health_ledger | Knowledge_state.Mem_context
                ->
                  ( selected_event_target ()
                  , false
                  , Say.make ~ko:"다이어그램을 열 기억 변천 이벤트가 없습니다"
                      ~en:"No memory evolution event available for diagram"
                  )
          in
          match target_opt with
          | Some target ->
              let initial_mode =
                match target with
                | Launch_event _ -> Knowledge_state.Diagram_mode_auto
                | Launch_category_graph _
                | Launch_merge_pipeline _
                | Launch_merge_metrics _
                | Launch_world_graph _ ->
                    requested_mode_for_multi
              in
              launch_memory_diagram_target ~now ~keeper ~content_rect ~kind
                ~mode:initial_mode ~target m
          | None -> (
              if explicit_reject then
                (Model.with_toast ~now ~level:Model.Toast_info empty_toast m, [])
              else
                match fetch_missing_cmds () with
                | _ :: _ as cmds ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make
                           ~ko:"기억 변천 이력을 불러오는 중입니다..."
                           ~en:"Loading memory evolution activity...")
                        m
                    , cmds )
                | [] ->
                    ( Model.with_toast ~now ~level:Model.Toast_info empty_toast m
                    , [] )))

let cycle_memory_diagram_mode ~now (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (keeper_opt, content_rect)
    when Knowledge_memory_store.memory_diagram_matches_scope ~keeper_opt d -> (
      match resolve_source_target ~keeper_opt ~source:d.source m with
      | Some target ->
          let keeper =
            match keeper_opt with
            | Some k -> k
            | None -> Knowledge_state.world_diagram_scope_key
          in
          let mode = Knowledge_state.next_memory_diagram_mode d.mode in
          launch_memory_diagram_target ~now ~keeper ~content_rect ~kind:d.kind
            ~mode ~target m
      | None -> (m, []))
  | (Some _ | None), (Some _ | None) -> (m, [])

let cycle_memory_diagram_kind ~now (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (Some keeper, content_rect)
    when Knowledge_memory_store.memory_diagram_matches_scope
           ~keeper_opt:(Some keeper) d -> (
      let act_opt = effective_activity_for ~keeper m.knowledge in
      let facts_opt = effective_facts_for ~keeper m.knowledge in
      let internals = effective_internals_for ~keeper m.knowledge in
      let selected_ev_opt =
        match d.source, act_opt with
        | Knowledge_state.Diagram_source_event ev_id, Some activity
        | Knowledge_state.Diagram_source_merge_pipeline (Some ev_id), Some activity -> (
            match
              List.find_opt
                (fun (ev : Wire_keeper_memory.memory_activity_event) ->
                  String.equal ev.identity ev_id)
                activity.events
            with
            | Some ev -> Some (activity, ev)
            | None ->
                selected_event_of_activity ~keeper activity m.knowledge
                |> Option.map (fun ev -> (activity, ev)))
        | ( ( Knowledge_state.Diagram_source_category_graph _
            | Knowledge_state.Diagram_source_merge_pipeline None
            | Knowledge_state.Diagram_source_merge_metrics _
            | Knowledge_state.Diagram_source_world_graph )
          , Some activity ) ->
            selected_event_of_activity ~keeper activity m.knowledge
            |> Option.map (fun ev -> (activity, ev))
        | ( ( Knowledge_state.Diagram_source_event _
            | Knowledge_state.Diagram_source_category_graph _
            | Knowledge_state.Diagram_source_merge_pipeline _
            | Knowledge_state.Diagram_source_merge_metrics _
            | Knowledge_state.Diagram_source_world_graph )
          , None ) ->
            None
      in
      let focus_id =
        match d.source with
        | Knowledge_state.Diagram_source_category_graph fid -> fid
        | Knowledge_state.Diagram_source_event _
        | Knowledge_state.Diagram_source_merge_pipeline _
        | Knowledge_state.Diagram_source_merge_metrics _
        | Knowledge_state.Diagram_source_world_graph -> (
            match Knowledge_memory_store.selected_memory_fact_row ?captures:(Observed.to_option (Pane_focus.memory_prompt_captures ~keeper m)) ~keeper m.knowledge with
            | Some (Knowledge_state.Fact_ordinary { fact; _ }) ->
                Some fact.memory_id
            | Some
                ( Knowledge_state.Fact_source _
                | Knowledge_state.Fact_source_invalidation _ )
            | None ->
                None)
      in
      let event_slots =
        match selected_ev_opt with
        | Some (activity, selected) ->
            [
              ( Knowledge_state.Diagram_pele_card
              , None
              , Launch_event { activity; selected } );
              ( Knowledge_state.Diagram_formation_tree
              , None
              , Launch_event { activity; selected } );
            ]
        | None -> []
      in
      let category_slots =
        match present_ordinary_facts_for ~keeper m.knowledge with
        | Some (facts, _) ->
            [
              ( Knowledge_state.Diagram_category_graph
              , None
              , Launch_category_graph { facts; internals; focus_id } );
            ]
        | None -> []
      in
      let merge_slots =
        match act_opt with
        | Some activity when activity.events <> [] ->
            let selected_event_id =
              Option.map
                (fun (_, (ev : Wire_keeper_memory.memory_activity_event)) ->
                  ev.identity)
                selected_ev_opt
            in
            [
              ( Knowledge_state.Diagram_merge_pipeline
              , None
              , Launch_merge_pipeline
                  { activity; facts = facts_opt; selected_event_id } );
            ]
        | Some _ | None -> []
      in
      let category_metrics_slots =
        if category_slots <> [] then
          [
            ( Knowledge_state.Diagram_merge_metrics
            , Some Masc_tui_ui.Memory_lineage.Chart_categories
            , Launch_merge_metrics
                {
                  chart_kind = Masc_tui_ui.Memory_lineage.Chart_categories;
                  facts = facts_opt;
                  activity = act_opt;
                } );
          ]
        else []
      in
      let velocity_metrics_slots =
        if merge_slots <> [] then
          [
            ( Knowledge_state.Diagram_merge_metrics
            , Some Masc_tui_ui.Memory_lineage.Chart_merge_velocity
            , Launch_merge_metrics
                {
                  chart_kind = Masc_tui_ui.Memory_lineage.Chart_merge_velocity;
                  facts = facts_opt;
                  activity = act_opt;
                } );
          ]
        else []
      in
      let metrics_slots = category_metrics_slots @ velocity_metrics_slots in
      let slots = event_slots @ category_slots @ merge_slots @ metrics_slots in
      match slots with
      | [] | [ _ ] -> (m, [])
      | _ :: _ :: _ ->
          let cur_chart_kind =
            match d.source with
            | Knowledge_state.Diagram_source_merge_metrics ck -> Some ck
            | Knowledge_state.Diagram_source_event _
            | Knowledge_state.Diagram_source_category_graph _
            | Knowledge_state.Diagram_source_merge_pipeline _
            | Knowledge_state.Diagram_source_world_graph ->
                None
          in
          let matches_current (slot_kind, slot_ck, _) =
            Knowledge_state.equal_memory_diagram_kind slot_kind d.kind
            && Option.equal equal_merge_chart_kind slot_ck cur_chart_kind
          in
          let rec find_idx i = function
            | [] -> None
            | hd :: tl -> if matches_current hd then Some i else find_idx (i + 1) tl
          in
          let next_idx =
            match find_idx 0 slots with
            | Some i -> (i + 1) mod List.length slots
            | None -> 0
          in
          let next_kind, _, next_target = List.nth slots next_idx in
          launch_memory_diagram_target ~now ~keeper ~content_rect
            ~kind:next_kind ~mode:d.mode ~target:next_target m)
  | (Some _ | None), (Some ((Some _ | None), _) | None) -> (m, [])

let refresh_open_memory_diagram ~now (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (keeper_opt, content_rect)
    when Knowledge_memory_store.memory_diagram_matches_scope ~keeper_opt d -> (
      match resolve_source_target ~keeper_opt ~source:d.source m with
      | Some target ->
          let keeper =
            match keeper_opt with
            | Some k -> k
            | None -> Knowledge_state.world_diagram_scope_key
          in
          launch_memory_diagram_target ~now ~keeper ~content_rect ~kind:d.kind
            ~mode:d.mode ~target m
      | None -> (m, []))
  | (Some _ | None), (Some _ | None) -> (m, [])

(* The reading Enter opens on the selected memory row of [keeper_opt]'s
   scope: an activity event, a fact or a diff item. *)
let selected_memory_reading ?(force_diff = false) ~keeper_opt (m : Model.t) =
  let k = m.knowledge in
  if force_diff then
    match Knowledge_memory_store.selected_memory_diff_item_for ~keeper_opt k with
    | Some item ->
        Some (Knowledge_state.Reading_diff_item { keeper = keeper_opt; item })
    | None -> None
  else
    match keeper_opt, k.memory_view_mode with
    | Some kp, Knowledge_state.View_evolution -> (
        match Knowledge_memory_store.selected_activity_event_for ~keeper:kp k with
        | None -> None
        | Some event ->
            let notes =
              match
                Observed.to_option
                  (Knowledge_memory_store.keeper_memory_activity_for ~keeper:kp k)
              with
              | Some act -> act.notes
              | None -> []
            in
            Some (Knowledge_state.Reading_activity { keeper = kp; event; notes }))
    | Some kp, Knowledge_state.View_facts -> (
        match Knowledge_memory_store.selected_memory_fact_row
                ?captures:(Observed.to_option (Pane_focus.memory_prompt_captures ~keeper:kp m)) ~keeper:kp k with
        | None -> None
        | Some (Knowledge_state.Fact_ordinary { revision; fact; turns }) ->
            Some
              (Knowledge_state.Reading_ordinary_fact
                 { keeper = kp; revision; fact; turns; turn_index = 0; transcript = Turn_loading })
        | Some (Knowledge_state.Fact_source fact) ->
            Some (Knowledge_state.Reading_source_fact { keeper = kp; fact })
        | Some (Knowledge_state.Fact_source_invalidation invalidation) ->
            Some
              (Knowledge_state.Reading_source_invalidation
                 { keeper = kp; invalidation }))
    | _, Knowledge_state.View_diff
    | None, (Knowledge_state.View_evolution | Knowledge_state.View_facts) -> (
        match Knowledge_memory_store.selected_memory_diff_item_for ~keeper_opt k with
        | Some item ->
            Some
              (Knowledge_state.Reading_diff_item { keeper = keeper_opt; item })
        | None -> None)

let pin_memory_diff_range (m : Model.t) =
  let keeper_opt =
    match Model.active_inspector m with
    | Some _ ->
        m.knowledge.memory_diff_keeper
    | None ->
        if
          Nav.equal_workspace m.nav.workspace Nav.Keepers
          && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
        then Model.selected_keeper_name m
        else m.knowledge.memory_diff_keeper
  in
  let diff_obs =
    Knowledge_memory_store.memory_diff_for ~keeper:keeper_opt
      ~window:m.knowledge.memory_diff_window m.knowledge
  in
  let rev_bounds =
    match Observed.to_option diff_obs with
    | None -> None
    | Some diff -> (
        match diff.range.from_rev, diff.range.to_rev with
        | Some a, Some b when b >= a && b > 0 -> Some (a, b)
        | Some _, Some _
        | Some _, None
        | None, Some _
        | None, None -> (
            match diff.body with
            | Wire_memory_diff.Keeper_diff { revisions = first :: rest; _ } ->
                let last = List.fold_left (fun _ r -> r) first rest in
                Some (min first.rev last.rev, max first.rev last.rev)
            | Wire_memory_diff.World_diff { revisions = first :: rest; _ } ->
                let last = List.fold_left (fun _ r -> r) first rest in
                Some (min first.rev last.rev, max first.rev last.rev)
            | Wire_memory_diff.Keeper_diff { revisions = []; _ }
            | Wire_memory_diff.World_diff { revisions = []; _ } ->
                None))
  in
  match rev_bounds with
  | Some (from_rev, to_rev) ->
      let knowledge =
        if
          Option.is_none (Model.active_inspector m)
          && Nav.equal_workspace m.nav.workspace Nav.Knowledge
        then
          Knowledge_memory_store.pin_memory_diff_revs ~keeper:keeper_opt ~from_rev
            ~to_rev m.knowledge
        else
          Knowledge_memory_store.pin_memory_diff_revs ~from_rev ~to_rev m.knowledge
      in
      let m_pinned =
        {
          m with
          nav =
            (if
               Option.is_none (Model.active_inspector m)
               && Nav.equal_workspace m.nav.workspace Nav.Keepers
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
             then { m.nav with keeper_detail_scroll_offset = 0 }
             else m.nav);
          knowledge;
        }
      in
      let next =
        if
          Option.is_none (Model.active_inspector m_pinned)
          && (Nav.equal_workspace m_pinned.nav.workspace Nav.Knowledge
             || (Nav.equal_workspace m_pinned.nav.workspace Nav.Keepers
                && Nav.equal_keeper_tab m_pinned.fleet.keeper_dive_tab
                     Nav.Keeper_memory))
          && (not m_pinned.nav.zoomed)
          && Model.can_zoom_current_view m_pinned
        then
          {
            m_pinned with
            nav =
              {
                m_pinned.nav with
                zoomed = true;
                pre_zoom_pane_index = Some m_pinned.nav.pane_index;
                pane_index = 0;
              };
          }
        else m_pinned
      in
      (next, View_fetches.fetches_for_current_view next)
  | None ->
      ( m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_memory_diff
                  {
                    keeper = keeper_opt;
                    window = m.knowledge.memory_diff_window;
                  };
            };
        ] )
