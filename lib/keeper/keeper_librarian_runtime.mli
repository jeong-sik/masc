(** Runtime adapter for the tool-free working-context Librarian pass.

    Organizes pending sources into the Keeper's working context through the
    [librarian_exact] lane and [Keeper_librarian_context_review], without
    reading or mutating current Memory OS snapshots. *)

val working_context_messages
  :  Keeper_librarian.input
  -> (Llm_provider.Types.message list, string) result

type extraction_error

val extraction_error_to_string : extraction_error -> string

type served_slot = Keeper_librarian_walk.served_slot =
  | Api_slot of string
  | Cli_slot of string

val served_slot_id : served_slot -> string

type failure_kind =
  | Prompt_render_failure
  | Execution_clock_unavailable
  | Exact_setup_failure
  | Exact_execution_failure
  | Domain_output_invalid
  | Runtime_context_unavailable
  | Lane_cancelled
  | Unhandled_exception

val run_best_effort
  :  ?on_cli_input_limit:(Keeper_lane_cli_oneshot.input_capacity -> unit)
  -> ?on_context_committed:(Keeper_librarian_context.version -> unit)
       (** The working-context version this pass wrote, observed as soon as
           the writer returns, including when the index failed. Must only update caller-owned in-memory state,
           without I/O, yielding or raising. *)
  -> ?cli_runner:Keeper_lane_cli_oneshot.runner
       (** Injectable effect edge for the lane's CLI slots, walked in the
           lane's one slot list; [None] spawns the real official client. *)
  -> base_path:string
  -> keepers_dir:string
  -> keeper_id:string
  -> Keeper_librarian.input
  -> unit
(** Execute one working-context organization pass for pending sources: one
    walk over the [librarian_exact] lane's slots, HTTP and CLI alike, in the
    order the lane gives them. An HTTP slot the request cannot be written for
    is left out before the walk. The run record names the slot that
    answered, else the slot the walk stopped at, else the last slot it
    visited. A pending successor can retire this pass if both queues
    confirm that all captured inputs left. This also covers the review
    wait and the checks under the write and publication locks. The run
    retains prior visits, usage and review evidence. After the write
    starts, publication finishes without another withdrawal decision. *)

module For_testing : sig
  val cause_input_refusals
    :  Agent_core.Exact_output.execution_error_cause
    -> Keeper_exact_input_refusal.t list

  type classified_error

  val classified_error_detail : classified_error -> string
  val classified_error_kind : classified_error -> failure_kind

  val classified_error_evidence : classified_error -> Keeper_exact_walk_failure.t
  (** What the walk's receipt says about the input; empty for a pass that
      walked no slot. *)

  val classified_error_passed
    :  classified_error
    -> (Exact_lane_slots.t, Keeper_librarian_walk.slot_failure) Exact_lane_walk.passed list
  (** Every slot the walk passed, in order; empty for a pass that walked no
      slot. *)

  val classified_error_slot : classified_error -> string option
  (** The slot the pass's run record names ({!Keeper_librarian_walk.selected_slot}). *)

  val classified_error_dispatch
    :  classified_error
    -> Agent_core.Exact_output.generation_dispatch_fact
  (** Whether the pass asked any slot ({!Keeper_librarian_walk.generation_dispatch}). *)

  val execute_working_context_classified
    :  ?cli_runner:Keeper_lane_cli_oneshot.runner
    -> clock:_ Eio.Time.clock
    -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
    -> base_path:string
    -> keeper_id:string
    -> selected_input:Keeper_librarian.input
    -> messages:Llm_provider.Types.message list
    -> unit
    -> ((Keeper_librarian_context.pocket list * Yojson.Safe.t) * served_slot, classified_error)
       result
end
