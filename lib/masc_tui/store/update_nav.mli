(** Navigation, dive stack, filter queries, palette filtering, opening an inline
    form, voice PTT, [/btw] side-query, and Channel 1 fast-path approval helpers
    shared by {!Update_actions}, the modules split out of it, and
    {!Update_key}. {!Update_nav_submit} submits the inline form and
    {!Update_nav_move} answers the direction keys. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val drop_last_utf8 : string -> string
val clamp_index : int -> int -> int
val fuzzy_score : query:string -> string -> int option

val insert_at_cursor : text:string -> cursor:int -> insert:string -> string * int
val backspace_at_cursor : text:string -> cursor:int -> string * int
val delete_at_cursor : text:string -> cursor:int -> string * int
val move_cursor_utf8 :
  [ `Left | `Right | `Home | `End ] -> text:string -> cursor:int -> int
val kill_to_start : text:string -> cursor:int -> string * int
val kill_word_back : text:string -> cursor:int -> string * int
val btw_max_scroll : Model.t -> int

type queue_run_next = {
  keeper : string;
  request_id : string;
  body : string;
  interrupt_token : string option;
}

val queue_run_next_target : Model.t -> queue_run_next option
(** The visible first queued request owned by this TUI session, with the
    exact currently observed turn that its action can interrupt. *)

(** {1 Unified Universal Palette SSOT} *)

type palette_section =
  | Pal_sec_commands
  | Pal_sec_workspaces
  | Pal_sec_keepers
  | Pal_sec_companies
  | Pal_sec_goals_tasks
  | Pal_sec_board_wiki
  | Pal_sec_sandboxes
  | Pal_sec_settings
  | Pal_sec_slash

type keeper_lifecycle_op =
  | Op_wake_or_online
  | Op_pause
  | Op_resume
  | Op_shutdown

type palette_action =
  | Pal_keymap_action of Keymap.action
  | Pal_keeper_lifecycle of {
      keeper : string;
      op : keeper_lifecycle_op;
    }
  | Pal_menu_target of Nav.menu_target
  | Pal_dive_keeper of string
  | Pal_select_company of string
  | Pal_dive_goal of string
  | Pal_dive_task of string
  | Pal_dive_thread of string
  | Pal_dive_wiki of string
  | Pal_dive_sandbox of string
  | Pal_open_infra_sandboxes of string
  | Pal_open_setting of {
      full_key : string;
      tab : Nav.settings_tab;
    }
  | Pal_slash_spec of Slash.spec

type palette_entry = {
  section : palette_section;
  badge : string;
  title : string;
  meta : string;
  tone : Theme.status_token option;
  action : palette_action;
}

val palette_entries : Model.t -> palette_entry list
val palette_entries_with_overflow :
  Model.t -> palette_entry list * (palette_section * int) list
val discord_sources_in_history : keeper:string -> Model.t -> Model.discord_source list
val palette_discord_sources : Model.t -> Model.discord_source list
val discord_reply_attempt : Model.t -> Nav.inline_action_kind -> Discord_reply_store.attempt option
val discord_reply_fields : Discord_reply_store.attempt option -> Model.inline_modal_state -> Model.modal_form_field list

val discord_reply_unknown_delivery : Say.t
(** What the reply form says about a way to send that is not offered. *)

val discord_reply_files :
  Model.t -> Nav.inline_action_kind -> Discord_reply_store.file list
(** The files on the open reply form of this workspace. *)

val attach_to_discord_reply :
  now:Clock.Mono.t ->
  Model.t ->
  Model.inline_modal_state ->
  name:string ->
  upload:(Cmd.attachment_upload_target -> Cmd.t) ->
  Model.t * Cmd.t list
(** Puts one uploading file on the open reply form and runs the composer's
    upload command for it. *)

val finish_discord_reply_upload :
  upload_id:string ->
  (Wire_attachment.t, string) result ->
  Model.t ->
  bool * Model.t
(** [false] when no file on the reply form waits for this upload. *)

val remove_from_discord_reply :
  now:Clock.Mono.t -> Model.t -> Model.inline_modal_state -> Model.t * Cmd.t list
(** Takes one file off the reply form, or drops an operation the server has no
    record of. *)

val palette_len : Model.t -> int

val switch_workspace : Model.t -> Nav.workspace -> Model.t * Cmd.t list
val jump_to_workspace :
  ?pane_index:int ->
  ?zoomed:bool ->
  ?return_from:Model.t ->
  Model.t ->
  Nav.workspace ->
  Model.t * Cmd.t list
(** [jump_to_workspace m ws] pushes a return frame and opens [ws]. The frame
    is captured from [return_from] (default [m]); pass the model as it was
    before retargeting a destination tab so [Esc] restores the departure tab. *)
val jump_to_keeper :
  ?tab:Nav.keeper_tab ->
  ?trace_section:Keeper_context_store.trace_section ->
  ?zoomed:bool ->
  ?pane_index:int ->
  ?preserve_return:bool ->
  Model.t ->
  string ->
  Model.t * Cmd.t list
val jump_to_knowledge_thread :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list
val jump_to_knowledge_wiki :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list
val jump_to_goal :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list
val jump_to_task :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list
val knowledge_detail_max_scroll : Model.t -> int

val cycle_knowledge_doc_tab :
  Keymap.cycle_dir -> Model.t -> Model.t * Cmd.t list
(** Cycle the active open document tab on [Knowledge_wiki] or
    [Knowledge_artifacts], synchronizing selection and fetching page or
    artifact details when the active document changes. *)

val close_knowledge_doc_tab : Model.t -> Model.t * Cmd.t list
(** Close the active open document tab on [Knowledge_wiki] or
    [Knowledge_artifacts], activating its deterministic neighbor fallback when
    present, clamping detail scroll, and fetching detail when the active
    document changes. *)

val step_wiki_link :
  now:Clock.Mono.t -> delta:int -> Model.t -> Model.t * Cmd.t list
(** Select the next ([delta > 0]) or previous body link of the shown wiki page
    that goes to an existing page, scrolling it into view. *)

val wiki_link_back_ready : Model.t -> bool
(** The Wiki page card is active and its page was reached by a body link. *)

val wiki_link_back : Model.t -> Model.t * Cmd.t list
(** Return to the page the shown wiki page was reached from by a body link,
    with that page's scroll and link. *)
val pop_workspace_return : Model.t -> (Model.t * Cmd.t list) option
val navigate_menu_target :
  ?keep_sidebar_focus:bool -> Model.t -> Nav.menu_target -> Model.t * Cmd.t list
val enter_sidebar_focus : Model.t -> Model.t
val exit_sidebar_focus : Model.t -> Model.t
val clear_btw_if_leaving : Model.t -> Drafts.t -> Drafts.t
val activate_sidebar_cursor : Model.t -> Model.t * Cmd.t list
val open_overlay : Model.t -> Nav.overlay -> Model.t * Cmd.t list
val open_global_settings :
  ?search_query:string -> Model.t -> Model.t * Cmd.t list
val select_settings_tab : Model.t -> Nav.settings_tab -> Model.t * Cmd.t list
val open_inline_modal : Model.t -> Nav.inline_action_kind -> Model.t * Cmd.t list
val open_harness_overrule_for_context :
  verdict:Wire_verification.harness_verdict_decision ->
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
val open_schedule_form_populated : Model.t -> Model.t * Cmd.t list
val check_verification_verdict_precondition :
  Model.t -> Wire_verification.verification_request -> (unit, Say.t) result
val approve_verification_request :
  now:Clock.Mono.t ->
  Model.t ->
  Wire_verification.verification_request ->
  Model.t * Cmd.t list
val reject_verification_request :
  now:Clock.Mono.t ->
  Model.t ->
  Wire_verification.verification_request ->
  Model.t * Cmd.t list
val request_goal_complete_guarded :
  now:Clock.Mono.t -> Model.t -> Wire_goals.goal -> Model.t * Cmd.t list
val task_dive_scroll_bounds : Model.t -> Wire_tasks.task -> int * int
val open_ask_modal :
  ?preselect_choice_1based:int ->
  Model.t ->
  Wire_approvals.ask_row ->
  Model.t * Cmd.t list
val submit_ask_modal : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
val open_palette : Model.t -> Model.palette_mode -> Model.t * Cmd.t list
val open_inspector : Model.t -> Nav.inspector -> Model.t * Cmd.t list
val close_inspector : ?preserve_overlay:bool -> Model.t -> Model.t * Cmd.t list
val sync_config_for_keeper_view : Model.t -> Model.t
val cycle_sub_tab : Model.t -> Keymap.cycle_dir -> Model.t * Cmd.t list
val keeper_enter_action :
  name:string -> tab:Nav.keeper_tab -> Model.t -> Model.t * Cmd.t list
val dive_selected : Model.t -> Model.t * Cmd.t list

val open_memory_diagram :
  now:Clock.Mono.t ->
  kind:Knowledge_state.memory_diagram_kind ->
  Model.t ->
  Model.t * Cmd.t list

val cycle_memory_diagram_mode :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_memory_diagram_kind :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val refresh_open_memory_diagram :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

type enter_hint =
  | Enter_hint_hidden  (** Enter does nothing here. *)
  | Enter_hint_machine_stream
  | Enter_hint_dive  (** Enter dives, toggles, or fetches ([dive_selected]). *)
  | Enter_hint_memory_reading  (** Enter opens the selected memory record. *)
  | Enter_hint_edit_field  (** Keeper config: Enter edits the selected field. *)
  | Enter_hint_confirm_field
      (** Keeper config: Enter confirms the field being edited. *)

val enter_hint : Model.t -> enter_hint
(** What the footer's Enter hint says. It reads the plan [dive_selected] runs,
    and the Keeper config condition that takes Enter before the keymap, so the
    footer offers Enter only where the key acts and names what it does. *)

val current_filter_query : Model.t -> string
val set_active_filter_query : string -> Model.t -> Model.t * Cmd.t list
(** Set the filter of what is on screen. When the filter moves the Repos
    cursor to another repository, the commands ask for its activity. *)

val palette_filtered_commands : Model.t -> Keymap.palette_command list
val palette_filtered_keepers : Model.t -> Wire_fleet.keeper_summary list
val palette_filtered_models : Model.t -> Wire_runtime.runtime_option list

val resolve_target_keeper : Model.t -> string option

type steer_refusal =
  | Steer_turn_not_cuttable
      (** No request this TUI submitted is streaming for the Keeper, and the
          Owner's turn row shows a chat operation (a request someone else
          sent: another Keeper's delegated request, a connector message) or a
          maintenance run. *)
  | Steer_no_turn_row
      (** No request this TUI submitted is streaming for the Keeper, and the
          Owner's turn row is idle, unavailable or not read yet, so there is
          no running turn to name. *)
  | Steer_no_control_token
      (** The Keeper's chat control token has not reached this TUI yet. *)

type steer_resolution =
  | Steer_own of { control_token : string; operation_id : string }
      (** [operation_id] is this TUI's own streaming request. *)
  | Steer_autonomous_turn of { control_token : string; interrupt_token : string }
      (** [interrupt_token] is the token the Owner published with its running
          autonomous turn ({!Fleet_turns.owner_turn_for}). The Owner cuts that
          turn and gives the next slot to the chat queue. *)
  | Steer_refused of steer_refusal

val resolve_steer : keeper:string -> Model.t -> steer_resolution
(** What a steer submission may cut on [keeper]: the request this TUI submitted
    and still streams, otherwise the Keeper's running autonomous turn. A
    request another client sent is never a target. *)


val expected_workspace_of : Model.t -> Wire_common.expected_workspace option
(** The workspace [/health] reported, as a write's [expected_workspace]
    precondition; [None] until a full health read named it. *)

val build_chat_submit_cmd :
  Model.t ->
  Drafts.pending_message ->
  mode:Wire_fleet.submit_mode ->
  is_btw:bool ->
  Cmd.t

val start_btw_query :
  now:Clock.Mono.t -> prompt:string -> Model.t -> Model.t * Cmd.t list

val submit_ask_choice :
  now:Clock.Mono.t ->
  Wire_approvals.ask_row ->
  choice_1based:int ->
  Model.t ->
  Model.t * Cmd.t list

val fast_approve_top : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
val fast_deny_top : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
val teleport_blocked : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
val toggle_voice : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val post_keeper_operator_note :
  keeper:string -> text:string -> modal_submission_id:int option ->
  Model.t -> Model.t * Cmd.t list

val clamp_for_pane : Model.t -> Model.t
val goal_dive_measure_max_scroll : goal_id:string -> Model.t -> int
val scroll_goal_dive_measure : delta:int -> goal_id:string -> Model.t -> Model.t
val unzoom_view : Model.t -> Model.t
val toggle_zoom_view : Model.t -> Model.t * bool * Cmd.t list
val incidents_detail_max_scroll : Model.t -> int
val pin_memory_diff_range : Model.t -> Model.t * Cmd.t list
val hidden_verif_toast_msg : Model.t -> Say.t

(** {1 Wave 3 Shared SSOT Projections & Scroll Line Builders} *)

(** What a service's row of the identity tab reaches. *)
type identity_service_accounts =
  | Default_only  (** The service's row acts on [default]. *)
  | Account_rows_follow of { default_held : bool }
      (** Refresh and disconnect on the service's row reach no account; a
          login there still starts [default], the account it names, which
          [default_held] says is held or not. *)
  | Accounts_unlisted of string
      (** The service's row acts on [default]; the account folders did not list. *)

(** A row of a Keeper's identity tab. A service held under an account other
    than [default], or with an account whose catalog does not read, has a row
    for each of its accounts after it; refreshing and disconnecting happen on
    those rows. The switch is the service's on every row. *)
type keeper_identity_entry =
  | Identity_oauth of {
      provider : string;
      label : string;
      attached : bool;  (** Whether the [default] account is attached. *)
      enabled : bool option;
      accounts : identity_service_accounts;
    }
  | Identity_oauth_account of {
      provider : string;
      account : Masc_tui_protocol.Wire_keeper_oauth.oauth_attached_account;
      enabled : bool option;
    }
  | Identity_github

val identity_row_of_entry : keeper_identity_entry -> Keeper_context_store.identity_row

val selected_identity_entry : Model.t -> name:string -> keeper_identity_entry option
(** The selected row of a Keeper's identity tab, found by what it names.
    [None] when the picked row is not on the tab. *)

val acting_keepers : Model.t -> string list
val keeper_facts_categories :
  Wire_keeper_memory.keeper_memory_facts ->
  (string * Wire_keeper_memory.keeper_ordinary_fact list) list
val code_fuzzy_matches : query:string -> Model.t -> string list
val keeper_identity_entries : Model.t -> name:string -> keeper_identity_entry list

type line_tone =
  | Line_plain
  | Line_selected
  | Line_section
  | Line_ok
  | Line_warn
  | Line_error
  | Line_accent

type styled_line = {
  tone : line_tone;
  text : string;
  (** [Line_section] carries the title. The renderer supplies the rule. *)
}

val harness_verdict_detail_lines : width:int -> Model.t -> styled_line list
val addon_catalog_preview_lines :
  width:int -> Wire_runtime.addon_package_preview -> styled_line list
val knowledge_memory_subview_lines :
  width:int -> Knowledge_state.t -> styled_line list
val keeper_memory_subview_lines :
  width:int -> name:string -> Knowledge_state.t -> styled_line list
val keeper_logs_lines :
  width:int -> name:string -> Keeper_context_store.keeper_state -> styled_line list
val keeper_identity_lines :
  width:int -> name:string -> Model.t -> styled_line list
val verification_dive_tab_lines :
  width:int -> Model.t -> Wire_verification.verification_request -> styled_line list
val tool_inspector_lines :
  width:int -> theme:Theme.t -> Model.t -> tool_name:string -> styled_line list
val skill_inspector_lines :
  width:int -> Model.t -> reference:string -> styled_line list
val exact_run_inspector_lines :
  width:int -> Model.t -> run_id:string -> styled_line list
val file_peek_display_lines :
  width:int -> wrapped:bool -> string -> (int option * string) list
val runtime_preview_warning_lines : width:int -> Runtime_store.t -> string list
val runtime_pp_detail_lines : width:int -> Model.t -> styled_line list
val artifact_json_wrapped_lines : width:int -> string -> string list
val log_detail_visible_tree_lines :
  fold:Model.fold_mode ->
  Masc_tui_ui.Json_tree.line list ->
  Masc_tui_ui.Json_tree.line list * int
val extract_embedded_json : string -> (string option * Yojson.Safe.t) option

(** {1 Read by {!Update_nav_submit}} *)

val discord_reply_form :
  Model.t -> Nav.inline_action_kind ->
  (Wire_discord_reply.target * Wire_common.expected_workspace) option
(** The target and workspace of a reply form that names the workspace in view.
    *)

val active_attention_query : Model.t -> string
(** The Work filter query while the Work inbox is in front with no overlay and
    no inspector; the empty string otherwise. *)

(** {1 Layout and scroll measures read by {!Update_nav_move}
    and {!Update_nav_scroll_limits}} *)

val sidebar_inner_height : Model.t -> int
(** Rows inside the sidebar: the height of its rect, or the inner body height
    when there is no sidebar rect, less two; at least 1. *)

val follow_selected_repository : Model.t -> Model.t * Cmd.t list
(** On the Repos changes tab of Infra with no inspector open, when the Repos
    cursor is on a repository the changes slot does not answer for: points the
    slot at that repository and asks for its activity, and for its detail
    unless a fresh one is held. In any other case it returns the model as it
    is. *)

val estimated_viewport_rows : Model.t -> int
(** An estimate of the rows the surface in front shows, from the viewport rows
    and the open overlay, workspace and tab; at least 4. *)

val sync_runtime_companies_if_needed : Model.t -> Runtime_store.t
(** The runtime store with Keeper companies synced from the observed Keepers;
    the store as it is when none is observed. *)

val ui_bp : Model.t -> Masc_tui_ui.Layout.breakpoint
(** The layout breakpoint of the viewport. *)

val ui_body_rect : Model.t -> Rect.t
(** The inner body as a rect at the origin. *)

val ui_card_inner : Rect.t -> Rect.t
(** A rect without a one-cell border; empty when the rect is under two cells
    wide or high. *)

val ui_pad_content :
  bp:Masc_tui_ui.Layout.breakpoint -> ?pad_y:int -> Rect.t -> Rect.t
(** A card's content rect: the horizontal padding for [bp] and the rect's
    width, and [pad_y] of vertical padding (default 0). *)

val markdown_max_scroll :
  theme:Theme.t -> width:int -> height:int ->
  ?embeds:Masc_tui_ui.Markdown.embed list -> string -> int
(** How far [text], rendered as Markdown at [width], scrolls in [height] rows;
    0 when either is not positive. *)

val ops_pad_content : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t
(** {!ui_pad_content} with no vertical padding. *)

val split_dive_with_json_store :
  bp:Masc_tui_ui.Layout.breakpoint -> model:Model.t -> show_raw_json:bool ->
  Rect.t -> Rect.t * Rect.t
(** The left and right rects of a dive that can show raw JSON beside its
    content: both when [show_raw_json] and the rect is at least 88 wide, only
    the right one when it is narrower, only the left one without raw JSON. *)

val queue_intro_rows : Model.t -> keeper:string -> int
(** Rows of the queue intro for [keeper]: the Keeper's work overview plus two
    when it has rows, and the attention count plus three when it is positive.
    *)

val work_detail_max_scroll : Model.t -> int
(** How far the detail of the Work workspace scrolls, by its active tab. *)

val tool_series_buckets_max_scroll :
  bp:Masc_tui_ui.Layout.breakpoint -> model:Model.t -> rect:Rect.t ->
  buckets_n:int -> int
(** How far a table of [buckets_n] tool-series buckets scrolls in [rect]. *)

val infra_detail_max_scroll : Model.t -> int
(** How far the detail of the Infra workspace scrolls. *)

val runtime_pane_max_scroll : pane_index:int -> Model.t -> int
(** How far pane [pane_index] of the Runtime workspace scrolls: pane 0 by the
    active tab, any other pane as the detail. *)
