open Keeper_meta_contract
module Bridge = Keeper_turn_bridge
module Hydrate = Keeper_canonical_hydrate
module Forecast = Keeper_next_request_forecast
module Store = Keeper_checkpoint_store

type recorded_system =
  { runtime_id : string
  ; text : string
  }

type admitted =
  | Cut_call of
      { history : Keeper_turn_history.t
      ; system : recorded_system
      }
  | Saved_checkpoint of Keeper_turn_history.installed

type system_source =
  | Recorded of recorded_system
  | Rendered_on of Keeper_turn_system.lane

type saved =
  | Loaded of Keeper_turn_history.t
  | Absent
  | Superseded

type t =
  { session : Keeper_types.session_context
  ; saved : saved
  ; unsaved : Agent_core.Types.message list
  ; system_source : system_source
  }

(* Why a tail does not give what the whole history gives. *)
type whole_history_required =
  | For_client_turns of Bridge.whole_history_required
  | For_stored_turns of Hydrate.whole_history_required
  | For_the_first_request of Forecast.whole_history_required

let whole_history_required_to_string = function
  | For_client_turns reason -> Bridge.whole_history_required_to_string reason
  | For_stored_turns reason -> Hydrate.whole_history_required_to_string reason
  | For_the_first_request reason -> Forecast.whole_history_required_to_string reason
;;

(* What a store gave, or [none] with a warning when it cannot be read. *)
let given_or none ~keeper_name ~what ~to_string = function
  | Ok given -> given
  | Error error ->
    Log.Keeper.warn ~keeper_name "%s skipped: %s" what (to_string error);
    none
;;

let bridged_or none ~keeper_name =
  given_or none ~keeper_name ~what:"uncheckpointed official-client turn bridge"
    ~to_string:Bridge.bridge_load_error_to_string
;;

let hydrated_or none ~keeper_name =
  given_or none ~keeper_name ~what:"canonical turn store hydration"
    ~to_string:Keeper_canonical_turn_store.store_error_to_string
;;

let keepers_dir (config : Workspace.config) =
  Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.base_path
;;

let unsaved_after_whole ~(config : Workspace.config) ~keeper_name ~trace_id ~session_dir saved =
  let client_turns =
    Bridge.uncheckpointed_official_turns ~base_path:config.base_path ~keeper_name ~trace_id
      ~session_dir ~existing_messages:saved
    |> bridged_or [] ~keeper_name
  in
  let stored_turns =
    Hydrate.missing_turns ~keepers_dir:(keepers_dir config) ~keeper_id:keeper_name
      ~existing_messages:(saved @ client_turns)
    |> hydrated_or [] ~keeper_name
  in
  client_turns @ stored_turns
;;

let unsaved_after_tail ~(config : Workspace.config) ~keeper_name ~trace_id ~session_dir
      (tail : Store.tail) =
  let open Result.Syntax in
  let saved = tail.checkpoint.messages in
  let first_message = tail.base.base_messages in
  let* client_turns =
    match
      Bridge.uncheckpointed_official_turns_after ~base_path:config.base_path ~keeper_name ~trace_id
        ~session_dir ~first_message
        ~head_closed_messages:(Agent_core.Checkpoint_objects.proof_closed_message_count tail.proof)
        ~tail_messages:saved
      |> bridged_or (Bridge.Bridged []) ~keeper_name
    with
    | Bridge.Bridged turns -> Ok turns
    | Bridge.Whole_history_required reason -> Error (For_client_turns reason)
  in
  let+ stored_turns =
    match
      Hydrate.missing_turns_after ~keepers_dir:(keepers_dir config) ~keeper_id:keeper_name
        ~first_message ~tail_messages:(saved @ client_turns)
      |> hydrated_or (Hydrate.Hydrated []) ~keeper_name
    with
    | Hydrate.Hydrated turns -> Ok turns
    | Hydrate.Whole_history_required reason -> Error (For_stored_turns reason)
  in
  client_turns @ stored_turns
;;

let composes_from_the_history runtime_id =
  match Keeper_carried_front.composer_of_runtime (Runtime.get_runtime_by_id runtime_id) with
  | Keeper_carried_front.Composes_from_the_history -> Some runtime_id
  | Keeper_carried_front.Hands_over_its_own_list | Keeper_carried_front.Not_materialized -> None
;;

(* The Agent Core runtime that composes the turn's first request from the
   history: the head of the walk a fresh turn takes, as the turn driver orders
   it. [None] when an official client hands over its own list or the catalog
   does not hold the head. *)
let first_composer ~keeper_name ~runtime_id ~model_choice =
  (* NDT-OK: one wall-clock read at the boundary, compared with stored expiries. *)
  let now = Unix.gettimeofday () in
  let walk =
    Keeper_walk_owner.Fresh_walk_by
      (Runtime_candidate_backpressure.keeper_recorder ~keeper_name)
  in
  (* A deferred turn passes the head its hint resumes, and its walk starts on
     that head; only the walk of the assignment itself goes on into the spare
     lane, so only that walk may put a spare candidate first. *)
  let spill =
    match runtime_route_of_keeper_name keeper_name with
    | Some route when String.equal runtime_id route -> Runtime.spill_of_keeper ~keeper_name
    | Some _ | None -> Runtime.Own_assignment_only
  in
  let open Option.Syntax in
  let* head = Keeper_walk_order.first_request_head ~now ~walk ~spill ~model_choice runtime_id in
  composes_from_the_history head
;;

(* Where the first request's range opens against the last request on
   [runtime_id]. *)
let agent_core_lane ~runtime_id (reads : Forecast.range_reads)
      ({ start_atom; ledger_front; carried = (_ : Forecast.carried Lazy.t) } :
        Forecast.first_request) =
  Keeper_turn_system.Agent_core
    { runtime_id
    ; front =
        Keeper_turn_system.front ~digest_at:reads.digest_at ~first_atom:start_atom
          ~previous:ledger_front
    }
;;

(* The lane the first request goes on. Its range is the one the driver
   composes over [messages], the history before the turn's input is appended,
   read the way the forecast reads it. *)
let lane_on_whole ~config ~keeper_name ~trace_id ~composer messages =
  match composer with
  | None -> Keeper_turn_system.Without_basis
  | Some runtime_id ->
    let reads = Forecast.read_range ~config ~keeper_name ~trace_id ~first_message:0 messages in
    agent_core_lane ~runtime_id reads
      (Forecast.first_request ~keeper_name ~trace_id ~runtime_id reads)
;;

let lane_on_tail ~config ~keeper_name ~trace_id ~composer ~first_message messages =
  match composer with
  | None -> Ok Keeper_turn_system.Without_basis
  | Some runtime_id ->
    let reads = Forecast.read_range ~config ~keeper_name ~trace_id ~first_message messages in
    (match Forecast.first_request_after ~keeper_name ~trace_id ~runtime_id reads with
     | Forecast.First_request request -> Ok (agent_core_lane ~runtime_id reads request)
     | Forecast.Whole_history_required reason -> Error (For_the_first_request reason))
;;

let read ~config ~(meta : keeper_meta) ~base_dir ~runtime_id ~model_choice =
  let keeper_name = meta.name in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let composer = first_composer ~keeper_name ~runtime_id ~model_choice in
  let on_whole (session : Keeper_types.session_context) saved messages =
    let unsaved =
      unsaved_after_whole ~config ~keeper_name ~trace_id ~session_dir:session.session_dir messages
    in
    let lane = lane_on_whole ~config ~keeper_name ~trace_id ~composer (messages @ unsaved) in
    { session; saved; unsaved; system_source = Rendered_on lane }
  in
  let on_tail (session : Keeper_types.session_context) saved (tail : Store.tail) =
    let open Result.Syntax in
    let* unsaved =
      unsaved_after_tail ~config ~keeper_name ~trace_id ~session_dir:session.session_dir tail
    in
    let+ lane =
      lane_on_tail ~config ~keeper_name ~trace_id ~composer ~first_message:tail.base.base_messages
        (tail.checkpoint.messages @ unsaved)
    in
    { session; saved; unsaved; system_source = Rendered_on lane }
  in
  let reach = Keeper_history_reach.read ~config ~keeper_name ~trace_id in
  (* A tail that starts too late for the grids is read from further back, once.
     A tail that does not tell gives way to the whole history: from message 0
     the load gives no tail ({!Keeper_turn_history.load}). *)
  let rec read_from from =
    let open Result.Syntax in
    let session, load =
      Keeper_context_runtime.load_context_from_checkpoint_classified ~keeper_name ~trace_id
        ~base_dir ~from
    in
    let* saved =
      match load with
      | Keeper_context_runtime.Checkpoint_loaded history ->
        let+ history =
          Keeper_transcript_tail_recovery.recover_before_turn ~base_path:config.base_path
            ~keeper_name ~session_dir:session.session_dir ~trace_id:meta.runtime.trace_id history
        in
        Loaded history
      | Keeper_context_runtime.Checkpoint_absent -> Ok Absent
      | Keeper_context_runtime.Checkpoint_unread (Store.Superseded_version _) -> Ok Superseded
      | Keeper_context_runtime.Checkpoint_unread
          (( Store.Not_found | Store.Store_error _ | Store.Parse_error _ | Store.Newer_version _
           | Store.Io_error _ | Store.Read_failed _ | Store.Agent_core_error _
           | Store.Objects_invalid _ ) as error) ->
        Error error
    in
    match saved with
    | Absent | Superseded -> Ok (on_whole session saved [])
    | Loaded (Keeper_turn_history.Full checkpoint) -> Ok (on_whole session saved checkpoint.messages)
    | Loaded (Keeper_turn_history.Tail tail) ->
      (match
         Keeper_history_reach.further_back reach ~first_message:tail.base.base_messages
           tail.checkpoint.messages
       with
       | Some earlier -> read_from earlier
       | None ->
         (match on_tail session saved tail with
          | Ok start -> Ok start
          | Error reason ->
            Log.Keeper.info ~keeper_name "the turn reads its whole history: %s"
              (whole_history_required_to_string reason);
            read_from 0))
  in
  (match reach with
   | Keeper_history_reach.Whole_history _ ->
     Log.Keeper.info ~keeper_name "the turn reads its %s" (Keeper_history_reach.to_string reach)
   | Keeper_history_reach.Back_to _ -> ());
  read_from (Keeper_history_reach.from reach)
;;

type cut_call_tail =
  | Stands
  | Starts_too_late of { from : int }
  | Needs_whole_history of string

(* The canonical holds the messages before a tail for every save of it, so
   the tail's base has to be a closed turn's end there too. The canonical can
   have moved on since the call was cut. *)
let canonical_holds_base ~keeper_name ~trace_id ~session_dir (tail : Store.tail) =
  match
    Store.load_agent_core_tail_for_save ~keeper_name ~session_dir ~session_id:trace_id
      ~from:tail.base.base_messages
  with
  | Error error ->
    Error ("the canonical was not read: " ^ Store.checkpoint_load_error_to_string error)
  | Ok canonical
    when canonical.base.base_messages = tail.base.base_messages
         && String.equal
              (canonical.base.base_chain :> string)
              (tail.base.base_chain :> string) -> Ok ()
  | Ok _ -> Error "the canonical has no closed turn that ends where the cut call's history starts"
;;

let judge_cut_call_tail ~config ~keeper_name ~trace_id ~session_dir ~reach ~runtime_id
      (tail : Store.tail) =
  let first_message = tail.base.base_messages in
  let messages = tail.checkpoint.messages in
  match Keeper_history_reach.further_back reach ~first_message messages with
  | Some from -> Starts_too_late { from }
  | None ->
    let composer = composes_from_the_history runtime_id in
    (match lane_on_tail ~config ~keeper_name ~trace_id ~composer ~first_message messages with
     | Error reason -> Needs_whole_history (whole_history_required_to_string reason)
     | Ok (_ : Keeper_turn_system.lane) ->
       (match canonical_holds_base ~keeper_name ~trace_id ~session_dir tail with
        | Ok () -> Stands
        | Error reason -> Needs_whole_history reason))
;;

(* The history a continuation stored, or more of it when the end it was read
   from does not give what the whole history gives. It was read back before the
   turn's runtime was known, so the first request's lane is judged here, as
   {!read} judges it. Each reading starts earlier than the one before, and the
   one from message 0 is whole. *)
let on_installed ~config ~keeper_name ~trace_id ~composer ~session_dir installed =
  let open Result.Syntax in
  let reach = lazy (Keeper_history_reach.read ~config ~keeper_name ~trace_id) in
  let rec place installed =
    match installed with
    | Keeper_turn_history.Installed_whole checkpoint ->
      Ok
        ( Keeper_turn_history.Full checkpoint
        , lane_on_whole ~config ~keeper_name ~trace_id ~composer checkpoint.messages )
    | Keeper_turn_history.Installed_end { tail; reference } ->
      let read_back from =
        let* installed =
          Keeper_turn_history.reread_installed ~session_dir ~reference ~from
          |> Result.map_error (fun error ->
            Store.Store_error
              ("the history this request goes on from was not read back: "
               ^ Keeper_turn_history.reread_error_to_string error))
        in
        place installed
      in
      let read_whole reason =
        Log.Keeper.info ~keeper_name "the request goes on from its whole history: %s" reason;
        read_back 0
      in
      let first_message = tail.base.base_messages in
      let messages = tail.checkpoint.messages in
      let reach = Lazy.force reach in
      (match reach with
       (* The places were known when the end was read and are not now, so
          nothing says that it starts early enough. *)
       | Keeper_history_reach.Whole_history _ -> read_whole (Keeper_history_reach.to_string reach)
       | Keeper_history_reach.Back_to _ ->
         (match Keeper_history_reach.further_back reach ~first_message messages with
          | Some earlier -> read_back earlier
          | None ->
            (match
               lane_on_tail ~config ~keeper_name ~trace_id ~composer ~first_message messages
             with
             | Ok lane -> Ok (Keeper_turn_history.Tail tail, lane)
             | Error reason -> read_whole (whole_history_required_to_string reason))))
  in
  place installed
;;

let of_admitted ~config ~(meta : keeper_meta) ~base_dir ~runtime_id ~model_choice admitted =
  let open Result.Syntax in
  let keeper_name = meta.name in
  let trace_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
  let session = Keeper_context_runtime.create_session ~session_id:trace_id ~base_dir in
  let+ history, system_source =
    match admitted with
    | Cut_call { history; system } -> Ok (history, Recorded system)
    | Saved_checkpoint installed ->
      let composer = first_composer ~keeper_name ~runtime_id ~model_choice in
      on_installed ~config ~keeper_name ~trace_id ~composer ~session_dir:session.session_dir
        installed
      |> Result.map (fun (history, lane) -> history, Rendered_on lane)
  in
  { session; saved = Loaded history; unsaved = []; system_source }
;;
