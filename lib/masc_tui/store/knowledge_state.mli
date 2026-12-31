(** What the Knowledge destination has read, and where the operator stands in each of its tabs. *)

open Masc_tui_core
open Masc_tui_protocol

module String_set : Set.S with type elt = string
module String_map : Map.S with type key = string

type memory_diff_window = Masc_tui_ui.Memory_flow.window_kind =
  | Window_24h
  | Window_7d
  | Window_30d
  | Window_revs of { from_rev : int; to_rev : int }

module Memory_diff_map :
  Map.S with type key = string option * memory_diff_window
(** Memory diffs by what the request asked for: the keeper ([None] for world
    memory) and the window. *)

type memory_view_mode =
  | View_evolution
  | View_facts
  | View_diff

type memory_facts_sort =
  | Sort_recency
  | Sort_retrieved

type memory_left_row =
  | Left_conflict of Wire_world_memory.memory_conflict
  | Left_world_scope
  | Left_writer of Wire_world_memory.librarian_writer_row

type memory_turn_read =
  | Turn_loading | Turn_absent | Turn_failed of string
  | Turn_read of Wire_turn_records.turn_transcript

type memory_fact_row =
  | Fact_ordinary of {
      turns : Memory_turns.t list;
      revision : int;
      fact : Wire_keeper_memory.keeper_ordinary_fact;
    }
  | Fact_source of Wire_keeper_memory.keeper_source_fact
  | Fact_source_invalidation of Wire_keeper_memory.keeper_source_invalidation

type memory_diff_item =
  | Keeper_added of Wire_memory_diff.memory_fact_entry
  | Keeper_updated of Wire_memory_diff.memory_updated_fact
  | Keeper_retracted of Wire_memory_diff.memory_retracted_fact
  | Keeper_invalidated of {
      fact : Wire_memory_diff.memory_retracted_fact;
      missing_premise_ids : string list;
    }
  | World_current of Wire_world_memory.world_claim
  | World_changed of Wire_memory_diff.world_claim_change

type world_memory_order = World_recent | World_changes | World_contributors

type world_story = {
  current_claim : Wire_world_memory.world_claim option;
  latest : memory_diff_item;
  seq : int option;
  claim : string;
  at_unix : float option;
  changes : int;
  authors : String_set.t;
}

type memory_reading_entry =
  | Reading_activity of {
      keeper : string;
      event : Wire_keeper_memory.memory_activity_event;
      notes : string list;
    }
  | Reading_ordinary_fact of {
      turns : Memory_turns.t list;
      turn_index : int;
      transcript : memory_turn_read;
      keeper : string;
      revision : int;
      fact : Wire_keeper_memory.keeper_ordinary_fact;
    }
  | Reading_source_fact of {
      keeper : string;
      fact : Wire_keeper_memory.keeper_source_fact;
    }
  | Reading_source_invalidation of {
      keeper : string;
      invalidation : Wire_keeper_memory.keeper_source_invalidation;
    }
  | Reading_diff_item of {
      keeper : string option;
      item : memory_diff_item;
    }

type memory_diagram_kind =
  | Diagram_pele_card
  | Diagram_formation_tree
  | Diagram_category_graph
  | Diagram_merge_pipeline
  | Diagram_merge_metrics
  | Diagram_world_graph

type memory_diagram_mode =
  | Diagram_mode_auto
  | Diagram_mode_mermaid
  | Diagram_mode_tree

type memory_diagram_payload =
  | Diagram_pele_png of {
      png : string;
      pixel_size : (int * int) option;
      format_label : string;
      fallback_lines : string list;
    }
  | Diagram_text of {
      lines : string list;
      note : string option;
    }

type memory_diagram_phase =
  | Preparing_diagram
  | Starting_renderer
  | Preparing_image
  | Loading_fonts
  | Rasterizing

type memory_diagram_render =
  | Diagram_rendering of { phase : memory_diagram_phase; started_at : Clock.Mono.t }
  | Diagram_rendered of memory_diagram_payload
  | Diagram_render_failed of string
      (** The render job's reason. [r] starts a new job. *)

type memory_diagram_source =
  | Diagram_source_event of string
  | Diagram_source_category_graph of string option
  | Diagram_source_merge_pipeline of string option
  | Diagram_source_merge_metrics of Masc_tui_ui.Memory_lineage.merge_chart_kind
  | Diagram_source_world_graph

val world_diagram_scope_key : string
(** Sentinel scope label stored in [memory_diagram_state.keeper] when
    [source = Diagram_source_world_graph]. Scope matching always checks
    [source], never this label. *)

type memory_diagram_state = {
  request_id : int;
  keeper : string;
  event_identity : string;
  source : memory_diagram_source;
  revision : int;
  kind : memory_diagram_kind;
  mode : memory_diagram_mode;
  render : memory_diagram_render;
  scroll : int;
  copy_source : string;
}

(** The page an open wiki edit form started from. The form's text came from
    this revision, so its save names this revision and sha256, and the
    server refuses the save if the page changed since. *)
type wiki_edit_base = {
  slug : string;
  replaces : Wire_wiki.wiki_version option;
      (** The page a save from the form is over; [None] once that page is gone. *)
  source : Wire_wiki.wiki_source;
  tags : string list;
}

type wiki_trail_stop = {
  stop_page : string;
  stop_scroll : int;
  stop_link : string option;
}
(** A page left by following one of its body links: where it was scrolled to
    and which link was followed. *)

type wiki_reading = {
  reading_page : string;
  selected_link : string option;
      (** The selected body link, as written in the Markdown. *)
  trail : wiki_trail_stop list;
      (** Pages left by following body links to reach [reading_page], newest
          first. *)
}

type vote_target =
  | Vote_post of string
  | Vote_comment of { post_id : string; comment_id : string }

type threaded_comment = {
  comment : Wire_board.board_comment;
  depth : int;
  is_reply : bool;
}

type thread_view = Thread_post | Thread_comments
type thread_target = Listed_post of string | Unlisted_jump of string
(** Only explicit navigation to a post outside the feed can override the row.
    Filtering a listed post out never changes the origin of its read. *)

type comment_jump_state =
  | Comment_jump_pending of {
      post_id : string;
      comment_id : string;
    }
  | Comment_jump_missing of {
      post_id : string;
      comment_id : string;
    }
(** Outcome of jumping directly to a specific comment (e.g. from [Ctrl+K]
    global search) so an older/truncated or deleted comment is reported
    honestly instead of silently landing on comment #1 or "No comments". *)

type memory_subview =
  | Mem_diff_flow
  | Mem_health_ledger
  | Mem_context

type keeper_memory_subview =
  | Kmem_diff_flow
  | Kmem_health
  | Kmem_facts_tree
  | Kmem_journal

type doc_tab_key =
  | Tab_wiki of string
  | Tab_artifact of string
(** Closed identity for an open Knowledge document tab (Wiki page slug or
    published Artifact id). *)

type doc_tabs = {
  open_tabs : doc_tab_key list;
  active : doc_tab_key option;
      (** Currently focused open tab, or [None] when [open_tabs] is empty or
          the current filtered list selection is not an open tab. *)
}

type artifact_share_change =
  | Share_pending of Epoch.t
  | Share_answered_at of Clock.Mono.t

type t = {
  active_tab : Nav.knowledge_tab;
  board : Wire_board.board_feed Observed.t;
  board_hearths : Wire_board.board_hearth_entry list Observed.t;
  board_signal_only : bool;
  board_sort_by : Wire_board.board_sort;
  board_hearth : string option;
  expanded_succession_chains : String_set.t;
  active_thread :
    (Wire_board.board_post * Wire_board.board_comment list) Observed.t;
  active_thread_target : thread_target option;
  thread_view : thread_view;
  thread_selected_comment : string option;
  thread_comment_jump : comment_jump_state option;
  thread_comment_scroll : int;
  armed_vote : (vote_target * [ `Up | `Down ]) option;
  wiki_index : Wire_wiki.wiki_index Observed.t;
  wiki_pages : Wire_wiki.wiki_page_detail Observed.t String_map.t;
      (** One slot per page slug. *)
  wiki_log : Wire_wiki.wiki_log_response Observed.t;
  wiki_search : Wire_wiki.wiki_search_response Observed.t;
  wiki_lint : Wire_wiki.wiki_lint_report Observed.t;
  wiki_edit_base : wiki_edit_base option;
  pending_wiki_edit_slug : string option;
      (** Wiki slug whose edit modal should open automatically once its fresh
          page detail arrives (Issue #54490). *)
  pending_wiki_jump_slug : string option;
      (** A wiki jump whose slug the loaded index did not list yet. The next
          [Knowledge_documents_store.apply_wiki_index] selects it; moving the selection forgets it. *)
  wiki_reading : wiki_reading option;
      (** Applies only while [reading_page] is the selected wiki page.
          Selecting a page by slug or moving the list selection forgets it;
          following a link or returning sets it. *)
  artifacts : Wire_artifacts.artifact_entry list Observed.t;
  artifact_list_generation : int;
  active_artifact_detail : Wire_artifacts.published_artifact_detail Observed.t;
  active_artifact_detail_target : string option;
  artifact_share_changes : artifact_share_change String_map.t;
  pending_artifact_revision : (string * int option) option;
  artifact_view_mode : [ `Document | `Raw_source ];
  artifact_checks : Wire_artifacts.artifact_check_listing Observed.t;
  artifact_search_query : string;
  artifact_search_match_idx : int;
  wiki_doc_tabs : doc_tabs;
  artifact_doc_tabs : doc_tabs;
  world_memory : Wire_world_memory.world_memory Observed.t;
  memory_diffs : Wire_memory_diff.memory_diff Observed.t Memory_diff_map.t;
  memory_os_internals :
    Wire_keeper_memory_journal.memory_os_internals Observed.t String_map.t;
      (** One slot per keeper. *)
  keeper_memory_facts :
    Wire_keeper_memory.keeper_memory_facts Observed.t String_map.t;
      (** One slot per keeper. *)
  keeper_memory_activity :
    Wire_keeper_memory.keeper_memory_activity Observed.t String_map.t;
      (** One slot per keeper. *)
  keeper_memory_health : Wire_keeper_memory_health.keeper_memory_health_row list Observed.t;
  memory_subview : memory_subview;
  keeper_memory_subview : keeper_memory_subview;
  memory_health_keeper :
    (string * Wire_keeper_memory_health.keeper_memory_health_row option) Observed.t;
  workspace_memory_ledger : Wire_workspace_memory.workspace_memory_ledger Observed.t;
  workspace_memory_ledger_auth_denied : bool;
  workspace_memory_context : Wire_workspace_memory.workspace_memory_context Observed.t;
  workspace_memory_context_auth_denied : bool;
  keeper_memory_facts_auth_denied : String_set.t;
  collapsed_fact_categories : String_set.t;
  facts_selected_index : int;
  keeper_memory_journal :
    (string * Wire_keeper_memory_journal.keeper_memory_journal) Observed.t;
  keeper_memory_journal_auth_denied : String_set.t;
  memory_subview_scroll : int;
  memory_diff_window : memory_diff_window;
  prev_window_before_pin : memory_diff_window option;
  memory_diff_keeper : string option;
  memory_view_mode : memory_view_mode;
  world_order : world_memory_order;
  world_chart : Masc_tui_ui.Memory_flow.chart_mode option;
  memory_turn_window : Memory_turns.window;
  memory_facts_sort : memory_facts_sort;
  selected_fact_index : int;
  facts_scroll_offset : int;
  selected_activity_index : int;
  activity_scroll_offset : int;
  selected_diff_index : int;
  memory_reading : memory_reading_entry option;
  memory_reading_scroll : int;
  memory_diagram : memory_diagram_state option;
  memory_diagram_seq : int;
  memory_flow_mode : Masc_tui_ui.Memory_flow.chart_mode;
  pending_memory_acts : int String_map.t;
  last_memory_act_answer : (string * Wire_world_memory.memory_act_answer) option;
  selected_index : int;
  scroll_offset : int;
  diff_scroll_offset : int;
  detail_scroll_offset : int;
  pulse_thread_index : int;
  filter_query : string;
}

val empty : t

val active_thread_id : t -> string option
val targets_post : post_id:string -> t -> bool
val equal_memory_diff_window : memory_diff_window -> memory_diff_window -> bool
val equal_memory_view_mode : memory_view_mode -> memory_view_mode -> bool
val equal_memory_diagram_kind :
  memory_diagram_kind -> memory_diagram_kind -> bool
val equal_memory_diagram_mode :
  memory_diagram_mode -> memory_diagram_mode -> bool
val next_memory_diagram_mode : memory_diagram_mode -> memory_diagram_mode

val max_open_doc_tabs : int
(** Maximum number of simultaneously open document tabs per Knowledge surface
    (Wiki or Artifacts). Opening past this bound evicts the oldest tab FIFO. *)

val equal_doc_tab_key : doc_tab_key -> doc_tab_key -> bool
val doc_tab_id : doc_tab_key -> string
val reset_detail_scroll : t -> t

val equal_memory_subview : memory_subview -> memory_subview -> bool
val equal_keeper_memory_subview :
  keeper_memory_subview -> keeper_memory_subview -> bool

val empty_doc_tabs : doc_tabs

val doc_tabs_for : Masc_tui_core.Nav.knowledge_tab -> t -> doc_tabs

val equal_vote_target : vote_target -> vote_target -> bool

val set_tab_raw : Masc_tui_core.Nav.knowledge_tab -> t -> t

val settle_failed : reason:string -> retryable:bool -> at:Masc_tui_core.Clock.Mono.t -> 'a Masc_tui_core.Observed.t -> 'a Masc_tui_core.Observed.t
