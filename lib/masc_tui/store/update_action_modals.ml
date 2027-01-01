open Masc_tui_core
open Masc_tui_protocol
open Update_action_reads

let open_custom_inline_modal ~(kind : Nav.inline_action_kind) (m : Model.t)
    (fields : Model.modal_form_field list) =
  let modal = { (Modal_form.inline_modal_for kind) with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts =
    m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m
  in
  let config = Config_store.cancel_edit_field m.config in
  ({ m with nav; drafts; config; inline_modal = Some modal }, [])

let open_goal_confirm_modal (m : Model.t) (g : Wire_goals.goal) =
  let kind = Nav.Goal_confirm { goal_id = g.id } in
  let next, cmds = Nav_forms.open_inline_modal m kind in
  match next.inline_modal with
  | Some modal when Nav.equal_inline_action_kind modal.kind kind ->
      let read_id, next = Model.next_modal_submission_id next in
      let modal = { modal with goal_standing = Model.Reading_goal_proof read_id } in
      let work = { next.work with
        pending_goal_confirmations = List.remove_assoc g.id next.work.pending_goal_confirmations } in
      ( { next with inline_modal = Some modal; work }
      , cmds
        @ [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_goal_confirmation
                    { goal_id = g.id; node_id = g.node_id; read_id };
              };
          ] )
  | Some _ | None -> (next, cmds)

let open_memory_act_modal (m : Model.t) ~(keeper_default : string) =
  open_custom_inline_modal ~kind:Nav.Memory_act_form m
    [
      {
        key = "memory_keeper";
        label = Say.make ~ko:"대상 Keeper" ~en:"Target Keeper";
        value = keeper_default;
        required = true;
        secret = false;
      };
      {
        key = "memory_act";
        label =
          Say.make ~ko:"복구 액션 (resume|adopt|restart_reading|skip_item|skip_line)"
            ~en:"Recovery act (resume|adopt|restart_reading|skip_item|skip_line)";
        value = "resume";
        required = true;
        secret = false;
      };
      {
        key = "memory_arg";
        label =
          Say.make ~ko:"인자 (observed / turn_log:line / offset)"
            ~en:"Argument (observed / turn_log:line / offset)";
        value = "";
        required = false;
        secret = false;
      };
    ]

(* The form opens only on a page held fresh: right after a save the slot
   still holds the previous revision, marked stale, until the page is read
   again. The page it opens on becomes the edit's base, so the save names the
   revision the form's text came from. *)
let open_wiki_edit_modal ~now (m : Model.t) ~(slug : string) =
  match Knowledge_documents_store.wiki_page_for ~slug m.knowledge with
  | Observed.Value { data = d; freshness = Observed.Fresh; _ } ->
      (Wiki_edit_modal.open_wiki_edit_modal_for_detail d m, [])
  | Observed.Value { freshness = Observed.Stale; _ } | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      let m =
        {
          m with
          knowledge = Knowledge_documents_store.request_wiki_edit ~slug m.knowledge;
        }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:
               ("Wiki 본문을 불러오는 중입니다 (" ^ slug
              ^ ") — 불러오면 편집 창이 자동으로 열립니다")
             ~en:
               ("Loading wiki page body (" ^ slug
              ^ ") — edit modal will open once loaded"))
          m
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_wiki_page { page = slug } };
        ] )

let default_task_transition_action (tk : Wire_tasks.task) =
  match tk.status with
  | Wire_tasks.Todo -> "claim"
  | Wire_tasks.Claimed _ -> "start"
  | Wire_tasks.InProgress _ -> "submit_for_verification"
  | Wire_tasks.AwaitingVerification _ | Wire_tasks.Done _ | Wire_tasks.Cancelled _
    ->
      "release"

let open_task_transition_modal ~now (m : Model.t) (tk : Wire_tasks.task) =
  match tk.status with
  | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"완료·취소된 작업은 상태를 전환할 수 없습니다"
             ~en:"Finished or cancelled tasks cannot be transitioned")
          m
      , [] )
  | Wire_tasks.Todo
  | Wire_tasks.Claimed _
  | Wire_tasks.InProgress _
  | Wire_tasks.AwaitingVerification _ ->
      let kind = Nav.Task_transition_form { task_id = tk.id } in
      let modal0 = Modal_form.inline_modal_for kind in
      let def_act = default_task_transition_action tk in
      let fields =
        List.map
          (fun (f : Model.modal_form_field) ->
            if String.equal f.key "task_action" then { f with value = def_act }
            else f)
          modal0.fields
      in
      let modal = { modal0 with fields } in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.Inline_action kind);
          return_overlay = None;
          filter_focused = false;
          sidebar_focused = false;
          modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
        }
      in
      let drafts = Drafts.set_focus false m.drafts in
      let config = Config_store.cancel_edit_field m.config in
      let ask_modal =
        if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
      in
      ( { m with nav; drafts; config; inline_modal = Some modal; ask_modal }
      , [] )

let open_task_link_goal_modal ~now (m : Model.t) (tk : Wire_tasks.task) =
  match tk.status with
  | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"완료·취소된 작업은 목표에 연결할 수 없습니다"
             ~en:"Finished or cancelled tasks cannot be linked to a goal")
          m
      , [] )
  | Wire_tasks.Todo
  | Wire_tasks.Claimed _
  | Wire_tasks.InProgress _
  | Wire_tasks.AwaitingVerification _ -> (
      match Wire_tasks.check_goal_link_assignable tk with
      | Error detail ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:("이미 목표에 연결된 작업입니다 (미연결 작업만 연결 가능): " ^ detail)
                 ~en:("Goalless tasks only: " ^ detail))
              m
          , [] )
      | Ok () ->
          Nav_forms.open_inline_modal m (Nav.Task_link_goal { task_id = tk.id }))

let open_goal_upsert_modal (m : Model.t) ?(goal : Wire_goals.goal option) () =
  let id_opt = Option.map (fun (g : Wire_goals.goal) -> g.id) goal in
  let kind = Nav.Goal_upsert_form id_opt in
  let modal0 = Modal_form.inline_modal_for kind in
  let modal =
    match goal with
    | None -> modal0
    | Some g ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              match f.key with
              | "goal_title" -> { f with value = g.title }
              | "goal_procedure" -> { f with value = g.procedure }
              | "goal_priority" -> { f with value = string_of_int g.priority }
              | "goal_due_date" ->
                  { f with value = Option.value g.due_date ~default:"" }
              | _ -> f)
            modal0.fields
        in
        { modal0 with fields; goal_due_date_base = Model.Due_date_read g.due_date }
  in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let open_board_author ~now ~operation (m : Model.t) =
  let message ~ko ~en =
    Model.with_toast ~now ~level:Model.Toast_info (Say.make ~ko ~en) m
  in
  match selected_board_post_for_crud m with
  | None -> (m, [])
  | Some _ when Pane_focus.is_board_detail_active m
                && m.knowledge.thread_view = Knowledge_state.Thread_comments -> (m, [])
  | Some selected ->
      match Knowledge_board_store.author_read m.knowledge with
      | Reader_post ->
          (message ~ko:"글쓴이만 이 글을 바꿀 수 있습니다."
             ~en:"Only the author can change this post.", [])
      | Needs_thread ->
          let next = message ~ko:"글을 다시 읽은 뒤 키를 한 번 더 누르세요."
              ~en:"Press the key again after the post reloads." in
          Update_board_mutation.recheck_post ~now ~post_id:selected.id (next, [])
      | Author_post (post, version) ->
          let action =
            match operation with
            | `Edit -> Nav.Edit_board_post { title = post.title; body = post.body }
            | `Closure ->
                match Option.bind post.extras (fun extras -> extras.closed_by) with
                | None -> Nav.Close_board_post
                | Some _ -> Nav.Reopen_board_post
          in
          Nav_forms.open_inline_modal m
            (Nav.Board_author_form { post_id = post.id; node_id = version.node_id;
                                     revision = version.revision; action })

let open_board_comment_for_selected ~now (m : Model.t) =
  match selected_board_post_for_crud m with
  | None -> (m, [])
  | Some p ->
      let post_id = p.id in
      let open_form parent_id =
        Nav_forms.open_inline_modal m (Nav.Board_comment { post_id; parent_id })
      in
      match Knowledge_board_store.comment_refusal ~post_id m.knowledge with
      | Some reason ->
          Update_board_mutation.recheck_post ~now ~post_id
            (Model.with_toast ~now ~level:Model.Toast_warning reason m, [])
      | None ->
          if Pane_focus.is_board_detail_active m
             && m.knowledge.thread_view = Knowledge_state.Thread_comments
          then
            match Knowledge_board_store.selected_thread_comment ~post_id m.knowledge with
            | Some tc -> open_form (Some tc.comment.id)
            | None -> (m, [])
          else open_form None

let open_keeper_lifecycle_modal (m : Model.t) ~keeper ~default_action =
  let kind = Nav.Keeper_lifecycle_form { keeper } in
  let modal0 = Modal_form.inline_modal_for kind in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "lifecycle_action" then
          { f with value = default_action }
        else f)
      modal0.fields
  in
  let modal = { modal0 with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let confirm_selected_removal (m : Model.t) (target, title) =
  let next, cmds = Nav_forms.open_inline_modal m (Nav.Addon_detach_confirm {target; title}) in
  (* A patch or a consumer can move without changing the selected file. *)
  match next.inline_modal, Runtime_addon_rows.target m.runtime with
  | Some _, Some target ->
      let runtime = { next.runtime with addon_detail = None } in
      { next with runtime }, Cmd.Http_get {epoch = m.epoch; req = Cmd.Get_addon_impact target} :: cmds
  | None, _ | Some _, None -> next, cmds

let open_selected_addon_removal ~now (m : Model.t) =
  if not (Addon_inspector_reads.visible m) then m, []
  else match Addon_inspector_reads.selected_removal m.runtime with
    | Ok selection -> confirm_selected_removal m selection
    | Error reason -> Model.with_toast ~now ~level:Model.Toast_warning reason m, []

let open_addon_detach_modal (m : Model.t) ~instance_id =
  let target = Nav.Detach_worker instance_id in
  match Addon_inspector_reads.selected_removal m.runtime with
  | Ok ((selected, _) as selection) when selected = target && Addon_inspector_reads.visible m ->
      confirm_selected_removal m selection
  | Ok _ | Error _ ->
      Nav_forms.open_inline_modal m (Nav.Addon_detach_confirm { target; title = instance_id })

let open_addon_attach_modal source (m : Model.t) =
  let kind = Nav.Addon_attach_form in
  let modal0 = Modal_form.inline_modal_for kind in
  let manifest_path, run_id, addon_preview_at_open =
    match source with
    | `Manual -> None, None, None
    | `Path (path, run) -> Some path, Some run, None
    | `Package ((p : Wire_lane_addon_packages.addon_package_preview),
                (carried : Wire_lane_addon_packages.carried_package option)) ->
        let run = match carried with
          | Some { registration = Some {run_id; _}; _ } -> Some run_id
          | None | Some {registration = None; _} -> None
        in
        Some p.manifest_path, run, Some p
  in
  let fields =
    List.map
      (fun (field : Model.modal_form_field) ->
        match field.key, manifest_path, run_id with
        | "addon_manifest_path", Some value, _ | "addon_run_id", _, Some value ->
            { field with value }
        | _ -> field)
      modal0.fields
  in
  let modal = { modal0 with fields; addon_preview_at_open } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.drafts in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])

let open_addon_ask_modal ~now (m : Model.t) =
  let chosen = Runtime_addons_store.selected_question_to_answer ~session:m.auth_session m.runtime in
  match chosen with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"열린 Add-on 질문이 없습니다"
             ~en:"No open lane-addon asks")
          m
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } } ] )
  | Some ask_row -> Study_window.show_question ask_row m

let open_harness_overrule_for_selected ~verdict ~now (m : Model.t) =
  Nav_forms.open_harness_overrule_for_context ~verdict ~now m

let open_connector_form_populated (m : Model.t) =
  let connector_default =
    match Runtime_connectors_store.selected_connector m.runtime with
    | Some c when Runtime_connectors_store.keeps_binding_rows c -> c.connector_id
    | Some _ | None -> (
        match Runtime_connectors_store.bindable_connectors m.runtime with
        | c :: _ -> c.connector_id
        | [] -> "")
  in
  let channel_default =
    match Runtime_connectors_store.connector_channel_names ~connector_id:connector_default m.runtime with
    | first :: _ -> first.id
    | [] -> ""
  in
  let keeper_default =
    Option.value (Model.target_keeper m) ~default:""
  in
  let modal0 = Modal_form.inline_modal_for Nav.Connector_form in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "connector" then { f with value = connector_default }
        else if String.equal f.key "channel" then { f with value = channel_default }
        else if String.equal f.key "keeper" then
          { f with value = keeper_default }
        else f)
      modal0.fields
  in
  let modal = { modal0 with fields } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action Nav.Connector_form);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts =
    m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m
  in
  let config = Config_store.cancel_edit_field m.config in
  ({ m with nav; drafts; config; inline_modal = Some modal }, [])
