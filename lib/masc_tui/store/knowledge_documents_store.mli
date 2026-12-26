(** Wiki and Artifact tabs: filtering, the documents held open beside a list, links, revisions, checks, and their reads. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

val wiki_page_for :
  slug:string -> Knowledge_state.t -> Wire_wiki.wiki_page_detail Observed.t
(** [slug]'s slot. [Unreported] until the page route answers for [slug]. *)

val set_wiki_page :
  slug:string -> Wire_wiki.wiki_page_detail Observed.t -> Knowledge_state.t -> Knowledge_state.t
val open_doc_tabs_for : Nav.knowledge_tab -> Knowledge_state.t -> Knowledge_state.doc_tab_key list
val active_doc_tab_for : Nav.knowledge_tab -> Knowledge_state.t -> Knowledge_state.doc_tab_key option
val has_open_doc_tabs_for : Nav.knowledge_tab -> Knowledge_state.t -> bool
val doc_tab_label : Knowledge_state.t -> Knowledge_state.doc_tab_key -> string
(** Display title for [key] resolved from the loaded Wiki index or Artifacts
    list, falling back to its canonical slug or id when unloaded. *)

val open_doc_tab : Knowledge_state.doc_tab_key -> Knowledge_state.t -> Knowledge_state.t
(** Open [key] in its domain tab strip (deduplicating if already open and
    evicting the oldest tab FIFO when exceeding {!Knowledge_state.max_open_doc_tabs}). Ignores
    blank identifiers and documents absent from an already-loaded backing list.
    Synchronizes selection when [t.active_tab] matches. *)

val activate_doc_tab : Knowledge_state.doc_tab_key -> Knowledge_state.t -> Knowledge_state.t
(** Focus [key] if currently open in its domain tab strip; no-op otherwise.
    Drops vanished tabs without clearing [filter_query]; synchronizes list
    selection when [t.active_tab] matches and [key] exists. *)

val cycle_doc_tab : Keymap.cycle_dir -> Knowledge_state.t -> Knowledge_state.t
(** Prune vanished tabs and cycle to the previous or next open document tab
    (wrapping around) on [Knowledge_wiki] or [Knowledge_artifacts]. No-op on
    other tabs or when no tabs remain. *)

val close_doc_tab : Knowledge_state.doc_tab_key -> Knowledge_state.t -> Knowledge_state.t
(** Close [key] from its domain tab strip, pruning vanished neighbors. Closing
    an inactive tab preserves the active tab; closing the active tab falls back
    deterministically to the nearest surviving right neighbor, then left
    neighbor, then [None]. *)

val close_active_doc_tab : Knowledge_state.t -> Knowledge_state.t
(** Close the currently active document tab on [Knowledge_wiki] or
    [Knowledge_artifacts]. No-op on other tabs or when no tab is active. *)

val clear_artifact_doc_tabs : Knowledge_state.t -> Knowledge_state.t
(** Clear all open artifact document tabs (used on auth demotion when artifact
    catalog or detail read access is revoked). *)

val toggle_artifact_view_mode : Knowledge_state.t -> Knowledge_state.t
val apply_artifact_checks :
  observed_at:Clock.Mono.t -> Wire_artifacts.artifact_check_listing -> Knowledge_state.t -> Knowledge_state.t
val apply_artifact_check_update :
  observed_at:Clock.Mono.t -> Wire_artifacts.artifact_check -> Knowledge_state.t -> Knowledge_state.t

type artifact_check_reading =
  | Check_known of Wire_artifacts.artifact_check option
      (** [None]: nobody has marked this revision. *)
  | Check_unreadable of { file : string; error : string }
      (** The listing has no record of this revision, and the server could not
          read [file], which may be that record. *)
  | Check_not_read  (** No listing has been read. *)

val artifact_check_for :
  id:string -> revision:int -> Knowledge_state.t -> artifact_check_reading
val set_pending_artifact_revision :
  (string * int option) option -> Knowledge_state.t -> Knowledge_state.t
val clear_pending_artifact_revision : Knowledge_state.t -> Knowledge_state.t
val is_json_artifact : Wire_artifacts.artifact_entry -> bool
val matches_pending_artifact_revision :
  id:string -> revision:int -> Knowledge_state.t -> bool
val note_artifact_share_change :
  id:string -> Knowledge_state.artifact_share_change -> Knowledge_state.t -> Knowledge_state.t
val artifact_read_after_share :
  id:string -> epoch:Epoch.t -> requested_at:Clock.Mono.t -> Knowledge_state.t -> bool
val apply_artifact_share_result :
  observed_at:Clock.Mono.t -> Wire_artifacts.artifact_share_result -> Knowledge_state.t -> Knowledge_state.t option
(** [None] if superseded. A reply for another publication leaves the viewer alone. *)

val set_artifact_search : string -> Knowledge_state.t -> Knowledge_state.t
val step_artifact_search_match : delta:int -> match_count:int -> Knowledge_state.t -> Knowledge_state.t
val artifact_revision_step : delta:int -> Knowledge_state.t -> (string * int) option
val apply_wiki_index :
  observed_at:Clock.Mono.t -> Wire_wiki.wiki_index -> Knowledge_state.t -> Knowledge_state.t
val apply_wiki_log :
  observed_at:Clock.Mono.t -> Wire_wiki.wiki_log_response -> Knowledge_state.t -> Knowledge_state.t
val apply_wiki_search :
  observed_at:Clock.Mono.t -> Wire_wiki.wiki_search_response -> Knowledge_state.t -> Knowledge_state.t
val apply_wiki_lint :
  observed_at:Clock.Mono.t -> Wire_wiki.wiki_lint_report -> Knowledge_state.t -> Knowledge_state.t
type wiki_lint = {
  tally : Wire_wiki.wiki_lint_tally;
  duplicates : Wire_wiki.wiki_duplicate_candidate list;
  orphans : string list;  (** Pages nothing links to. *)
}

val wiki_lint : Knowledge_state.t -> wiki_lint option
(** What the last lint report says, or the index until one is read. *)

val wiki_log_entries : Knowledge_state.t -> Wire_wiki.wiki_log_entry list

val invalidate_artifacts : Knowledge_state.t -> Knowledge_state.t
(** Reads admitted before this change can only provide a prior observation. *)

val apply_artifacts :
  ?freshness:Observed.freshness -> observed_at:Clock.Mono.t -> Wire_artifacts.artifact_entry list -> Knowledge_state.t -> Knowledge_state.t
val apply_artifact_detail :
  observed_at:Clock.Mono.t ->
  Wire_artifacts.published_artifact_detail ->
  Knowledge_state.t ->
  Knowledge_state.t
val apply_earlier_artifact_body :
  observed_at:Clock.Mono.t ->
  Wire_artifacts.published_artifact_detail ->
  Knowledge_state.t ->
  Knowledge_state.t
val mark_artifact_detail_failed :
  target:string ->
  at:Clock.Mono.t ->
  reason:string ->
  retryable:bool ->
  Knowledge_state.t ->
  Knowledge_state.t

val request_wiki_edit : slug:string -> Knowledge_state.t -> Knowledge_state.t
(** Remember that the operator pressed [e] on [slug] while its page body was
    missing or stale, so the edit modal opens when the fresh page arrives. *)

val clear_pending_wiki_edit : Knowledge_state.t -> Knowledge_state.t
(** Forget any pending auto-open wiki edit request. *)

val begin_wiki_edit : Wire_wiki.wiki_page_detail -> Knowledge_state.t -> Knowledge_state.t
(** Remember [page] as the base of the edit form that opens on it. *)

val continue_wiki_edit :
  Wire_wiki.wiki_save ->
  Wire_wiki.wiki_page_detail option ->
  Knowledge_state.t ->
  Knowledge_state.t
(** The page moved before [save] arrived: the open form's next save is over
    the page as the server answered with it, or makes the page again when it
    is gone. *)

val end_wiki_edit : Knowledge_state.t -> Knowledge_state.t
(** Forget the base once the page is saved. *)

val wiki_search_matching_query :
  Knowledge_state.t -> Wire_wiki.wiki_search_response option
(** Returns the observed wiki search response when [t.filter_query] is
    non-blank and matches [resp.query] case-insensitively after trimming. *)

val wiki_pages_filtered : Knowledge_state.t -> Wire_wiki.wiki_page_summary list
val cluster_wiki_pages :
  Wire_wiki.wiki_page_summary list ->
  (string option * Wire_wiki.wiki_page_summary list) list
(** Language-neutral topic clustering of Wiki pages ([None] represents
    untagged General pages). *)

val wiki_row : Knowledge_state.t -> selected_index:int -> int * int
(** The heading row and the row the page at [selected_index] takes in the list. *)

val wiki_display_pages : Knowledge_state.t -> Wire_wiki.wiki_page_summary list
(** Flattened visual display order matching {!cluster_wiki_pages}. *)

val selected_wiki_page : Knowledge_state.t -> Wire_wiki.wiki_page_summary option

(** The selected detail target, including a jump the current index has yet
    to list. [selected_wiki_page] only returns an actual index summary. *)
val selected_wiki_slug : Knowledge_state.t -> string option

val artifacts_filtered : Knowledge_state.t -> Wire_artifacts.artifact_entry list
(** The Artifacts list rows: every artifact whose title, id or body SHA-256
    contains the filter text. *)

val selected_artifact : Knowledge_state.t -> Wire_artifacts.artifact_entry option
val artifact_observation_for_entry :
  Wire_artifacts.artifact_entry ->
  Knowledge_state.t ->
  Wire_artifacts.published_artifact_detail Observed.t
(** A read of another publication tells us nothing about this one, even
    when their bodies have the same digest. *)

val selected_artifact_detail :
  Knowledge_state.t -> Wire_artifacts.published_artifact_detail Observed.t
(** The selected publication's observation, or [Unreported] without a selection. *)

val artifact_detail_for_entry :
  Wire_artifacts.artifact_entry ->
  Knowledge_state.t ->
  Wire_artifacts.published_artifact_detail option
(** Look up the observed detail for the same publication ID. Revisions of
    that publication may share content with other publications. *)

val artifact_detail_for_sharing :
  Wire_artifacts.artifact_entry ->
  Knowledge_state.t ->
  Wire_artifacts.published_artifact_detail option
(** A stale detail may still be displayed but cannot supply a link or a write version. *)

val shown_artifact : Knowledge_state.t -> Wire_artifacts.artifact_entry option
(** {!selected_artifact} at the revision on the screen: the one that was read, and
    the listed one until then. *)

val artifact_revision_to_read :
  Wire_artifacts.artifact_entry -> Knowledge_state.t -> int option
(** The revision a new read of the entry asks for: the one the reader stepped
    to, on its way or on screen, else [None], which the server answers with the
    newest.

    An answer names every revision there was, and one that names a newer revision
    than its own is taken for one the reader stepped to. So no other read names a
    revision, not even the list's: from an old list the answer would hold the
    reader to an old revision. *)

val artifact_detail_failure_for_entry :
  Wire_artifacts.artifact_entry -> Knowledge_state.t -> string option
val select_wiki_slug : slug:string -> Knowledge_state.t -> Knowledge_state.t
(** Select [slug] on [Knowledge_wiki], clearing [filter_query] if hidden. *)

val wiki_page_links : Wire_wiki.wiki_page_detail -> (string * string) list
(** Existing page links from the detail response, as (target as written,
    page slug). A page embed counts as the link {!wiki_markdown_embeds}
    draws for it. *)

val wiki_page_names_artifacts_by_title : Wire_wiki.wiki_page_detail -> bool
(** The page embeds an artifact without its own label that the store did not
    report missing. {!wiki_markdown_embeds} names it by its title, which only
    the artifact list carries. *)

val wiki_markdown_embeds :
  lang:Say.lang -> Knowledge_state.t -> Wire_wiki.wiki_page_detail -> Masc_tui_ui.Markdown.embed list
(** How the page body shows the embeds the server found. An existing page
    embed is a link. An image is a retained image when the terminal draws
    graphics, and its label otherwise; other embeds are muted notes. An
    artifact embed without a label is named by its title from the artifact
    list, or by its id until that list is read. Embeds the server could not
    parse are left as written. *)

val selected_wiki_link : slug:string -> Knowledge_state.t -> string option
(** The selected body link of wiki page [slug]. *)

val select_wiki_link : slug:string -> string option -> Knowledge_state.t -> Knowledge_state.t
(** Select a body link of wiki page [slug], keeping the page's trail. *)

val follow_wiki_link :
  from:string -> link:string -> target:string -> Knowledge_state.t -> Knowledge_state.t
(** Select page [target], recording [from], its scroll and [link] on the
    trail. The link must already have been resolved by the source detail. *)

val wiki_link_back : slug:string -> Knowledge_state.t -> Knowledge_state.t option
(** Return to the page last left by following a body link from the trail of
    page [slug], with its scroll and link. [None] when the trail is empty. *)

val select_artifact_by_id : id_or_sha:string -> Knowledge_state.t -> Knowledge_state.t
(** Select [id_or_sha] on [Knowledge_artifacts], clearing [filter_query] if
    hidden and resetting in-document search state. *)

val record_doc_tab : Knowledge_state.doc_tab_key -> Knowledge_state.t -> Knowledge_state.t

val prune_domain_tabs : Masc_tui_core.Nav.knowledge_tab -> Knowledge_state.t -> Knowledge_state.t

val sync_active_doc_tab_to_selection : Knowledge_state.t -> Knowledge_state.t

val sync_selection_to_doc_tab : allow_clear_filter:bool -> Knowledge_state.doc_tab_key -> Knowledge_state.t -> Knowledge_state.t
