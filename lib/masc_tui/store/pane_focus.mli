(** Which pane, list or text field takes the next key. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val goal_action_focused : Model.t -> bool

val can_block_goal : Model.t -> Wire_goals.goal_phase -> bool
(** [B] applies to the Goal in focus, never to the Goal behind a verification. *)

val is_keeper_lifecycle_surface : Model.t -> bool
(** [true] iff no overlay, Micro/too-small viewport gate, text-capture input,
    or sidebar focus is active and the operator is on [4 Keepers] (where bare
    [W]/[D] lifecycle hotkeys apply). *)

val memory_prompt_captures : keeper:string -> Model.t -> Wire_prompt_capture.prompt_capture_index Observed.t

val is_memory_explorer_surface : Model.t -> bool
(** [true] iff no overlay is open and the active body surface is Memory
    Explorer ([Knowledge > Memory] or [Keepers] split/zoomed [Keeper_memory]),
    where bare [d] switches to Diff view. *)

val is_memory_diff_pin_surface : Model.t -> bool
(** [true] iff {!is_memory_explorer_surface} holds and the active Memory
    subview is the diff-flow view ([Mem_diff_flow] / [Kmem_diff_flow]), where
    uppercase [D] pins the diff range instead of arming keeper stop. *)

val is_artifact_dive_search_active : Model.t -> bool
(** [true] iff no overlay/composer/filter/sidebar holds focus,
    [Knowledge > Artifacts] has detail focus (pane 1 or zoomed), and
    [knowledge.artifact_search_query] is non-empty after trimming. In this
    state bare [n]/[N] step search matches instead of firing Approval Strip
    [Fast_deny_top] (which remains reachable via [Alt+N]). *)

val is_keeper_config_active : Model.t -> bool
(** [true] when [overlay = None], no dive is active, and [4 Keepers] Split
    [pane 1] or zoomed view has [fleet.keeper_dive_tab = Keeper_config]. *)

val active_focus_scope : Model.t -> Nav.focus_scope

val focus_scope_chain : Model.t -> Keymap.scope list

val body_has_focus : Model.t -> bool
(** [true] iff the main workspace/dive body owns keyboard focus (composer is
    unfocused, filter bar is unfocused, and no overlay is open). Body card
    renderers MUST gate [focused] through this SSOT helper so two surfaces never
    appear simultaneously focused. *)

val pane_takes_keys : Model.t -> int -> bool
(** Keys go to pane [idx] of the body. What a card shows for its keys to act on is
    decided by this and not by {!pane_focused}: the terminal window can lose its
    focus and the keys still go where they went. *)

val pane_focused : Model.t -> int -> bool
(** [body_has_focus m && m.nav.pane_index = idx]. *)

val personal_memory_in_front : Model.t -> Personal_memory_store.view option
(** The open personal-Memory view, when the Keepers workspace is on the Memory
    tab of the view's Keeper. Away from it the view is dropped. *)

val personal_memory_focused : Model.t -> Personal_memory_store.view option
(** {!personal_memory_in_front} when keys reach that tab: no overlay, inspector,
    filter, sidebar or composer focus, the detail pane focused or zoomed, and
    the terminal window focused. *)

val personal_memory_confirming : Model.t -> bool
(** A retraction's confirmation is open and keys and pastes go to its reason.
    The terminal window's focus is not part of this: it moves neither. After a
    step no confirmation is open unless this holds. *)

val models_in_front : Model.t -> bool
(** The body shows the Models tab, whatever is open over it. *)

val models_takes_keys : Model.t -> bool
(** Keys go to the Models screen: nothing is open over it, the session may
    read and change the settings, and neither the filter, the sidebar nor the
    composer has the focus. *)

val models_finds_lines : Model.t -> bool
(** The Models screen has lines, so [/] looks for one of them and not for a command. *)

val models_types_text : Model.t -> bool
(** A letter is text on the Models screen now, not a key. *)

val detail_pane_focused : detail_index:int -> Model.t -> bool
(** [body_has_focus m] when zoomed into the active detail surface, otherwise
    {!pane_focused} [m detail_index]. *)

val asks_to_restore_preset : Model.t -> bool
(** Keys go to the detail of a preset, and it asks whether to restore it. After a
    step nothing is asked unless this holds, so the question is on the screen
    whenever the next [a] would restore. *)

val active_focus_label : Model.t -> Say.t
(** Concise human-readable indicator of the currently focused surface/pane for
    the footer focus pill (e.g. ["1/2 Fleet"], ["COMPOSER"], ["FILTER"]). *)

val is_board_detail_active : Model.t -> bool
(** [true] when no overlay or dive is open and [3 Knowledge > Board] has
    detail focus ([pane_index >= 1] or zoomed). *)

val is_wiki_detail_active : Model.t -> bool
(** The Wiki page card has focus or is zoomed, with no overlay or inspector. *)

val is_artifact_doc_search_active : Model.t -> bool
(** [true] when no overlay or dive is open and [3 Knowledge > Artifacts] has
    detail focus ([pane_index >= 1] or zoomed), routing [/], [n], and [N] to
    in-document artifact search. *)

val is_text_capture_active : Model.t -> bool
(** [true] when a free-text input surface (composer, filter bar, palette,
    settings field editor, retraction reason, a field of the Models screen, or
    inline modal) owns printable characters. *)

val is_typing_text : Model.t -> bool
(** {!is_text_capture_active}, less a form that was submitted and waits for its
    reply, a dialog without a field, an [Inline_action] overlay with no modal
    behind it, and a login on the Models screen that nothing is being written
    for. Where
    {!Typing_guard} starts: closing a field that takes typed keys is what turns
    the next letters into hotkeys. *)

val focused_artifact : Model.t -> Wire_artifacts.artifact_entry option
(** Authoritative artifact for [Nav.Media_viewer] rendering, scrolling, and
    actions: returns [Knowledge_documents_store.shown_artifact m.knowledge]. *)
