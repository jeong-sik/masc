open Result.Syntax
module Host = Keeper_official_client_host
module Start_list = Keeper_acp_start_list

type turn =
  { keeper_name : string
  ; keepers_dir : string
  ; base_path : string
  ; runtime_id : string
  ; driver : Runtime_acp_driver.driver
  ; input_source : Keeper_request_source.t
  ; input_limit : Llm_provider.Input_budget.t
  ; initial_messages : Agent_core.Types.message list
  ; prepared : Host.prepared_turn
  ; goal : string
  ; carrier : Keeper_client_tool_outbox.carrier
  ; history_front : Keeper_turn_history.front
  ; turn_start : Keeper_carried_front.turn_start
  ; carried_front_seed : Keeper_carried_front.seed_reader option
  ; librarian_front : Keeper_turn_continuity.continuity option
  ; argument_source : Host.argument_source option
  ; capacity_bytes : int
  ; unbounded_capacity_bytes : int
  ; project_source : Keeper_history_projection.t
  ; on_window : (Runtime_model_input_tail_window.window_observation -> unit) option
  ; on_front :
      (Host.carried_start_front
       -> transmitted_bytes:int
       -> sends_from:Keeper_request_start.start
       -> unit)
        option
  }

(* Only history enters the range projection. Each cut reserves the results in
   the form that the same run will append afterwards. *)
let reserved_bytes { prepared; goal; carrier; _ } =
  String.length prepared.system_prompt
  + String.length goal
  + Option.fold ~none:0 ~some:Host.measure_message_bytes
      (Keeper_client_tool_outbox.carrier_message carrier)
;;

(* What a range is chosen by on the list it is cut from. *)
type places =
  { argument_projection : Host.argument_projection option
  ; first_message : int
  ; carried_front_seed : Keeper_carried_front.seed_reader option
  ; librarian_front : Keeper_turn_continuity.continuity option
  ; turn_start : Keeper_carried_front.turn_start
  ; on_window : (Runtime_model_input_tail_window.window_observation -> unit) option
  ; openings : Runtime_model_input_tail_window.openings option
        (** Of the turn's list. A handoff list has no place in the history. *)
  }

let places_in_turn (turn : turn) messages =
  let first_message = Keeper_turn_history.front_first_message turn.history_front in
  (* The same list the host composes from, so atom positions agree. *)
  let openings = Runtime_model_input_tail_window.openings_from ~first_message messages in
  { argument_projection =
      Option.bind turn.argument_source (fun source ->
        Host.argument_projection source ~tools:turn.prepared.tools ~history_prefix:[])
  ; first_message
  ; carried_front_seed =
      (match Keeper_request_source.trace_id turn.input_source with
       | None -> turn.carried_front_seed
       | Some session_id ->
         Keeper_acp_start_ledger.seed_past_max_context
           ~keeper_name:turn.keeper_name
           ~runtime_id:turn.runtime_id
           ~session_id
           ~input_limit:turn.input_limit
           ~librarian_front:turn.librarian_front
           ~turn_start:turn.turn_start
           ~openings
           turn.carried_front_seed)
  ; librarian_front = turn.librarian_front
  ; turn_start = turn.turn_start
  ; on_window = turn.on_window
  ; openings = Some openings
  }
;;

(* The recorded fronts and the size ledger hold places in the history. The
   handoff list has none, so neither is read or written for it. Its turns hold
   their tool calls as text, so it has no call or result that could go as an
   address. *)
let places_in_handoff (turn : turn) handoff =
  { argument_projection = None
  ; first_message = 0
  ; carried_front_seed = None
  ; librarian_front =
      Option.map (Start_list.read_end ~history:turn.initial_messages handoff) turn.librarian_front
  ; turn_start = Start_list.turn_start
  ; on_window =
      Option.map
        (fun observe window -> observe (Start_list.window_observation window))
        turn.on_window
  ; openings = None
  }
;;

type source =
  { list : Start_list.t
  ; places : places
  }

let read_source (turn : turn) ~prefer_handoff =
  let list =
    Start_list.load
      ~keepers_dir:turn.keepers_dir
      ~keeper_id:turn.keeper_name
      ~prefer_handoff
      ~history_front:turn.history_front
      ~initial:turn.initial_messages
      turn.prepared.messages
  in
  let places =
    match list with
    | From_turn messages -> places_in_turn turn messages
    | From_handoff handoff -> places_in_handoff turn handoff
  in
  { list; places }
;;

type t =
  { source : source
  ; messages : Agent_core.Types.message list
  ; on_ledger : Keeper_acp_start_ledger.sent_start option
  }

let messages t = t.messages

(* [history_budget], when given, is the history the opening message may carry
   under the bytes its host keeps whole ([Keeper_acp_start_fit]). The window
   rule's capacity still bounds the range. The window reserve stays, so the
   range holds at most [history_budget] bytes under the measure the cut counts
   in. *)
let cut ?history_budget (turn : turn) ({ list; places } as source) =
  let reserved_bytes = reserved_bytes turn in
  let capacity_bytes =
    match history_budget with
    | None -> turn.capacity_bytes
    | Some budget -> Int.min turn.capacity_bytes (reserved_bytes + budget)
  in
  let on_ledger = ref None in
  let on_carried_front front ~transmitted_bytes ~place =
    let sends_from =
      match places.openings with
      | None -> Keeper_request_start.From_handoff_list
      | Some openings ->
        on_ledger := Some { Keeper_acp_start_ledger.openings; place };
        Keeper_request_start.From_message place
    in
    Option.iter (fun observe -> observe front ~transmitted_bytes ~sends_from) turn.on_front
  in
  let+ messages =
    Host.start_range_projection
      ~input_source:turn.input_source
      ?argument_projection:places.argument_projection
      ~capacity_bytes
      ~unbounded_capacity_bytes:turn.unbounded_capacity_bytes
      ~reserved_bytes
      ?on_model_input_window_observation:places.on_window
      ?carried_front_seed:places.carried_front_seed
      ?librarian_front:places.librarian_front
      ~on_carried_front
      ~turn_start:places.turn_start
      ~first_message:places.first_message
      ~base_path:turn.base_path
      ~keeper_name:turn.keeper_name
      ~runtime_id:turn.runtime_id
      ~finish:turn.project_source
      (Start_list.messages list)
  in
  { source; messages; on_ledger = !on_ledger }
;;

let choose turn ~prefer_handoff = cut turn (read_source turn ~prefer_handoff)

type opening =
  { message : Keeper_acp_prompt.start
  ; on_ledger : Keeper_acp_start_ledger.sent_start option
  }

let open_with (turn : turn) ~reduce_previous ~use_meta_append (chosen : t) =
  (* The fit sends the last range it asked for, or [chosen] when it asked for
     none. *)
  let sent = ref chosen in
  let project_within ~history_budget =
    match cut ~history_budget turn chosen.source with
    | Ok shorter ->
      sent := shorter;
      Ok shorter.messages
    | Error error
      when reserved_bytes turn + history_budget < turn.capacity_bytes
           && Keeper_context_overflow.is_size_refusal error ->
      Error Keeper_acp_start_fit.Budget_refused
    | Error error -> Error (Keeper_acp_start_fit.Compose_failed error)
  in
  let+ message =
    Keeper_acp_prompt.start
      ~reduce_previous
      ~keeper_name:turn.keeper_name
      ~driver:turn.driver
      ~carrier:turn.carrier
      ~use_meta_append
      ~started_at:(Time_compat.now ())
      ~goal:turn.goal
      ~project_within
      { turn.prepared with messages = chosen.messages }
  in
  { message; on_ledger = !sent.on_ledger }
;;
