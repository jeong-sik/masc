(** On-demand HTTP GET planner for the active workspace, sub-tab, dive, or
    overlay.

    Skips already-fresh [Observed.Value] slices unless [force = true], ensuring
    zero idle polling. *)

val asks_read : Model.t -> Cmd.get_request
val tool_approvals_read : Model.t -> Cmd.get_request

val fetches_for_current_view : ?force:bool -> Model.t -> Cmd.t list

val board_reads_for_new_filter : before:Model.t -> Model.t -> Cmd.t list
(** The feed for the Board's filter, when it is another one than [before] and
    the current view draws the Board. A feed still out for the old filter is
    dropped when it arrives. *)

val tools_roster_reads : before:Model.t -> Model.t -> Cmd.t list
(** Read the newly selected Keeper after the roster arrives or changes. *)

val fetches_for_whole_screen : Model.t -> Cmd.t list
(** Every read the screen shows, fresh or not: the current view's, and the
    four the rail's attention count is built from, which every screen draws. *)

val fetches_after_lost_notices : Model.t -> Cmd.t list
(** {!fetches_for_whole_screen}, and what every screen waits for or draws from
    elsewhere: the shell, the Keepers, the sandboxes and how each message still
    on its way stands. *)

val keeper_costs_window_minutes : int
(** The window every [Get_keeper_costs] asks for, so one response serves each
    view that draws the costs. *)

val read_memory_transcript : Model.t -> Model.t * Cmd.t list
val refresh_memory_reading : keeper:string -> previous:Model.t -> Model.t -> Model.t * Cmd.t list

val open_personal_memory :
  keeper:string -> Model.t -> Model.t * Cmd.t list
(** Open the personal-Memory view of [keeper] and ask for its rows, closing an
    open Memory diagram. A session that may not read them gets the view with the
    reason and no request. *)

val reread_personal_memory : Model.t -> Model.t * Cmd.t list
(** Drop the open view's rows and ask again. Nothing happens without a view. *)

val wiki_search_read : string -> Cmd.get_request

val verification_requests_read : Work_store.t -> Cmd.get_request
val verification_rocq_read : Work_store.t -> Cmd.get_request

val sandbox_selection_changed : before:Model.t -> Model.t -> bool
val sandbox_detail_fetch : ?keeper:string -> Model.t -> Cmd.t list
(** The named read due for the Sandbox view, or a missing roster if Infra
    has no fleet route. Supplying [keeper] limits the read to that Keeper. *)

val tool_metrics_changed : Model.t -> Model.t * Cmd.t list
(** Invalidate measurements on the observation notice. Only the visible
    consumer re-reads them. A live series stream carries its own updates. *)

val internal_agent_run_fetches : Model.t -> Cmd.t list
(** The run-registry reads the screen shows and does not hold fresh: on the
    Runtime tab of internal job runs, the run list. An open
    run also needs its detail. The run-registry push marks the named slots
    stale and then asks for these, so a slot it left fresh is not read. *)

val patchbay_runs_fetches : Model.t -> Cmd.t list
(** Patchbay group check-run read when [Runtime_job_runs] is visible and the
    slot needs a read (for example after a [patchbay] SSE dataset notice). *)

val keeper_files_fetches : ?force:bool -> Model.t -> Cmd.t list
(** Checkout discovery and opened-folder changed-file reads when
    [Nav.Keeper_files] is visible for the selected Keeper. *)

val overlay_fetches : Model.t -> Cmd.t list
(** The open overlay's GETs that are not held fresh. An overlay opens over any
    workspace or dive, so a reply that leaves its slots stale asks for these
    wherever the overlay is. *)

val provider_accounts_fetch : Model.t -> Cmd.t list
(** The read of the person's provider account list when its slot is not held
    fresh, for a session that may read it and that the server has not
    refused. A notice that moves the list marks the slot stale and asks for
    this where the list is drawn. *)

val personal_keepers_fetch : Model.t -> Cmd.t list
(** The same for the list of the Keepers the person made. *)

val candle_account_fetches : Model.t -> Cmd.t list
(** Refresh the visible Keeper wardrobe and its Candle ledger. *)

val shop_receipt_fetches : Model.t -> Cmd.t list
(** Refresh the first page of a visible receipt book on a projection change. *)

val confirming_message_fetches : Model.t -> Cmd.t list
(** Asks how each message stands whose stream ended before it said so. *)

val chat_status_fetches : keeper:string -> Model.t -> Cmd.t list
(** Detached nonterminal requests are reconciled by their own operation ids. *)

val cut_reply_fetches : keeper:string -> Model.t -> Cmd.t list
(** The journal pages [keeper]'s cut replies wait for, when that keeper's Chat
    transcript is on screen. The Chat tab's fetch list can only name the
    failure rows once the history has landed, so the history reply asks for
    these. *)

val hydrate_chat_tool_results :
  ?allow_next_page:bool ->
  ?keeper:string ->
  Model.t ->
  Model.t * Cmd.t list
(** Dispatch bounded on-demand [Get_keeper_tool_result] requests (up to the 6
    most recent visible uncached [execution_id]s) when the active keeper's
    Chat transcript is on screen and tools are expanded ([Tools_results] or
    [Tools_full]). Marks dispatched IDs in-flight in [Keeper_context_store] to
    prevent duplicate requests. *)

val level_logs_fetches : Model.t -> Cmd.t list
(** The read of the lines a level filter of the log is for. None without a filter. *)

val artifact_detail_req :
  Masc_tui_protocol.Wire_artifacts.artifact_entry -> Model.t -> Cmd.get_request
(** The read of a published artifact's text, on the revision
    {!Knowledge_documents_store.artifact_revision_to_read} gives. *)

val selected_wiki_page_fetch : Model.t -> Cmd.t list
(** The selected Wiki page's GET when the Wiki tab is on screen and the page
    body is not held fresh, and the artifact list's GET when that page names
    an artifact by its title and the list is not held fresh. The Wiki tab's fetch list can
    only name a page once the index has landed, so the index reply asks for
    this; the selected page's reply asks for it to read the artifact list. *)

val bootstrap_fetches : Model.t -> Cmd.t list
(** Initial/recovery fetch batch emitted after a healthy [/health] handshake,
    {!confirming_message_fetches} included. *)

val keeper_lifecycle_refresh_fetches : ?refresh_context:bool -> name:string -> Model.t -> Cmd.t list
(** Immediate post-mutation refresh after a Keeper lifecycle reply (success,
    HTTP 202 partial resume, or non-mismatch failure/error): always refreshes
    [Get_keepers_roster], plus the active Keeper tab when currently viewing
    [name] on [4 Keepers]. [refresh_context] also reconciles the shell,
    turns and selected Keeper context after a runtime change. *)

