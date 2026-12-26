module Observation = Keeper_world_observation

(* A request keeps the Keeper that sent it, and not from which turn. *)
let of_keeper ~keeper_name sender =
  match Keeper_identity.Keeper_id.of_string keeper_name with
  | Some self when Keeper_identity.Keeper_id.equal self sender -> [ None ]
  | Some (_ : Keeper_identity.Keeper_id.t) | None -> []
;;

let of_speaker ~keeper_name : Keeper_input_speaker.t -> Ids.Turn_ref.t option list = function
  | Keeper_input_speaker.Person (Keeper_input_speaker.Keeper sender) ->
    of_keeper ~keeper_name sender
  | Keeper_input_speaker.Person
      ( Keeper_input_speaker.Owner | Keeper_input_speaker.Owner_account _
      | Keeper_input_speaker.External _ | Keeper_input_speaker.Guest _
      | Keeper_input_speaker.Agent_session _ )
  | Keeper_input_speaker.Host_prompt _ ->
    []
;;

let of_owed_lines ~keeper_name lines =
  List.concat_map
    (fun (line : Keeper_world_observation_message_scope.pending_message) ->
      Option.fold ~none:[] ~some:(of_keeper ~keeper_name) line.sent_by)
    lines
;;

let of_schedule ~keeper_name (request : Schedule_domain.schedule_request) =
  match request.written_in with
  | Some { keeper_name = writer; turn_ref } ->
    if String.equal writer keeper_name then [ turn_ref ] else []
  | None ->
    (match request.requested_by.kind with
     | Schedule_domain.Automated_actor ->
       if String.equal request.requested_by.id keeper_name then [ None ] else []
     | Schedule_domain.Human_operator | Schedule_domain.System -> [])
;;

(* An edit gives the row a new instance id, so a row of the same instance
   still holds the message its wake was made of. *)
let of_instance ~keeper_name ~schedule_id ~schedule_instance_id (ledger : Schedule_store.state) =
  match Schedule_store.find_schedule ledger ~schedule_id with
  | Some request when String.equal request.schedule_instance_id schedule_instance_id ->
    of_schedule ~keeper_name request
  | Some (_ : Schedule_domain.schedule_request) | None -> [ None ]
;;

(* A patchbay row is named after its event, and the event of a schedule's tick
   after the occurrence, which the ledger keeps a wake of. *)
let tick_post_id (wake : Schedule_domain.wake_record) =
  let occurrence =
    Schedule_occurrence_id.make
      ~schedule_instance_id:wake.schedule_instance_id
      ~schedule_id:wake.schedule_id
      ~due_at:wake.due_at
      ~payload_digest:wake.payload_digest
  in
  let event_id =
    Patchbay_producer.schedule_tick_event_id
      ~occurrence_id:(Schedule_occurrence_id.to_string occurrence)
  in
  Keeper_event_queue.patchbay_post_id ~event_id
;;

module Post_ids = Set.Make (String)
module By_post_id = Map.Make (String)

(* A cable's row is the only kind that can be a schedule's tick. *)
let carried_post_id (event : Observation.pending_board_event) =
  match event.event_kind with
  | Observation.Work_event _ -> Some event.post_id
  | Observation.Board_post_created _ | Observation.Board_post_updated _
  | Observation.Board_comment_added _ | Observation.Board_reaction_changed _
  | Observation.Board_vote_cast _ | Observation.Delegate_completed _
  | Observation.Ask_answered_row _ | Observation.Composition_completed
  | Observation.Fork_completed _ | Observation.Schedule_due _
  | Observation.External_attention _ | Observation.Completion_authority_rejected _
  | Observation.Task_outcome _ | Observation.Task_cancelled _ -> None
;;

(* The wakes whose ticks are among these rows, by the row's name. A row does
   not name its schedule, so the wakes are named instead, a hash each, and the
   ledger keeps thousands. One walk serves all the rows a cable carried, as one
   job on the domain pool when one is installed, and stops once each of them
   has its wake.
   Attempts at one occurrence share the name and the schedule instance, so any
   of them answers for the row. *)
let wakes_of_ticks (events : Observation.pending_board_event list) (ledger : Schedule_store.state) =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    let rows = Post_ids.of_list (List.filter_map carried_post_id events) in
    let rec walk found waiting = function
      | (wake : Schedule_domain.wake_record) :: rest when not (Post_ids.is_empty waiting) ->
        let post_id = tick_post_id wake in
        if Post_ids.mem post_id waiting
        then walk (By_post_id.add post_id wake found) (Post_ids.remove post_id waiting) rest
        else walk found waiting rest
      | (_ : Schedule_domain.wake_record list) -> found
    in
    walk By_post_id.empty rows ledger.wakes)
;;

let of_events ~config ~keeper_name events =
  (* Each is read once, and only when a row asks for it. *)
  let ledger = lazy (Schedule_store.read_state_result config) in
  let ledger_and_ticks =
    lazy
      (Result.map (fun state -> state, wakes_of_ticks events state) (Lazy.force ledger))
  in
  List.concat_map
    (fun (event : Observation.pending_board_event) ->
       match event.event_kind with
       | Observation.Fork_completed
           { made_in; completion = (_ : Keeper_event_queue.fork_completion) } -> made_in
       | Observation.Ask_answered_row { input = { original_ask; _ }; _ } ->
         [ original_ask.source_turn_ref ]
       | Observation.Delegate_completed _ -> [ None ]
       | Observation.Schedule_due { schedule_id; schedule_instance_id; _ } ->
         (match Lazy.force ledger with
          | Ok state -> of_instance ~keeper_name ~schedule_id ~schedule_instance_id state
          | Error (_ : Schedule_store.read_error) -> [ None ])
       | Observation.Work_event _ ->
         (match Lazy.force ledger_and_ticks with
          | Ok (state, ticks) ->
            (match By_post_id.find_opt event.post_id ticks with
             | Some { schedule_id; schedule_instance_id; _ } ->
               of_instance ~keeper_name ~schedule_id ~schedule_instance_id state
             (* Any other row about work is the host's sentence. *)
             | None -> [])
          | Error (_ : Schedule_store.read_error) -> [ None ])
       | Observation.Board_post_created _ | Observation.Board_post_updated _
       | Observation.Board_comment_added _ | Observation.Board_reaction_changed _
       | Observation.Board_vote_cast _ | Observation.Composition_completed
       | Observation.External_attention _ | Observation.Completion_authority_rejected _
       | Observation.Task_outcome _ | Observation.Task_cancelled _ -> [])
    events
;;
