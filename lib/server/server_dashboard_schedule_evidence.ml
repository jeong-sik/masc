module String_set = Set.Make (String)
module String_map = Map.Make (String)
module Occurrence_map = Map.Make (struct
    type t = string * string

    let compare (ka, sa) (kb, sb) =
      let cmp = String.compare ka kb in
      if cmp <> 0 then cmp else String.compare sa sb
  end)

type keeper_reaction_evidence_batch =
  ( Keeper_reaction_ledger.event_queue_reaction_evidence_outcome String_map.t
  , Keeper_reaction_ledger.event_queue_reaction_evidence_error )
  result

type t =
  { queue_by_keeper :
      (Keeper_event_queue_state.t,
       Keeper_event_queue_persistence.snapshot_read_error list) result String_map.t
  ; disposition_by_occurrence :
      (Server_schedule_consumers.resolved_occurrence_disposition, string) result Occurrence_map.t
  ; reaction_by_keeper : keeper_reaction_evidence_batch String_map.t
  }

let receipt_identity (wake : Schedule_domain.wake_record) =
  match wake.detail with
  | None -> None
  | Some detail ->
    (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
     | Error _
     | Ok
         ( Server_schedule_consumers.Lane_act_handed_over _
         | Server_schedule_consumers.Keeper_receipt_delivered _
         | Server_schedule_consumers.Patchbay_tick_emitted _ ) -> None
     | Ok (Server_schedule_consumers.Keeper_wake_enqueued { keeper_name; stimulus_id; _ }) ->
       Some (keeper_name, stimulus_id))
;;

let reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id =
  match Occurrence_map.find_opt (keeper_name, stimulus_id) disposition_by_occurrence with
  | Some
      (Ok
        ( Server_schedule_consumers.Pending_at { owner; _ }
        | Server_schedule_consumers.Transfer_projecting_at (owner, _, _)
        | Server_schedule_consumers.Terminal_completed_at (owner, _, _)
        | Server_schedule_consumers.Terminal_cancelled_at (owner, _, _, _) )) ->
    owner
  | None | Some (Error _ | Ok (Server_schedule_consumers.Absent_at _)) -> keeper_name
;;

let capture ~config wakes =
  let requested_stimulus_ids =
    List.fold_left
      (fun acc wake ->
         match receipt_identity wake with
         | None -> acc
         | Some (keeper_name, stimulus_id) ->
           let existing =
             match String_map.find_opt keeper_name acc with
             | Some existing -> existing
             | None -> String_set.empty
           in
           let requested =
             match stimulus_id with
             | None -> existing
             | Some stimulus_id -> String_set.add stimulus_id existing
           in
           String_map.add keeper_name requested acc)
      String_map.empty wakes
  in
  (* One job reads everything. The ledger read starts a job of its own when a
     fiber calls it, and each job can wait for its domain's lock to start and
     for the fiber to be resumed: once per Keeper on the page. Called on this
     job's thread, it runs in place. *)
  if String_map.is_empty requested_stimulus_ids
  then
    { queue_by_keeper = String_map.empty
    ; disposition_by_occurrence = Occurrence_map.empty
    ; reaction_by_keeper = String_map.empty
    }
  else
    Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ (fun ~check ->
      let queue_by_keeper = ref String_map.empty in
      (* Resolve queue authority before ledger projection. Every callback reads
         fresh bytes, so an owner enters the resolver cache at the same instant as
         its observation. Pre-capturing a target outside that cache could conceal
         a transfer-followed stale absence from the resolver's refresh rule. *)
      let read_state ~base_path keeper_name =
        let observed = Keeper_event_queue_persistence.observe_state_result ~base_path ~keeper_name in
        queue_by_keeper := String_map.add keeper_name observed !queue_by_keeper;
        Result.map_error
          (fun errors -> String.concat "; "
              (List.map (fun (error : Keeper_event_queue_persistence.snapshot_read_error) ->
                   error.message) errors))
          observed
      in
      let occurrences =
        String_map.fold (fun keeper_name ids acc ->
            List.fold_left (fun acc id -> (keeper_name, id) :: acc)
              acc (String_set.elements ids)) requested_stimulus_ids []
      in
      (* An absent queue witness requires an exact owned-file read per occurrence.
         Its synchronous queue observations and receipt reads stay interleaved in
         resolver order, so a transfer never uses a prefetched absence. No owner
         lock is taken here. *)
      let resolved =
        Server_schedule_consumers.resolve_keeper_wake_occurrences_with
          ~check ~read_state ~base_path:config.Workspace_utils.base_path occurrences
      in
      let disposition_by_occurrence =
        resolved
        |> List.fold_left
             (fun acc (keeper_name, stimulus_id, result) ->
                Occurrence_map.add (keeper_name, stimulus_id) result acc)
             Occurrence_map.empty
      in
      (* Legacy receipts without an identity still get explicit queue read
         errors, but cannot be resolved to an occurrence. *)
      String_map.iter (fun keeper_name _ ->
          if not (String_map.mem keeper_name !queue_by_keeper) then (
            check ();
            ignore (read_state ~base_path:config.Workspace_utils.base_path keeper_name)))
        requested_stimulus_ids;
      (* Transfers preserve the occurrence ID. Read the ledger of the durable
         owner, including any transfers of the retained history rows. *)
      let reaction_stimulus_ids =
        Occurrence_map.fold
          (fun (keeper_name, stimulus_id) _ acc ->
             let owner = reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id in
             String_map.update owner (fun ids ->
               Some (String_set.add stimulus_id (Option.value ~default:String_set.empty ids))) acc)
          disposition_by_occurrence
          String_map.empty
      in
      let reaction_by_keeper =
        String_map.fold
          (fun keeper_name stimulus_ids acc ->
             check ();
             let batch =
               Keeper_reaction_ledger.event_queue_reaction_evidence_batch_result
                 ~base_path:config.Workspace_utils.base_path
                 ~keeper_name
                 ~stimulus_ids:(String_set.elements stimulus_ids)
               |> Result.map (fun pairs ->
                    List.fold_left
                      (fun map (id, outcome) ->
                         if String_map.mem id map
                         then map
                         else String_map.add id outcome map)
                      String_map.empty
                      pairs)
             in
             String_map.add keeper_name batch acc)
          reaction_stimulus_ids
          String_map.empty
      in
      { queue_by_keeper = !queue_by_keeper; disposition_by_occurrence; reaction_by_keeper })
;;

type reaction =
  | Observed of
      Keeper_reaction_ledger.event_queue_reaction_evidence_outcome
  | Failed of
      Keeper_reaction_ledger.event_queue_reaction_evidence_error
  | Not_captured

let lookup snapshot ~keeper_name ~stimulus_id =
  match String_map.find_opt keeper_name snapshot.reaction_by_keeper with
  | None -> Not_captured
  | Some (Error error) -> Failed error
  | Some (Ok evidence_by_id) ->
    (match String_map.find_opt stimulus_id evidence_by_id with
     | Some evidence -> Observed evidence
     | None -> Not_captured)
;;

let reaction snapshot ~keeper_name ~stimulus_id =
  let owner = reaction_owner snapshot.disposition_by_occurrence ~keeper_name ~stimulus_id in
  owner, lookup snapshot ~keeper_name:owner ~stimulus_id
;;

let reaction_for_wake snapshot wake =
  match receipt_identity wake with
  | None | Some (_, None) -> None
  | Some (keeper_name, Some stimulus_id) ->
    Some (snd (reaction snapshot ~keeper_name ~stimulus_id))
;;

let disposition snapshot ~keeper_name ~stimulus_id =
  match Occurrence_map.find_opt (keeper_name, stimulus_id) snapshot.disposition_by_occurrence with
  | Some result -> result
  | None -> Error "durable occurrence was not captured in the request snapshot"
;;

let queue snapshot ~keeper_name =
  match String_map.find_opt keeper_name snapshot.queue_by_keeper with
  | Some (Ok state) ->
    { Keeper_event_queue_persistence.pending = Keeper_event_queue_state.pending state
    ; read_errors = [] }
  | Some (Error read_errors) ->
    { Keeper_event_queue_persistence.pending = Keeper_event_queue.empty; read_errors }
  | None ->
    { Keeper_event_queue_persistence.pending = Keeper_event_queue.empty
    ; read_errors =
        [ { kind = Keeper_event_queue_persistence.Read_failed
          ; path = None
          ; message =
              "queue evidence was not captured in the request snapshot"
          }
        ]
    }
;;
