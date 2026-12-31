open Masc_tui_core
open Masc_tui_protocol

module String_set = Set.Make (String)
module String_map = Map.Make (String)

type memory_diff_window = Masc_tui_ui.Memory_flow.window_kind =
  | Window_24h
  | Window_7d
  | Window_30d
  | Window_revs of { from_rev : int; to_rev : int }

let compare_memory_diff_window a b =
  match a, b with
  | Window_24h, Window_24h | Window_7d, Window_7d | Window_30d, Window_30d -> 0
  | Window_revs x, Window_revs y -> (
      match Int.compare x.from_rev y.from_rev with
      | 0 -> Int.compare x.to_rev y.to_rev
      | c -> c)
  | Window_24h, (Window_7d | Window_30d | Window_revs _)
  | Window_7d, (Window_30d | Window_revs _)
  | Window_30d, Window_revs _ ->
      -1
  | Window_7d, Window_24h
  | Window_30d, (Window_24h | Window_7d)
  | Window_revs _, (Window_24h | Window_7d | Window_30d) ->
      1

module Memory_diff_map = Map.Make (struct
  type t = string option * memory_diff_window

  let compare (keeper_a, window_a) (keeper_b, window_b) =
    match Option.compare String.compare keeper_a keeper_b with
    | 0 -> compare_memory_diff_window window_a window_b
    | c -> c
end)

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

let world_diagram_scope_key = "__world__"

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

type wiki_edit_base = {
  slug : string;
  replaces : Wire_wiki.wiki_version option;
  source : Wire_wiki.wiki_source;
  tags : string list;
}

type wiki_trail_stop = {
  stop_page : string;
  stop_scroll : int;
  stop_link : string option;
}

type wiki_reading = {
  reading_page : string;
  selected_link : string option;
  trail : wiki_trail_stop list;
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

type comment_jump_state =
  | Comment_jump_pending of {
      post_id : string;
      comment_id : string;
    }
  | Comment_jump_missing of {
      post_id : string;
      comment_id : string;
    }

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

type doc_tabs = {
  open_tabs : doc_tab_key list;
  active : doc_tab_key option;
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
  wiki_log : Wire_wiki.wiki_log_response Observed.t;
  wiki_search : Wire_wiki.wiki_search_response Observed.t;
  wiki_lint : Wire_wiki.wiki_lint_report Observed.t;
  wiki_edit_base : wiki_edit_base option;
  pending_wiki_edit_slug : string option;
  pending_wiki_jump_slug : string option;
  wiki_reading : wiki_reading option;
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
  keeper_memory_facts :
    Wire_keeper_memory.keeper_memory_facts Observed.t String_map.t;
  keeper_memory_activity :
    Wire_keeper_memory.keeper_memory_activity Observed.t String_map.t;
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

let max_open_doc_tabs = 6

let active_thread_id t =
  Option.map (function Listed_post id | Unlisted_jump id -> id) t.active_thread_target

let targets_post ~post_id t =
  Option.equal String.equal (active_thread_id t) (Some post_id)

let empty_doc_tabs = { open_tabs = []; active = None }

let equal_doc_tab_key a b =
  match (a, b) with
  | Tab_wiki x, Tab_wiki y -> String.equal x y
  | Tab_artifact x, Tab_artifact y -> String.equal x y
  | Tab_wiki _, Tab_artifact _ | Tab_artifact _, Tab_wiki _ -> false

let doc_tab_id = function
  | Tab_wiki slug -> slug
  | Tab_artifact id -> id

let doc_tabs_for tab t =
  match tab with
  | Nav.Knowledge_wiki -> t.wiki_doc_tabs
  | Nav.Knowledge_artifacts -> t.artifact_doc_tabs
  | Nav.Knowledge_board | Nav.Knowledge_memory -> empty_doc_tabs

let empty =
  {
    active_tab = Nav.Knowledge_board;
    board = Observed.unreported;
    board_hearths = Observed.unreported;
    board_signal_only = true;
    board_sort_by = Wire_board.Sort_recent;
    board_hearth = None;
    expanded_succession_chains = String_set.empty;
    active_thread = Observed.absent;
    active_thread_target = None;
    thread_view = Thread_post;
    thread_selected_comment = None;
    thread_comment_jump = None;
    thread_comment_scroll = 0;
    armed_vote = None;
    wiki_index = Observed.unreported;
    wiki_pages = String_map.empty;
    wiki_log = Observed.unreported;
    wiki_search = Observed.absent;
    wiki_lint = Observed.unreported;
    wiki_edit_base = None;
    pending_wiki_edit_slug = None;
    pending_wiki_jump_slug = None;
    wiki_reading = None;
    artifacts = Observed.unreported;
    artifact_list_generation = 0;
    active_artifact_detail = Observed.absent;
    active_artifact_detail_target = None;
    artifact_share_changes = String_map.empty;
    pending_artifact_revision = None;
    artifact_view_mode = `Document;
    artifact_checks = Observed.unreported;
    artifact_search_query = "";
    artifact_search_match_idx = 0;
    wiki_doc_tabs = empty_doc_tabs;
    artifact_doc_tabs = empty_doc_tabs;
    world_memory = Observed.unreported;
    memory_diffs = Memory_diff_map.empty;
    memory_os_internals = String_map.empty;
    keeper_memory_facts = String_map.empty;
    keeper_memory_activity = String_map.empty;
    keeper_memory_health = Observed.unreported;
    memory_subview = Mem_diff_flow;
    keeper_memory_subview = Kmem_diff_flow;
    memory_health_keeper = Observed.unreported;
    workspace_memory_ledger = Observed.unreported;
    workspace_memory_ledger_auth_denied = false;
    workspace_memory_context = Observed.unreported;
    workspace_memory_context_auth_denied = false;
    keeper_memory_facts_auth_denied = String_set.empty;
    collapsed_fact_categories = String_set.empty;
    facts_selected_index = 0;
    keeper_memory_journal = Observed.unreported;
    keeper_memory_journal_auth_denied = String_set.empty;
    memory_subview_scroll = 0;
    memory_diff_window = Window_24h;
    prev_window_before_pin = None;
    memory_diff_keeper = None;
    memory_view_mode = View_facts;
    world_order = World_recent;
    world_chart = None;
    memory_turn_window = Memory_turns.Ten;
    memory_facts_sort = Sort_recency;
    selected_fact_index = 0;
    facts_scroll_offset = 0;
    selected_activity_index = 0;
    activity_scroll_offset = 0;
    selected_diff_index = 0;
    memory_reading = None;
    memory_reading_scroll = 0;
    memory_diagram = None;
    memory_diagram_seq = 0;
    memory_flow_mode = Masc_tui_ui.Memory_flow.Flow_io;
    pending_memory_acts = String_map.empty;
    last_memory_act_answer = None;
    selected_index = 0;
    scroll_offset = 0;
    diff_scroll_offset = 0;
    detail_scroll_offset = 0;
    pulse_thread_index = 0;
    filter_query = "";
  }

let equal_vote_target a b =
  match a, b with
  | Vote_post x, Vote_post y -> String.equal x y
  | Vote_comment x, Vote_comment y ->
      String.equal x.post_id y.post_id && String.equal x.comment_id y.comment_id
  | Vote_post _, Vote_comment _ | Vote_comment _, Vote_post _ -> false
let equal_memory_diff_window a b =
  match a, b with
  | Window_24h, Window_24h | Window_7d, Window_7d | Window_30d, Window_30d ->
      true
  | Window_revs x, Window_revs y ->
      Int.equal x.from_rev y.from_rev && Int.equal x.to_rev y.to_rev
  | Window_24h, (Window_7d | Window_30d | Window_revs _)
  | Window_7d, (Window_24h | Window_30d | Window_revs _)
  | Window_30d, (Window_24h | Window_7d | Window_revs _)
  | Window_revs _, (Window_24h | Window_7d | Window_30d) ->
      false

let memory_view_mode_rank = function
  | View_evolution -> 0
  | View_facts -> 1
  | View_diff -> 2

let equal_memory_view_mode a b =
  Int.equal (memory_view_mode_rank a) (memory_view_mode_rank b)

let memory_diagram_kind_rank = function
  | Diagram_pele_card -> 0
  | Diagram_formation_tree -> 1
  | Diagram_category_graph -> 2
  | Diagram_merge_pipeline -> 3
  | Diagram_merge_metrics -> 4
  | Diagram_world_graph -> 5

let equal_memory_diagram_kind a b =
  Int.equal (memory_diagram_kind_rank a) (memory_diagram_kind_rank b)

let memory_diagram_mode_rank = function
  | Diagram_mode_auto -> 0
  | Diagram_mode_mermaid -> 1
  | Diagram_mode_tree -> 2

let equal_memory_diagram_mode a b =
  Int.equal (memory_diagram_mode_rank a) (memory_diagram_mode_rank b)

let next_memory_diagram_mode = function
  | Diagram_mode_auto -> Diagram_mode_mermaid
  | Diagram_mode_mermaid -> Diagram_mode_tree
  | Diagram_mode_tree -> Diagram_mode_auto


let set_tab_raw active_tab t =
  let memory_diff_window, prev_window_before_pin =
    if Nav.equal_knowledge_tab active_tab Nav.Knowledge_memory then
      (t.memory_diff_window, t.prev_window_before_pin)
    else
      match t.memory_diff_window with
      | Window_revs _ ->
          let restored =
            match t.prev_window_before_pin with
            | Some (Window_24h | Window_7d | Window_30d as w) -> w
            | Some (Window_revs _) | None -> Window_24h
          in
          (restored, None)
      | Window_24h | Window_7d | Window_30d -> (t.memory_diff_window, None)
  in
  {
    t with
    active_tab;
    memory_diff_window;
    prev_window_before_pin;
    armed_vote = None;
    thread_view = Thread_post;
    thread_selected_comment = None;
    thread_comment_jump = None;
    thread_comment_scroll = 0;
    artifact_search_query = "";
    artifact_search_match_idx = 0;
    pending_artifact_revision = None;
    selected_index = 0;
    scroll_offset = 0;
    diff_scroll_offset = 0;
    detail_scroll_offset = 0;
    memory_reading = None;
    memory_reading_scroll = 0;
    memory_diagram = None;
    pending_wiki_edit_slug = None;
  }

(* A read's failure settles the slot it answers. A failure that replaced the
   value before still does, through [Observed.without_value]. *)
let settle_failed ~reason ~retryable ~at slot =
  Observed.settle
    (Observed.answer_failed (Observed.failure ~reason ~retryable ~at))
    (Observed.without_value slot)

let reset_detail_scroll t = { t with detail_scroll_offset = 0 }

let memory_subview_rank = function
  | Mem_diff_flow -> 0
  | Mem_health_ledger -> 1
  | Mem_context -> 2

let equal_memory_subview a b =
  Int.equal (memory_subview_rank a) (memory_subview_rank b)

let keeper_memory_subview_rank = function
  | Kmem_diff_flow -> 0
  | Kmem_health -> 1
  | Kmem_facts_tree -> 2
  | Kmem_journal -> 3

let equal_keeper_memory_subview a b =
  Int.equal (keeper_memory_subview_rank a) (keeper_memory_subview_rank b)
