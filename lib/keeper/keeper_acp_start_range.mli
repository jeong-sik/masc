(** The history a fresh ACP session starts from: the list it is taken from,
    where its range opens on that list, and the range that leaves room for the
    rest of the opening message.

    [choose] cuts the range to the window. [open_with] composes the opening
    message with it, and takes a shorter one when the host would not keep that
    message whole. *)

type turn =
  { keeper_name : string
  ; keepers_dir : string
  ; base_path : string
  ; runtime_id : string
  ; driver : Runtime_acp_driver.driver
  ; input_source : Keeper_request_source.t
  ; input_limit : Llm_provider.Input_budget.t
  ; initial_messages : Agent_core.Types.message list
        (** The turn's list before its hooks ran. *)
  ; prepared : Keeper_official_client_host.prepared_turn
        (** Its messages are that list after they ran. *)
  ; goal : string
  ; carrier : Keeper_client_tool_outbox.carrier
        (** The results that go in the opening message after the range. *)
  ; history_front : Keeper_turn_history.front
  ; turn_start : Keeper_carried_front.turn_start
  ; carried_front_seed : Keeper_carried_front.seed_reader option
  ; librarian_front : Keeper_turn_continuity.continuity option
  ; argument_source : Keeper_official_client_host.argument_source option
  ; capacity_bytes : int
  ; unbounded_capacity_bytes : int
  ; project_source : Keeper_history_projection.t
        (** The last step of a range, after its cut. *)
  ; on_window : (Runtime_model_input_tail_window.window_observation -> unit) option
  ; on_front :
      (Keeper_official_client_host.carried_start_front
       -> transmitted_bytes:int
       -> sends_from:Keeper_request_start.start
       -> unit)
        option
  }

type t =
  { messages : Agent_core.Types.message list
  ; prefer_handoff : bool
  ; on_ledger : Keeper_acp_start_ledger.sent_start option
        (** What the ledger needs to keep the agent's count for this range.
            [None] for a range of the handoff list, which has no place in the
            history, and for a sessionless input. *)
  }

val choose : turn -> prefer_handoff:bool -> (t, Agent_core.Error.t) result
(** [prefer_handoff] is that of {!Keeper_acp_start_list.load}. *)

type opening =
  { message : Keeper_acp_prompt.start
  ; on_ledger : Keeper_acp_start_ledger.sent_start option
        (** Of the range that [message] carries. *)
  }

val open_with
  :  turn
  -> reduce_previous:(unit -> bool)
  -> use_meta_append:bool
  -> t
  -> (opening, Agent_core.Error.t Keeper_acp_start_fit.failure) result
(** A shorter range is taken from the same list. [reduce_previous] and
    [use_meta_append] are those of {!Keeper_acp_prompt.start}. *)
