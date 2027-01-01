open Masc_tui_core
open Masc_tui_protocol

let is_viewing_wiki_slug ~slug m =
  Option.is_none m.Model.nav.Model.overlay
  && Option.is_none m.Model.inline_modal
  && (not (Sidebar_layout.sidebar_has_focus m))
  && (not m.Model.nav.Model.filter_focused)
  && (not (Drafts.is_focused m.Model.drafts))
  &&
  match Model.active_inspector m with
  | Some _ -> false
  | None -> (
      Nav.equal_workspace m.Model.nav.Model.workspace Nav.Knowledge
      && Nav.equal_knowledge_tab m.Model.knowledge.active_tab Nav.Knowledge_wiki
      &&
      Option.equal String.equal
        (Knowledge_documents_store.selected_wiki_slug m.Model.knowledge) (Some slug))

let open_wiki_edit_modal_for_detail (d : Wire_wiki.wiki_page_detail) m =
  let modal : Model.inline_modal_state =
    {
      Model.kind = Nav.Wiki_edit_form;
      fields =
        [
          {
            Model.key = "wiki_slug";
            label = Say.make ~ko:"Wiki 슬러그" ~en:"Wiki slug";
            value = d.slug;
            required = true;
            secret = false;
          };
          {
            Model.key = "wiki_title";
            label = Say.make ~ko:"제목" ~en:"Title";
            value = d.frontmatter.title;
            required = true;
            secret = false;
          };
          {
            Model.key = "wiki_summary";
            label = Say.make ~ko:"요약" ~en:"Summary";
            value = d.frontmatter.summary;
            required = false;
            secret = false;
          };
          {
            Model.key = "wiki_body";
            label = Say.make ~ko:"본문 (Markdown)" ~en:"Body (Markdown)";
            value = d.body_markdown;
            required = true;
            secret = false;
          };
          {
            Model.key = "wiki_note";
            label = Say.make ~ko:"변경 메모" ~en:"Edit note";
            value = "";
            required = false;
            secret = false;
          };
        ];
      active_field = 0;
      submitting = false;
      submission_id = 0;
      board_draft = Model.Workspace_post Drafts.empty_board_attachments;
      schedule_draft_id = None;
      correction_recovery = None;
      addon_preview_at_open = None;
      skill_target_at_open = None;
      skill_preview_id = None;
      addon_check_failed_for = None;
      note_prefill_id = None;
      goal_standing = Model.No_goal_read;
      prompt_as_read = None;
      goal_due_date_base = Model.Due_date_read None;
      error = None;
    }
  in
  let nav =
    {
      m.Model.nav with
      Model.overlay = Some (Nav.Inline_action Nav.Wiki_edit_form);
      return_overlay = None;
      filter_focused = false;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts = Drafts.set_focus false m.Model.drafts in
  let knowledge = Knowledge_documents_store.begin_wiki_edit d m.Model.knowledge in
  { m with nav; drafts; knowledge; Model.inline_modal = Some modal }
