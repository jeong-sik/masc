(** Where one request starts in the Keeper's history.

    The ledger of the last response, a front a size refusal moved, the
    turn records and the Librarian's read point each name a place. This reads
    them once per request; {!Keeper_carried_range} chooses among them. *)

type t =
  { openings : Runtime_model_input_tail_window.openings
  ; front : Keeper_carried_front.seed option
        (** The place without a Librarian point. *)
  ; accepted : Keeper_carried_front.seed option
        (** With a Librarian point: a later place the provider accepted. *)
  ; opens_turn : bool
        (** This is the turn's first request. A turn taken up again without a
            rollover sends its context a second time and opens nothing. *)
  ; finished_turn : Keeper_model_input_ledger.finished_turn
  ; input_limit : Llm_provider.Input_budget.t option
        (** The binding that answers now: its context window less the output it
            reserves. *)
  ; past_max_context : Keeper_carried_range.past_max_context option
        (** Asked of a turn's first request only. A turn that grows past the
            limit later closes at a tool boundary instead
            ({!Keeper_turn_input_limit.closing_at_input_limit}). *)
  ; held_window : Keeper_carried_range.held_window option
  }

type reader
(** What the requests of one attempt read their range with. *)

val reader :
  Keeper_attempt_context.try_provider_ctx ->
  state:Keeper_attempt_state.attempt_state ->
  provider_config:Llm_provider.Provider_config.t ->
  finished_turn_results:Keeper_carried_range.finished_turn_results ->
  markers_base_path:string ->
  reader

val read : reader -> Agent_core.Types.message list -> t
(** Drops a working ledger the history no longer holds, and notes the opening
    request for the rollover watch. *)

val warn_unread_records : reader -> unit
(** Says which turn records could not be read, when they were read at all. *)
