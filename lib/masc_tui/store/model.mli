(** The state of the whole terminal UI, and the toasts and incidents any screen
    can add to it. It has no mutable field and does no IO. *)

open Masc_tui_core
open Masc_tui_protocol

module String_set : Set.S with type elt = string

type viewport = {
  cols : int;
  rows : int;
}

type breakpoint = Masc_tui_ui.Layout.breakpoint =
  | Wide
  | Standard
  | Compact
  | Micro

type composer_mode = Masc_tui_ui.Composer.mode =
  | Auto_folded_pill
  | Collapsed_bar
  | Expanded_multiline

type memory_diff_pin_frame = {
  pin_keeper : string option;
  from_rev : int;
  to_rev : int;
}

type workspace_return_frame = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
  work_tab : Nav.work_tab;
  work_return_entity_id : string option;
      (** Selected Goal ID (on {!Nav.Work_pipeline}) or Task ID (on
          {!Nav.Work_tasks}) captured on jump so [Esc] restores the exact
          entity when returning across sub-tabs. *)
  knowledge_tab : Nav.knowledge_tab;
  runtime_tab : Nav.runtime_tab;
  infra_tab : Nav.infra_tab;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  overlay : Nav.overlay option;
  memory_diff_pin : memory_diff_pin_frame option;
      (** A pinned Memory revision range left by the jump, re-pinned when
          [Esc] returns to this frame. *)
}

type fold_mode =
  | Fold_compact
  | Fold_expanded

val equal_fold_mode : fold_mode -> fold_mode -> bool

val toggle_fold_mode : fold_mode -> fold_mode

type nav_state = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
      (** Return frame [(pane_index, zoomed, overlay)] captured on
          {!Nav_open.open_inspector} (preserved across depth-1 inspector
          replacements) and restored by {!Nav_open.close_inspector}. *)
  workspace_return_stack : workspace_return_frame list;
      (** Explicit cross-workspace jump return frames captured by
          {!Nav_jump.jump_to_workspace} and restored on [Esc] without
          relying on {!inspector} or discarding an open Ask draft. *)
  overlay : Nav.overlay option;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  filter_focused : bool;
  sidebar_open : bool option;
      (** [None] = auto-docked when [cols >= 132] on non-[Micro] non-too-small
          viewports ([cols >= 132 && rows >= 24]), hidden narrower;
          [Some true] = explicitly shown (docked or floating drawer);
          [Some false] = explicitly collapsed. *)
  sidebar_focused : bool;
  sidebar_cursor : int;
  sidebar_scroll : int;
  collapsed_sidebar_sections : Nav.menu_section list;
  sidebar_width_delta : int;
  split_ratio_delta : float;
  inspector_scroll_offset : int;
  inspector_fold : fold_mode;
  detail_payload_fold : fold_mode;
  keeper_detail_scroll_offset : int;
  json_scroll_offset : int;
  help_scroll_offset : int;
  help_filter_query : string;
  queue_scroll_offset : int;
  dialog_scroll_offset : int;
  palette_scroll_offset : int;
  modal_edit_cursor : int;
  return_overlay : Nav.overlay option;
}

type pulse_pane =
  | Pulse_attention
  | Pulse_companies
  | Pulse_goals
  | Pulse_world

type freshness_state = {
  observer : Health.source_freshness;
  fleet : Health.source_freshness;
  view_stream : Health.source_freshness option;
  last_observer_cursor : int option;
  last_wall_unix : float;
  last_mono : Clock.Mono.t;
  server_offline : bool;
}

type mismatch_state =
  | Mismatch_none
  | Mismatch_recovering
  | Mismatch_halted

type server_identity = {
  health : Wire_common.server_health option;
  workspace : Wire_common.workspace_identity option;
  observer_instance_id : string option;
  observer_version : string option;
  observer_commit : string option;
  mismatch_state : mismatch_state;
  last_mismatch_epoch : Epoch.t option;
  autostart_attempted : bool;
  start_failure : string option;
      (** Why the last start of a local server failed, until one answers. *)
}

type discord_source = {
  target : Wire_discord_reply.target;
  speaker : string;
  excerpt : string;
}

type palette_mode =
  | Palette_commands
  | Palette_keepers
  | Palette_discord_replies of {
      epoch : Epoch.t;
      workspace : Wire_common.expected_workspace;
      sources : discord_source list;
    }

type palette_state = {
  mode : palette_mode;
  query : string;
  selected : int;
}

type modal_form_field = {
  key : string;
  label : Say.t;
  value : string;
  required : bool;
  secret : bool;
}

type direct_review =
  | Confirm_readers of Wire_board.Direct.checked
  | Check_submission of Wire_board.Direct.submission

type direct_status =
  | Publishing_direct of int
  | Recovering_direct of int
  | Unconfirmed_direct of Say.t
  | Refused_direct of Say.t

type direct_attempt = {
  submission : Wire_board.Direct.submission;
  status : direct_status;
  draft_fields : modal_form_field list;
  draft_focus : int;
}

type board_draft =
  | Workspace_post of Drafts.board_attachments
  | Attachment_conflict of Drafts.board_attachments
      (** The author asked for Direct after attaching a file. Enter must
          not publish the draft to the workspace in that case. *)
  | Direct_draft
  | Direct_review of direct_review

type correction_recovery =
  | Checking_label of Wire_verification.harness_verdict_decision
  | Reviewed_label of {
      submitted : Wire_verification.harness_verdict_decision;
      observed : Wire_verification.correction_history option;
    }

type goal_proof_read =
  | No_goal_read
  | Reading_goal_proof of int
  | Goal_standing of Wire_goal_confirmation.standing

type held_verification_reason = {
  reason_owner : Rbac.auth_session;
  reason_target : Nav.verification_target;
  reason_fields : modal_form_field list;
  reason_active : int;
  reason_cursor : int;
}

type goal_due_date_base = Due_date_read of string option | Due_date_sent
(** What a Goal edit form knows of the stored due date: the value it opened
    with, or nothing certain once a save from it carried a date change. *)

type inline_modal_state = {
  kind : Nav.inline_action_kind;
  fields : modal_form_field list;
  active_field : int;
  submitting : bool;
  submission_id : int;
  schedule_draft_id : string option;
  correction_recovery : correction_recovery option;
  board_draft : board_draft;
  addon_preview_at_open : Wire_lane_addon_packages.addon_package_preview option;
  skill_target_at_open : Yojson.Safe.t option;
  (** Skill edit and delete bind to this source and revision when opened.
      [None] cannot acquire a target from a later catalog or read reply. *)
  skill_preview_id : int option;
  (** Cleared on a draft edit or submission. Only this preview may settle. *)
  addon_check_failed_for : (string * string) option;
  (** Worker and request behind a failed repeat lookup. A late response may
      correct that notice until the operator edits or resubmits the draft. *)
  note_prefill_id : int option;
  (** [Some id] allows that note read to seed this open draft. [None] means
      there is no eligible prefill, including after an operator edit. *)
  goal_standing : goal_proof_read;
  (** A pending proof belongs to one opening of the confirmation dialog.
      Only that read can supply a proof for the person to confirm. *)
  prompt_as_read : Wire_prompts.prompt_item option;
  (** The prompt a [Nav.Prompt_override_form] saves over: as the list had it
      when the form opened, or as the server answered a save with it because
      it had changed. [None] in every other form. *)
  goal_due_date_base : goal_due_date_base;
  (** An untouched [Due_date_read] date stays out of the save. After
      [Due_date_sent] every save carries the date shown. [Due_date_read None]
      outside [Nav.Goal_upsert_form]. *)
  error : string option;
}

(** What answers a question: the choices that were picked, or the text that was
    typed. Nothing is answered while the list is empty or the text is blank. *)
type ask_answer_mode =
  | Ask_mode_choices of string list
  | Ask_mode_free_text

type ask_question_draft = {
  mode : ask_answer_mode;
  skipped : bool;
  (** Lies over the answer. The answer is there again when it is taken back. *)
  free_text : string;
  (** Stays when a choice is picked instead. *)
  free_text_cursor : int;
}

module Ask_draft_key : sig
  type t = {
    owner : Answer_guard.ask_owner;
    ask_id : string;
    question_id : string;
  }

  val compare : t -> t -> int
end

module Ask_draft_map : Map.S with type key = Ask_draft_key.t

type ask_modal = {
  ask : Wire_approvals.ask_row;
  lane_addon_declaration_id : string option;
  opens_study : bool;
  study_notes : Shared_types.Study_notes.t list;
  notes_open : bool;
  question_idx : int;
  cursor : int;
  prompt_scroll : int;
  editing_free_text : bool;
  submitting : bool;
  error : Say.t option;
}

(** What a second [U] would cut: one account of an OAuth provider of a Keeper, or a binding
    row of a connector. [keeper_name] is the Keeper the row names, as the
    unbind request sends it: a row bound to another Keeper since the first
    press is another target, and [U] asks again. *)
type unbind_target =
  | Unbind_oauth_provider of { keeper : string; provider : string; account : string }
  | Unbind_connector_target of {
      connector : string;
      target : Wire_connectors.binding_target;
      keeper_name : string;
    }

type toast_level =
  | Toast_info
  | Toast_success
  | Toast_warning
  | Toast_error

type toast_tag =
  | Toast_generic
  | Toast_quit_arm
  | Toast_keeper_stop_arm

type toast = {
  message : Say.t;
  level : toast_level;
  tag : toast_tag;
  expires_at : Clock.Mono.t;
}

(** 0-based terminal cell coordinate for mouse text selection. *)
type cell_pos = { x : int; y : int }

type mouse_selection_state =
  | No_selection
  | Dragging of { anchor : cell_pos; cursor : cell_pos }
  | Settled of { anchor : cell_pos; cursor : cell_pos; copied : bool }
(** App-internal drag-select state. [Dragging] tracks the live drag;
    [Settled] keeps the highlight after release until the next key,
    wheel, resize, or new press clears it. The settled text copy is
    performed by the app shell once (see [copied]). *)

type inspector_fetched_image = {
  url : string;
  png_bytes : string;
  dims : (int * int) option;
  decoded_rgba : (Masc_tui_term.Png_decode.rgba_image, string) result;
      (** Cached decoded RGBA pixels for half-block rendering (computed once
          when image bytes arrive, never re-decoded during render). *)
}

type image_inspector_state = {
  images : Wire_chat_history.retained_image list;
  index : int;
  zoom : float;
  pan_x : float;
  pan_y : float;
  fetched : inspector_fetched_image Observed.t;
}

type server_starting = {
  step : Server_boot.step option;
  retry_at : Clock.Mono.t option;
      (** [None] while the health or identity check is in flight. *)
}

type t = {
  epoch : Epoch.t;
  viewport : viewport;
  breakpoint : breakpoint;
  lang : Say.lang;
  theme_preset : Theme.preset;
  cli_lang_override : bool;
  cli_theme_override : bool;
  tz_offset_sec : int;
  tui_version : string;
  tui_commit : string option;
  nav : nav_state;
  freshness : freshness_state;
  server_identity : server_identity;
  auth_session : Rbac.auth_session;
  last_auth_recheck_mono : Clock.Mono.t option;
  server_starting : server_starting option;
      (** Startup reported by the current server, kept until the identity
          check settles or the connection scope changes. While
          [freshness.server_offline], the local server this TUI is starting. *)
  attention : Attention.t;
  incidents : Incidents.t;
  unknown_observation_topics : String_set.t;
      (** Notice names this build lacks that this process has already put
          in [incidents] once. The ledger may have dropped the entry since;
          the name is not put there again. Every notice with one still reads
          the screen again. *)
  drafts : Drafts.t;
  chat_origin : (Rbac.auth_session * Wire_common.workspace_identity option) option;
  (** The owner of chat drafts and unresolved Direct posts survives a
      health probe. Only [auth_session] grants access. A server restart
      can change the instance within the same workspace. The same identity check owns pending Lane action IDs. *)
  fleet : Fleet_state.t;
  keeper_context : Keeper_context_store.t;
  keeper_changes : Keeper_changes_store.t;
  work : Work_store.t;
  knowledge : Knowledge_state.t;
  runtime : Runtime_state.t;
  infra : Infra_store.t;
  config : Config_store.t;
  account : Account_store.t;
  personal_keepers : Personal_keepers_store.t;
  personal_memory : Personal_memory_store.t;
  palette : palette_state;
  global_search : Global_search_store.t;
  inline_modal : inline_modal_state option;
  held_verification_reason : held_verification_reason option;
  direct_attempt : direct_attempt option;
  (** The author's single outstanding Direct post survives closing the
      editor. A refused first send restores the editable fields once. *)
  image_inspector : image_inspector_state option;
  discord_replies : Discord_reply_store.t;
  ask_modal : ask_modal option;
  ask_drafts : ask_question_draft Ask_draft_map.t;
  (** What was picked or typed for each question. It belongs to the question and
      not to its window, so closing the window leaves it. It goes when the server
      has the answer or when the session is another person's. *)
  toast : toast option;
  quit_armed_at : Clock.Mono.t option;
  keeper_stop_armed : (string * Clock.Mono.t) option;
  unbind_armed : (unbind_target * Clock.Mono.t) option;
  typing_guard : Typing_guard.t;
  answer_guard : Answer_guard.t;
  keeper_resume_op_ids : (string * string * int) list;
  keeper_lifecycle_seq : int;
  modal_submission_seq : int;
  mouse_selection : mouse_selection_state;
  terminal_focused : bool;
}

type ask_modal_row =
  | Ask_row_choice of int * Wire_approvals.ask_choice
  | Ask_row_free_text
  | Ask_row_skip

type ask_live_status =
  | Ask_live_open
  | Ask_live_in_flight
  | Ask_live_closed

val next_keeper_lifecycle_seq : t -> int * t
(** Mint a strictly monotonic sequence number for a Keeper lifecycle POST or
    resume operation id. Never reset across epochs. *)

val next_modal_submission_id : t -> int * t
(** Mint a strictly monotonic identifier for a request owned by an inline
    modal. Never reset across epochs. *)

val modal_mark_submitting_with_id : inline_modal_state -> t -> int * t
(** Mint a fresh submission id via {!next_modal_submission_id} and mark the
    modal submitting with that exact [submission_id] and cleared error. *)

val interrupt_direct : direct_attempt -> direct_attempt
(** Release the ticket of a request that can no longer receive its reply. *)

val resume_direct : inline_modal_state -> t -> t * inline_modal_state
(** Restore the original fields and the status of the last Direct submission
    into the Board post form. Only a proven refusal resumes editing. *)

val equal_breakpoint : breakpoint -> breakpoint -> bool

val equal_composer_mode : composer_mode -> composer_mode -> bool

val equal_palette_mode : palette_mode -> palette_mode -> bool

val equal_mismatch_state : mismatch_state -> mismatch_state -> bool

val equal_pulse_pane : pulse_pane -> pulse_pane -> bool

val pulse_panes : t -> pulse_pane list
(** Ordered interactive panes rendered on [1 Pulse] (omitting [Pulse_attention]
    when the human action queue is empty). *)

val active_pulse_pane : t -> pulse_pane
(** Currently focused {!pulse_pane} derived from [m.nav.pane_index] and
    {!pulse_panes}. *)

val keeper_dive_focused : t -> bool
(** The selected Keeper detail occupies the body without the navigation menu. *)

val can_zoom_current_view : t -> bool
(** [true] iff [z] ([Toggle_zoom]) renders a zoomed detail view on the active
    screen (Keeper detail, [Keepers] with a selected keeper, [Knowledge], or a
    master-detail tab in [Work], [Runtime], or [Infra]). *)

val is_zoomed_active : t -> bool
(** Single SSOT for whether the active view is currently rendered zoomed
    ([m.nav.zoomed && can_zoom_current_view m]). *)

val classify_viewport : viewport -> breakpoint

val is_too_small_viewport : viewport -> bool

val initial :
  ?cols:int ->
  ?rows:int ->
  ?lang:Say.lang ->
  ?theme_preset:Theme.preset ->
  ?cli_lang_override:bool ->
  ?cli_theme_override:bool ->
  ?tz_offset_sec:int ->
  ?wall_unix:float ->
  ?tui_version:string ->
  ?tui_commit:string option ->
  ?auth_session:Rbac.auth_session ->
  unit ->
  t

val active_inspector : t -> Nav.inspector option

val tools_surface_keeper : t -> string option

val step_tools_surface_keeper : delta:int -> t -> t

val inspected_tool_backend : t -> string option

val active_machine_view : t -> Runtime_state.machine_view option

val drawer_queue :
  keeper:string -> t -> Fleet_state.chat_queue * Drafts.pending_message list
(** Server waiting rows and local transmissions not represented by those rows. *)

val target_keeper : t -> string option
(** The keeper the composer and the Ctrl+T drawer address: the composer's
    active keeper, else the selected roster keeper. *)

val target_keeper_key : t -> string
(** {!target_keeper}, or {!Drafts.target_keeper_key} when no Keeper is chosen:
    what is typed then is kept under that key. *)

val wardrobe_target : keeper:string -> t -> Wire_wardrobe.target option

val selected_keeper_name : t -> string option
(** Selected keeper name on [4 Keepers]: prefers the loaded roster summary and
    falls back to [fleet.selected_keeper] during cold-start jumps before the
    roster snapshot lands. *)

val target_keeper_for_lifecycle : t -> string option
(** Single-SSOT target keeper for lifecycle actions ([W]/[D], slash commands,
    and [Ctrl+K] palette): on [4 Keepers], yields [None] when a collapsed
    company header is focused on unzoomed [pane 0], else the selected keeper
    (including split [pane 1] and zoomed preview), else {!target_keeper}. *)

val is_personal_keepers_mode : t -> bool
(** [true] iff [fleet.fleet_mode = Nav.Fleet_personal], selecting the caller's
    own Personal Keepers surface ([/api/v1/auth/keepers*]) instead of the
    Operator Fleet surface on [4 Keepers]. *)

val shows_personal_keepers : t -> bool
(** [true] iff the user is actively viewing the Personal Keepers surface
    ([nav.workspace = Nav.Keepers] and {!is_personal_keepers_mode}). *)

val is_in_keeper_chat : t -> bool

val uses_keeper_split : width:int -> t -> bool

val composer_mode : t -> composer_mode
(** Compact auto-fold selector: on {!Compact} / {!Micro}, folds to
    {!Auto_folded_pill} strictly when composer is unfocused, draft is empty,
    voice is off, there is no active transmission for the target keeper, and
    the operator is not inside [Keepers > Chat]. *)

val tool_approval_markdown : lang:Say.lang -> Wire_approvals.held_tool_approval -> string
(** The full approval request, including the reason when one was supplied. *)

val with_toast :
  now:Clock.Mono.t ->
  ?duration_s:float ->
  ?tag:toast_tag ->
  level:toast_level ->
  Say.t ->
  t ->
  t

val with_incident :
  source:Health.incident_source ->
  summary:Say.t ->
  detail:string ->
  status:Health.incident_status ->
  t ->
  t
(** Append a Channel 3 historical incident to [m.incidents] using
    [m.freshness.last_wall_unix] without mutating Channel 2 live health. *)

val expire_toast : now:Clock.Mono.t -> t -> t

val rebuild_attention : t -> t
(** Recompute Channel 1 {!Attention.t} from authoritative work/knowledge
    slices without touching Channel 2 live health or Channel 3 incidents. *)

val mark_all_answers_stale : t -> t
(** Every answer of a read may be old. What the person opened stays open. *)

val mark_all_domains_stale : t -> t
(** {!mark_all_answers_stale}, and what the person opened closes. After a new
    handshake it may belong to another workspace or another session. *)

val selected_sandbox_keeper : t -> string option

val expected_workspace_of : t -> Wire_common.expected_workspace option
(** The workspace [/health] reported, as a write's [expected_workspace]
    precondition; [None] until a full health read named it. *)

val sync_runtime_companies_if_needed : t -> Runtime_state.t
(** The runtime store with Keeper companies synced from the observed Keepers;
    the store as it is when none is observed. *)
