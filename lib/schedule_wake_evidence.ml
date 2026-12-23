(* TEL-OK: reads only. Queue and ledger failures are values of the result; the
   caller that shows or acts on them records them. *)

open Result.Syntax
module String_set = Set.Make (String)
module String_map = Map.Make (String)

module Occurrence_map = Map.Make (struct
    type t = string * string

    let compare (ka, sa) (kb, sb) =
      let cmp = String.compare ka kb in
      if cmp <> 0 then cmp else String.compare sa sb
  end)

type disposition =
  | Pending_at of
      { owner : string
      ; source : Keeper_event_queue.stimulus
      ; source_incarnation : int64
      }
  | Transfer_projecting_at of string * string * Keeper_event_queue_state.schedule_occurrence_source
  | Terminal_completed_at of
      string
      * Keeper_event_queue_state.schedule_occurrence_source
      * Keeper_event_queue_state.occurrence_terminal_evidence
  | Terminal_cancelled_at of
      string
      * Keeper_event_queue_state.schedule_occurrence_source
      * string
      * Keeper_event_queue_state.occurrence_terminal_evidence
  | Absent_at of string

let durable_occurrence_index state =
  let add acc (row : Keeper_event_queue_state.schedule_occurrence) =
    String_map.update row.occurrence_id
      (fun rows -> Some (row :: Option.value ~default:[] rows)) acc
  in
  state, List.fold_left add String_map.empty (Keeper_event_queue_state.schedule_occurrences state)
;;

module Observation = Keeper_event_queue_transition_laws.Observation

(* These numbers order reads inside one request. Queue revisions from
   different Keepers are unrelated. *)
type 'a observations =
  { mutable last : int
  ; mutable by_owner : (int * 'a) String_map.t
  }

let observations () = { last = 0; by_owner = String_map.empty }

let owner_index_result cache ~fresh ~after ~read_state ~base_path keeper_name =
  match String_map.find_opt keeper_name cache.by_owner with
  | Some ((stamp, _) as cached) when Observation.reusable ( < ) fresh after stamp -> cached
  | None | Some _ ->
    let result =
      let* state =
        read_state ~base_path keeper_name
        |> Result.map_error (fun detail ->
          Observation.Unavailable (Printf.sprintf
            "scheduled keeper wake durable state read failed keeper=%s: %s"
            keeper_name detail))
      in
      Ok (durable_occurrence_index state)
    in
    cache.last <- cache.last + 1;
    let observed = cache.last, result in
    cache.by_owner <- String_map.add keeper_name observed cache.by_owner;
    observed
;;

let rec observe_occurrence ~check cache ~fresh ~after ~read_state ~base_path
          ~occurrence_id ~visited keeper_name =
  check ();
  if List.exists (String.equal keeper_name) visited
  then Error (Observation.Inconsistent ("durable queue transfer cycle at keeper " ^ keeper_name))
  else
    let stamp, observation =
      owner_index_result cache ~fresh ~after ~read_state ~base_path keeper_name in
    let* state, index = observation in
    let* receipt = Keeper_reaction_ledger.schedule_occurrence_receipt_result
        ~base_path ~keeper_name ~occurrence_id
      |> Result.map_error (fun detail -> Observation.Unavailable detail) in
    let disposition_of_occurrence
          (occurrence : Keeper_event_queue_state.schedule_occurrence)
      =
      let source = occurrence.occurrence_source in
      match occurrence.occurrence_state with
      | Keeper_event_queue_state.Occurrence_pending ->
        (match source with
         | Full_source source ->
           Ok (Pending_at { owner = keeper_name; source;
                            source_incarnation = occurrence.occurrence_incarnation })
         | Compact_source _ ->
           Error (Observation.Unavailable
             ("pending schedule occurrence lacks a full queue source: " ^ occurrence_id)))
      | Keeper_event_queue_state.Occurrence_completed evidence ->
        Ok (Terminal_completed_at (keeper_name, source, evidence))
      | Keeper_event_queue_state.Occurrence_cancelled (reason, evidence) ->
        Ok (Terminal_cancelled_at (keeper_name, source, reason, evidence))
      | Keeper_event_queue_state.Occurrence_transfer_projecting_to target ->
        (* The source outbox is the sole durable authority until projection
           retires it. Reading or activating the target here would turn a valid
           pre-commit absence into either false loss or a speculative wake. *)
        Ok (Transfer_projecting_at (keeper_name, target, source))
      | Keeper_event_queue_state.Occurrence_transferred_to target ->
        let after = match receipt with
          | Some witness when Int64.equal witness.source_incarnation occurrence.occurrence_incarnation ->
            (* The separate receipt was just read, potentially later than
               every cached owner. *)
            cache.last
          | None | Some _ -> stamp in
        observe_occurrence ~check cache ~fresh ~after ~read_state ~base_path
          ~occurrence_id ~visited:(keeper_name :: visited) target
    in
    (* Projection can finish out of order. A compact receipt may describe a
       newer completed return even while an older transfer is still visible. *)
    let rows = Option.value ~default:[] (String_map.find_opt occurrence_id index) in
    let* occurrence = Keeper_schedule_generation.resolve ~base_path ~keeper_name ~state rows receipt
      |> Result.map_error (fun detail -> Observation.Inconsistent detail) in
    match occurrence with
    | None -> Ok (Absent_at keeper_name)
    | Some row -> disposition_of_occurrence row
;;

let resolve_durable_occurrence ~check cache ~read_state ~base_path ~occurrence_id keeper_name =
  Observation.resolve (fun fresh ->
    observe_occurrence ~check cache ~fresh ~after:0 ~read_state ~base_path
      ~occurrence_id ~visited:[] keeper_name)
  |> Result.map_error (function
    | Observation.Inconsistent detail | Observation.Unavailable detail -> detail)
;;

let owner = function
  | Pending_at { owner; _ }
  | Terminal_completed_at (owner, _, _)
  | Terminal_cancelled_at (owner, _, _, _)
  | Absent_at owner -> owner
  | Transfer_projecting_at (source, _, _) -> source
;;

let resolve ~base_path ~keeper_name ~stimulus_id =
  resolve_durable_occurrence
    ~check:ignore
    (observations ())
    ~read_state:Keeper_registry_event_queue.durable_state_result
    ~base_path
    ~occurrence_id:stimulus_id
    keeper_name
;;

let resolve_with ?(check = ignore) ~read_state ~base_path occurrences =
  let cache = observations () in
  List.map
    (fun (keeper_name, stimulus_id) ->
       keeper_name, stimulus_id,
       resolve_durable_occurrence ~check cache ~read_state ~base_path
         ~occurrence_id:stimulus_id keeper_name)
    occurrences
;;

type keeper_reaction_evidence_batch =
  ( Keeper_reaction_ledger.event_queue_reaction_evidence_outcome String_map.t
  , Keeper_reaction_ledger.event_queue_reaction_evidence_error )
  result

type t =
  { queue_by_keeper :
      (Keeper_event_queue_state.t,
       Keeper_event_queue_persistence.snapshot_read_error list) result String_map.t
  ; disposition_by_occurrence :
      (disposition, string) result Occurrence_map.t
  ; reaction_by_keeper : keeper_reaction_evidence_batch String_map.t
  }

let receipt_identity (wake : Schedule_domain.wake_record) =
  match wake.detail with
  | None -> None
  | Some detail ->
    (match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
     | Error _
     | Ok
         ( Schedule_dispatch_receipt.Lane_act_handed_over _
         | Schedule_dispatch_receipt.Keeper_receipt_delivered _
         | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) -> None
     | Ok (Schedule_dispatch_receipt.Keeper_wake_enqueued { keeper_name; stimulus_id; _ }) ->
       Some (keeper_name, stimulus_id))
;;

let reaction_owner disposition_by_occurrence ~keeper_name ~stimulus_id =
  match Occurrence_map.find_opt (keeper_name, stimulus_id) disposition_by_occurrence with
  | Some
      (Ok
        ( Pending_at { owner; _ }
        | Transfer_projecting_at (owner, _, _)
        | Terminal_completed_at (owner, _, _)
        | Terminal_cancelled_at (owner, _, _, _) )) ->
    owner
  | None | Some (Error _ | Ok (Absent_at _)) -> keeper_name
;;

let capture ~(config : Workspace.config) wakes =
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
     Run the read-only resolver in one cancellable job. Its synchronous queue
     observations and receipt reads stay interleaved in resolver order, so a
     transfer never uses a prefetched absence. No owner lock is taken here. *)
  let resolved =
    match occurrences with
    | [] -> []
    | _ :: _ ->
      Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ (fun ~check ->
        resolve_with
          ~check ~read_state ~base_path:config.Workspace.base_path occurrences)
  in
  let disposition_by_occurrence =
    resolved
    |> List.fold_left
         (fun acc (keeper_name, stimulus_id, result) ->
            Occurrence_map.add (keeper_name, stimulus_id) result acc)
         Occurrence_map.empty
  in
  (* A receipt without a stimulus id cannot be resolved to an occurrence, but
     its queue is read, so a read error is reported. *)
  String_map.iter (fun keeper_name _ ->
      if not (String_map.mem keeper_name !queue_by_keeper) then
        ignore (read_state ~base_path:config.Workspace.base_path keeper_name))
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
         let batch =
           Keeper_reaction_ledger.event_queue_reaction_evidence_batch_result
             ~base_path:config.Workspace.base_path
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
  { queue_by_keeper = !queue_by_keeper; disposition_by_occurrence; reaction_by_keeper }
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
