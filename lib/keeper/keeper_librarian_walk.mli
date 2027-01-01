(** One walk of the working-context Librarian pass over the [librarian_exact]
    lane's slots, HTTP and CLI alike, in the order the lane gives them
    (RFC exact-lane-walks-one-slot-list). *)

val lane_id : string

type slot_refusal =
  { slot_id : string
  ; cause : Agent_core.Exact_output.admission_error
  }

(** Why {!resolve} gave no lane. *)
type resolve_error =
  | Exact_registry_unavailable of Runtime_exact_output_registry.publication_error
  | Exact_lane_unavailable of Runtime_exact_output_registry.lane_resolution_error

type setup_error =
  | Lane_unresolved of resolve_error
      (** The registry or the lane could not be resolved, so no slot was
          walked. *)
  | Exact_request_projection_failed of slot_refusal list
      (** Every HTTP slot refused the request's projection and the lane has
          no CLI slot, so no slot was called. *)

type served_slot =
  | Api_slot of string
      (** An API slot, named by its exact-output flow candidate id. *)
  | Cli_slot of string
      (** A CLI slot, named by its lane runtime id -- the id a CLI's
          {!Keeper_lane_cli_oneshot.input_capacity} carries. *)

val served_slot_id : served_slot -> string

type withdrawal = Sources_departed
(** A newer pass is queued and none of this capture's inputs remain. *)

type slot_failure = (Keeper_librarian.parse_error, withdrawal) Exact_lane_slots.failure

type unanswered
(** A walk no slot answered: the slots left out before it, how it ended with
    the slots it passed in order, and its receipt. *)

type error =
  | Setup_failed of setup_error
  | Unanswered of unanswered

val error_to_string : error -> string
(** Every slot the walk left out, passed or stopped at, in the walk's order,
    after whether the walk asked any slot ({!generation_dispatch}). *)

val passed : error -> (Exact_lane_slots.t, slot_failure) Exact_lane_walk.passed list
(** Every slot the walk passed, in the order it passed them; empty when no
    slot was walked. *)

val answer_rejected : unanswered -> bool
(** [true] for a walk that ran to its end in which some slot answered and
    the lane rejected the answer, whatever else failed beside it. [false]
    for a walk that stopped on masc's own failure. *)

val withdrawn : error -> bool
(** The lane yielded to the next pass before asking another model. *)

val evidence : error -> Keeper_exact_walk_failure.t
(** What the walk's receipt says about the input
    ({!Keeper_exact_walk_receipt.failure_evidence}); empty when no slot was
    walked. *)

val selected_slot : error -> string option
(** The slot a failed run names (RFC exact-lane-walks-one-slot-list 3.7):
    the last slot the walk asked, of either kind
    ({!Keeper_exact_walk_receipt.last_dispatched_slot}). A slot passed as
    held, full or unfit, or one that failed before its request or client
    started, is not named. [None] when the walk asked none. *)

val generation_dispatch : error -> Agent_core.Exact_output.generation_dispatch_fact
(** Whether the walk asked any slot, HTTP or CLI
    ({!Keeper_exact_walk_receipt.generation_dispatch});
    [No_generation_dispatch] when no slot was walked. *)

val resolve : unit -> (Runtime_exact_output_registry.resolved_lane, resolve_error) result
(** The lane as the published registry resolves it now. *)

val execute
  :  resolved:Runtime_exact_output_registry.resolved_lane
  -> requirement:Agent_core.Exact_output.output_requirement
  -> validate:(Yojson.Safe.t -> ('accepted, Keeper_librarian.parse_error) result)
  -> ?cli_runner:Keeper_lane_cli_oneshot.runner
  -> ?replacement:Keeper_memory_lane.replacement
  -> clock:_ Eio.Time.clock
  -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t
  -> base_path:string
  -> keeper_id:string
  -> messages:Llm_provider.Types.message list
  -> ?usage_observer:(Agent_core.Types.api_usage option -> unit)
  -> unit
  -> (('accepted * Yojson.Safe.t) * served_slot, error) result
(** Walk [resolved] once with {!Exact_lane_slots.walk}. When [replacement]
    is present, wait for it beside a busy seat and recheck before HTTP
    measurement, generation or a CLI call. An HTTP slot whose
    target the request cannot be written for is left out first, so it
    competes for no seat; with no slot left, nothing is called and the
    result is [Exact_request_projection_failed]. A CLI slot is asked the one
    text message of [messages]; for any other [messages] the CLI slots are
    passed as unfit. The first answer [validate] accepts is returned with
    its JSON value and its slot; [usage_observer] sees an HTTP answer's
    usage. *)
