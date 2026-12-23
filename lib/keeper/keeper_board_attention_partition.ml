(* See .mli. *)

include Keeper_board_attention_partition_types
module Id_map = Map.Make (String)
module Id_set = Set.Make (String)

module Worker_epoch = struct
  include Keeper_board_attention_partition_types.Worker_epoch

  (* NDT-OK: entropy is opaque process identity only; scheduling never branches
     on random contents. Stdlib mutex is required because generation can occur
     before or outside an Eio scheduler and the critical section never yields. *)
  let rng = Random.State.make_self_init ()
  let mutex = Stdlib.Mutex.create ()

  let generate () =
    Stdlib.Mutex.protect mutex (fun () -> Uuidm.v4_gen rng ())
  ;;

end

open Result.Syntax

type ready_confirmation =
  Keeper_board_attention_partition_wire.ready_confirmation =
  { partition_id : string
  ; generation : Generation.t
  ; confirmed_at : float
  ; runtime_instance_id : string
  }

let state_to_string = Keeper_board_attention_partition_wire.state_to_string
let blocked_reason_to_yojson = Keeper_board_attention_partition_wire.blocked_reason_to_yojson
let to_yojson = Keeper_board_attention_partition_wire.to_yojson
let of_yojson = Keeper_board_attention_partition_wire.of_yojson
let confirmed_ready_to_yojson = Keeper_board_attention_partition_wire.confirmed_ready_to_yojson
let parse = Keeper_board_attention_partition_wire.parse
let serialize = Keeper_board_attention_partition_wire.serialize
let serialize_confirmations = Keeper_board_attention_partition_wire.serialize_confirmations

let dirname = "board_attention_partitions"

let directory ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname
;;

let path ~base_path ~keeper_name =
  Filename.concat
    (directory ~base_path)
    (Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name ^ ".jsonl")
;;

let framed values =
  values
  |> List.map (fun value -> Printf.sprintf "%d:%s" (String.length value) value)
  |> String.concat ""
;;

let root_id ~keeper_name ~context_key ~candidate_id =
  let payload =
    framed
      [ "singleton"
      ; keeper_name
      ; Candidate.Context_key.to_canonical_string context_key
      ; candidate_id
      ]
  in
  "ba-root-" ^ Agent_core_sha256.(digest_string payload |> to_hex)
;;

module Ready_order = struct
  type nonrec t =
    { created_at : float
    ; partition_id : string
    }

  let compare left right =
    match Float.compare left.created_at right.created_at with
    | 0 -> String.compare left.partition_id right.partition_id
    | ordering -> ordering
  ;;
end

module Ready_set = Set.Make (Ready_order)

type 'cursor view =
  { cursor : 'cursor
  ; by_id : t Id_map.t
  ; ready : Ready_set.t
  ; completed : Id_set.t
  ; live_candidate_owner : string Id_map.t
  }

let empty_view cursor =
  { cursor
  ; by_id = Id_map.empty
  ; ready = Ready_set.empty
  ; completed = Id_set.empty
  ; live_candidate_owner = Id_map.empty
  }
;;

(* A live root holds its candidate: no other root is made for it. A
   [Failed] root keeps holding it, so its candidate is never walked again. A
   [Blocked] root holds it until the Keeper's worker next starts and returns
   the root to [Ready]. *)
let is_live = function
  | Ready | Running _ | Completed _ | Failed _ | Blocked _ -> true
  | Settled _ -> false
;;

let compare_partition left right =
  match Float.compare left.created_at right.created_at with
  | 0 -> String.compare left.partition_id right.partition_id
  | ordering -> ordering
;;

let ready_order partition : Ready_order.t =
  { created_at = partition.created_at; partition_id = partition.partition_id }
;;

let remove_partition_indexes view partition =
  let ready =
    match partition.state with
    | Ready -> Ready_set.remove (ready_order partition) view.ready
    | Running _ | Completed _ | Failed _ | Settled _ | Blocked _ -> view.ready
  in
  let completed =
    match partition.state with
    | Completed _ -> Id_set.remove partition.partition_id view.completed
    | Ready | Running _ | Failed _ | Settled _ | Blocked _ -> view.completed
  in
  let live_candidate_owner =
    if is_live partition.state
    then Id_map.remove partition.candidate_id view.live_candidate_owner
    else view.live_candidate_owner
  in
  { view with ready; completed; live_candidate_owner }
;;

let add_partition_indexes view partition =
  let* live_candidate_owner =
    if not (is_live partition.state)
    then Ok view.live_candidate_owner
    else
      match Id_map.find_opt partition.candidate_id view.live_candidate_owner with
      | None ->
        Ok
          (Id_map.add
             partition.candidate_id
             partition.partition_id
             view.live_candidate_owner)
      | Some existing ->
        Error
          (Printf.sprintf
             "candidate %s belongs to live partitions %s and %s"
             partition.candidate_id
             existing
             partition.partition_id)
  in
  let ready =
    match partition.state with
    | Ready -> Ready_set.add (ready_order partition) view.ready
    | Running _ | Completed _ | Failed _ | Settled _ | Blocked _ -> view.ready
  in
  let completed =
    match partition.state with
    | Completed _ -> Id_set.add partition.partition_id view.completed
    | Ready | Running _ | Failed _ | Settled _ | Blocked _ -> view.completed
  in
  Ok
    { view with
      by_id = Id_map.add partition.partition_id partition view.by_id
    ; ready
    ; completed
    ; live_candidate_owner
    }
;;

let same_partition_identity (left : t) (right : t) =
  String.equal left.partition_id right.partition_id
  && String.equal left.keeper_name right.keeper_name
  && Candidate.Context_key.equal left.context_key right.context_key
  && String.equal left.candidate_id right.candidate_id
  && Float.equal left.created_at right.created_at
;;

let exact_provenance_equal
      (left : exact_provenance)
      (right : exact_provenance)
  =
  String.equal left.slot_id right.slot_id
  && String.equal left.call_id right.call_id
  && String.equal left.plan_fingerprint right.plan_fingerprint
  && String.equal left.request_body_sha256 right.request_body_sha256
;;

let visit_equal left right =
  match left, right with
  | Http_visit left, Http_visit right -> exact_provenance_equal left right
  | ( Cli_visit { runtime_id; call_id; prompt_sha256 }
    , Cli_visit { runtime_id = runtime_id'; call_id = call_id'; prompt_sha256 = prompt_sha256' } )
    ->
    String.equal runtime_id runtime_id'
    && String.equal call_id call_id'
    && String.equal prompt_sha256 prompt_sha256'
  | Http_visit _, Cli_visit _ | Cli_visit _, Http_visit _ -> false
;;

let slot_of_visit = function
  | Http_visit (provenance : exact_provenance) -> Http_slot { slot_id = provenance.slot_id }
  | Cli_visit { runtime_id; call_id = _; prompt_sha256 = _ } -> Cli_slot { runtime_id }
;;

(* Two names are the same slot when they are of one kind and one id. An HTTP
   slot id and a CLI runtime id never name the same slot. *)
let slot_equal left right =
  match left, right with
  | Http_slot { slot_id }, Http_slot { slot_id = slot_id' } -> String.equal slot_id slot_id'
  | Cli_slot { runtime_id }, Cli_slot { runtime_id = runtime_id' } ->
    String.equal runtime_id runtime_id'
  | Http_slot _, Cli_slot _ | Cli_slot _, Http_slot _ -> false
;;

(* The visit [complete] binds an HTTP judgment to: its slot and the three
   fields of the attempt that answered. A CLI or vendor judgment has no
   attempt to project, so [None] is the answer, not a blank record. *)
let judgment_provenance (judgment : Candidate.judgment) =
  match judgment.source with
  | Candidate.Cli_lane_slot | Candidate.Vendor_system_one _ -> None
  | Candidate.Exact_attempt { call_id; plan_fingerprint; request_body_sha256 } ->
    Some
      { slot_id = judgment.slot_id
      ; call_id
      ; plan_fingerprint
      ; request_body_sha256
      }
;;

(* One walk's steps between two [Running] rows (RFC
   exact-lane-walks-one-slot-list 3.8). Every pair is written, with the path
   that appends it or why no path does. *)
let progress_kind_of = function
  | Unbound -> Keeper_board_attention_laws.PG_Unbound
  | Bound _ -> Keeper_board_attention_laws.PG_Bound
  | Advancing _ -> Keeper_board_attention_laws.PG_Advancing
;;

let progress_flags_of previous next =
  let pf_last_bound_none =
    match next with
    | Advancing { last_bound; next = _ } -> Option.is_none last_bound
    | Unbound | Bound _ -> false
  in
  let pf_kept_eq =
    match previous, next with
    | Bound visit, Advancing { last_bound = Some kept; next = _ } ->
        visit_equal visit kept
    | Advancing { last_bound = left; next = _ }
      , Advancing { last_bound = kept; next = _ } ->
        Option.equal visit_equal left kept
    | Unbound, (Unbound | Bound _ | Advancing _)
    | Bound _, (Unbound | Bound _ | Advancing { last_bound = None; next = _ })
    | Advancing _, (Unbound | Bound _) ->
        false
  in
  let pf_next_diff =
    match previous, next with
    | Bound visit, Advancing { last_bound = _; next } ->
        not (slot_equal (slot_of_visit visit) next)
    | Advancing { last_bound = _; next = left }
      , Advancing { last_bound = _; next } ->
        not (slot_equal left next)
    | Unbound, (Unbound | Bound _ | Advancing _)
    | Bound _, (Unbound | Bound _)
    | Advancing _, (Unbound | Bound _) ->
        false
  in
  let pf_next_eq =
    match previous, next with
    | Advancing { last_bound = _; next }, Bound visit ->
        slot_equal next (slot_of_visit visit)
    | Unbound, (Unbound | Bound _ | Advancing _)
    | Bound _, (Unbound | Bound _ | Advancing _)
    | Advancing _, (Unbound | Advancing _) ->
        false
  in
  {
    Keeper_board_attention_laws.pf_last_bound_none;
    pf_kept_eq;
    pf_next_diff;
    pf_next_eq;
  }
;;

let legal_progress_step previous next =
  Keeper_board_attention_laws.progress_legal
    (progress_kind_of previous)
    (progress_kind_of next)
    (progress_flags_of previous next)
;;

(* Which durable progress a judgment may complete from. Every pair of
   progress and judgment source is written. *)
let legal_completion progress (judgment : Candidate.judgment) =
  match progress, judgment.source with
  (* [complete] of a vendor answer, asked before the walk; and
     [complete_existing_judgment] of a vendor judgment the candidate ledger
     already holds. *)
  | Unbound, Candidate.Vendor_system_one _ -> true
  (* [complete_existing_judgment]: the candidate ledger already holds the
     judgment, so this claim called no slot. *)
  | Unbound, (Candidate.Exact_attempt _ | Candidate.Cli_lane_slot) -> true
  (* [complete] of the HTTP attempt bound before its dispatch. *)
  | Bound (Http_visit bound), Candidate.Exact_attempt _ ->
    (match judgment_provenance judgment with
     | Some provenance -> exact_provenance_equal bound provenance
     | None -> false)
  (* No path: the bound slot is HTTP and the judgment is not its answer. *)
  | Bound (Http_visit _), (Candidate.Cli_lane_slot | Candidate.Vendor_system_one _) -> false
  (* [complete] of the CLI one-shot bound before its client ran. *)
  | Bound (Cli_visit { runtime_id; call_id = _; prompt_sha256 = _ }), Candidate.Cli_lane_slot ->
    String.equal runtime_id judgment.slot_id
  (* No path: the bound slot is CLI and the judgment is not its answer. *)
  | Bound (Cli_visit _), (Candidate.Exact_attempt _ | Candidate.Vendor_system_one _) -> false
  (* No path: the slot a move names is bound before it is called, so no
     answer completes a move. *)
  | ( Advancing _
    , (Candidate.Exact_attempt _ | Candidate.Cli_lane_slot | Candidate.Vendor_system_one _) ) ->
    false
;;

(* The last slot a walk called, as its durable progress names it. *)
let last_bound = function
  | Unbound -> None
  | Bound visit -> Some visit
  | Advancing { last_bound; next = _ } -> last_bound
;;

(* Every pair of partition states is written, with the path that appends it
   or why no path does. *)
let partition_kind_of = function
  | Ready -> Keeper_board_attention_laws.PK_Ready
  | Running _ -> Keeper_board_attention_laws.PK_Running
  | Completed _ -> Keeper_board_attention_laws.PK_Completed
  | Failed _ -> Keeper_board_attention_laws.PK_Failed
  | Settled _ -> Keeper_board_attention_laws.PK_Settled
  | Blocked _ -> Keeper_board_attention_laws.PK_Blocked
;;

let progress_of_state = function
  | Running { progress; _ } -> progress
  | Ready | Completed _ | Failed _ | Settled _ | Blocked _ -> Unbound
;;

(* Every pair of partition states is written, with the path that appends it
   or why no path does. The pair table itself is the Rocq-extracted
   [Keeper_board_attention_laws.partition_legal]; this wrapper only computes
   the payload verdicts it branches on: the progress step inside a walk, the
   completion provenance, and the fail row naming the last bound visit. *)
let legal_transition previous next =
  let next_progress = progress_of_state next in
  Keeper_board_attention_laws.partition_legal
    (partition_kind_of previous)
    (partition_kind_of next)
    (progress_kind_of next_progress)
    (legal_progress_step (progress_of_state previous) next_progress)
    (match previous, next with
     | Running { progress; _ }, Completed { item; _ } ->
         legal_completion progress item.judgment
     | Ready, (Ready | Running _ | Completed _ | Failed _ | Settled _ | Blocked _)
     | Running _, (Ready | Running _ | Failed _ | Settled _ | Blocked _)
     | Completed _, _
     | Failed _, _
     | Settled _, _
     | Blocked _, _ ->
         false)
    (match previous, next with
     | Running { progress; _ }, Failed { last_visit; failed_at = _ } ->
         Option.equal visit_equal (last_bound progress) last_visit
     | Ready, (Ready | Running _ | Completed _ | Failed _ | Settled _ | Blocked _)
     | Running _, (Ready | Running _ | Completed _ | Settled _ | Blocked _)
     | Completed _, _
     | Failed _, _
     | Settled _, _
     | Blocked _, _ ->
         false)
;;

let validate_root_identity partition =
  let expected =
    root_id
      ~keeper_name:partition.keeper_name
      ~context_key:partition.context_key
      ~candidate_id:partition.candidate_id
  in
  if String.equal expected partition.partition_id
  then Ok ()
  else
    Error
      (Printf.sprintf
         "partition root identity mismatch expected=%s observed=%s"
         expected
         partition.partition_id)
;;

let apply_row view partition =
  let* () = validate_root_identity partition in
  match Id_map.find_opt partition.partition_id view.by_id with
  | None -> add_partition_indexes view partition
  | Some previous ->
    if not (same_partition_identity previous partition)
    then Error ("partition changed immutable identity: " ^ partition.partition_id)
    else if previous = partition
    then Ok view
    else if
      not
        (Generation.is_direct_successor
           ~previous:previous.generation
           partition.generation)
    then
      Error
        (Printf.sprintf
           "partition %s generation is not the direct successor"
           partition.partition_id)
    else if not (legal_transition previous.state partition.state)
    then
      Error
        (Printf.sprintf
           "partition %s illegal transition %s -> %s"
           partition.partition_id
           (state_to_string previous.state)
           (state_to_string partition.state))
    else
      add_partition_indexes (remove_partition_indexes view previous) partition
;;

let apply_rows view rows =
  List.fold_left
    (fun result partition ->
       let* view = result in
       apply_row view partition)
    (Ok view)
    rows
;;

let view_partitions view =
  view.by_id
  |> Id_map.bindings
  |> List.map snd
  |> List.sort compare_partition
;;

type cache_entry =
  { cached : Fs_compat.Private_jsonl_cursor.t view option Atomic.t
  ; mutation_mutex : Stdlib.Mutex.t
  }

let cache_registry : (string, cache_entry) Hashtbl.t = Hashtbl.create 32
let cache_registry_mutex = Stdlib.Mutex.create ()

let cache_entry ledger_path =
  Stdlib.Mutex.protect cache_registry_mutex (fun () ->
    match Hashtbl.find_opt cache_registry ledger_path with
    | Some entry -> entry
    | None ->
      let entry =
        { cached = Atomic.make None; mutation_mutex = Stdlib.Mutex.create () }
      in
      Hashtbl.add cache_registry ledger_path entry;
      entry)
;;

let run_blocking label operation =
  match Eio.Fiber.is_cancelled () with
  | true | false -> Systhread_host.run ~label operation
  | exception Effect.Unhandled _ -> operation ()
;;

let store_error = Fs_compat.private_jsonl_transaction_error_to_string

let observe_settlement_warning ~ledger_path error =
  Log.Keeper.error
    "board_attention_partition: descriptor settlement incomplete ledger=%s detail=%s"
    ledger_path
    (store_error error)
;;

let snapshot_result ~ledger_path result =
  match Fs_compat.private_jsonl_read_success_receipt result with
  | Error error -> Error (store_error error)
  | Ok { value; settlement_error } ->
    Option.iter (observe_settlement_warning ~ledger_path) settlement_error;
    Ok value
;;

let cursor_result ~ledger_path result =
  match Fs_compat.private_jsonl_cursor_success_receipt result with
  | Error error -> Error (store_error error)
  | Ok { value; settlement_error } ->
    Option.iter (observe_settlement_warning ~ledger_path) settlement_error;
    Ok value
;;

let exact_cursor_result ~ledger_path result =
  match Fs_compat.private_jsonl_cursor_success_receipt result with
  | Error error -> Error (store_error error)
  | Ok { value; settlement_error = None } -> Ok (value, Fsync_completed)
  | Ok { value; settlement_error = Some error } ->
    observe_settlement_warning ~ledger_path error;
    Ok (value, Visible_sync_unconfirmed (store_error error))
;;

let invalidate_cached entry observed =
  (* fire-and-forget: false means a concurrent writer won; the loser simply keeps no stale cache *)
  ignore (Atomic.compare_and_set entry.cached observed None : bool)
;;

let publish_cached entry observed view =
  (* fire-and-forget: false means a concurrent writer won; readers fall back to recomputing *)
  ignore (Atomic.compare_and_set entry.cached observed (Some view) : bool)
;;

let read_view_blocking ledger_path =
  let entry = cache_entry ledger_path in
  let observed = Atomic.get entry.cached in
  let after = Option.map (fun view -> view.cursor) observed in
  match
    Fs_compat.read_private_jsonl_durable_locked_result ledger_path ~after
    |> snapshot_result ~ledger_path
  with
  | Error error ->
    invalidate_cached entry observed;
    Error error
  | Ok snapshot ->
    let* rows, _confirmations = parse snapshot.bytes in
    let base =
      match observed with
      | Some view -> view
      | None -> empty_view snapshot.cursor
    in
    let* view = apply_rows base rows in
    let view = { view with cursor = snapshot.cursor } in
    publish_cached entry observed view;
    Ok view
;;

let read_view ledger_path =
  run_blocking "board-attention-partition-read" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () -> read_view_blocking ledger_path))
;;

let validate_keeper_identity ~keeper_name view =
  Id_map.fold
    (fun _ partition result ->
       let* () = result in
       if String.equal partition.keeper_name keeper_name
       then Ok ()
       else
         Error
           (Printf.sprintf
              "Board attention partition keeper mismatch expected=%s actual=%s partition=%s"
              keeper_name
              partition.keeper_name
              partition.partition_id))
    view.by_id
    (Ok ())
;;

let load ~base_path ~keeper_name =
  let* view = read_view (path ~base_path ~keeper_name) in
  let* () = validate_keeper_identity ~keeper_name view in
  Ok (view_partitions view)
;;

let validate_serialized ~base_path ~ledger_path contents =
  if String.length contents > 0 && contents.[String.length contents - 1] <> '\n'
  then Error "incomplete partition ledger tail; owner recovery required"
  else
    let* rows, _confirmations = parse contents in
    let* view = apply_rows (empty_view ()) rows in
    match Id_map.choose_opt view.by_id with
    | None -> Ok ()
    | Some (_, partition) ->
      let keeper_name = partition.keeper_name in
      let* () = validate_keeper_identity ~keeper_name view in
      let expected_path = path ~base_path ~keeper_name in
      if String.equal expected_path ledger_path then Ok ()
      else Error (Printf.sprintf
        "Board attention partition keeper path mismatch keeper=%s expected=%s actual=%s"
        keeper_name expected_path ledger_path)
;;

let purge ~base_path ~keeper_name =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-purge" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      (* Never replace this entry while another transaction can be waiting on
         its mutex. A failed purge can already have unlinked the old inode. *)
      Atomic.set entry.cached None;
      mark_attempt ();
      Fs_compat.purge_private_jsonl_durable_locked_result ledger_path
      |> cursor_result ~ledger_path
      |> Result.map (fun _cursor -> ())))
  )
;;

let update ~base_path ~keeper_name decide =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-update" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      let* view = read_view_blocking ledger_path in
      let* () = validate_keeper_identity ~keeper_name view in
      let* rows, result = decide view in
      match rows with
      | [] -> Ok result
      | _ :: _ ->
        let* updated = apply_rows view rows in
        let suffix = serialize rows in
        (mark_attempt ();
         match
           Fs_compat.append_private_jsonl_durable_locked_at_cursor_result
             ledger_path
             ~expected:view.cursor
             suffix
           |> cursor_result ~ledger_path
         with
         | Error error -> Error error
         | Ok cursor ->
           Atomic.set entry.cached (Some { updated with cursor });
           Ok result)))
  )
;;

let update_exact ?ready_confirmation ~base_path ~keeper_name decide =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-exact-update" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      let* view = read_view_blocking ledger_path in
      let* () = validate_keeper_identity ~keeper_name view in
      let* rows, result = decide view in
      match rows with
      | [] -> Error "exact partition update must append a cursor-fenced row"
      | _ :: _ ->
        let* updated = apply_rows view rows in
        let* suffix =
          match ready_confirmation, rows with
          | None, _ -> Ok (serialize rows)
          | Some partition, [ row ] when row = partition ->
            let confirmation =
              { partition_id = partition.partition_id
              ; generation = partition.generation
              ; confirmed_at = Time_compat.now ()
              ; runtime_instance_id = Build_identity.runtime_instance_id
              }
            in
            Ok
              (Yojson.Safe.to_string (confirmed_ready_to_yojson row confirmation)
               ^ "\n")
          | Some _, _ -> Error "Ready confirmation must append its exact Ready row"
        in
        (mark_attempt ();
         match
           Fs_compat.append_private_jsonl_durable_locked_at_cursor_result
             ledger_path
             ~expected:view.cursor
             suffix
           |> exact_cursor_result ~ledger_path
         with
         | Error error -> Error error
         | Ok (cursor, write_outcome) ->
           Atomic.set entry.cached (Some { updated with cursor });
           Ok (result, write_outcome))))
  )
;;

let compare_candidate left right =
  match Float.compare left.Candidate.recorded_at right.Candidate.recorded_at with
  | 0 -> String.compare left.candidate_id right.candidate_id
  | ordering -> ordering
;;

let valid_time label value =
  if Float.is_finite value then Ok () else Error (label ^ " must be finite")
;;

let nonempty label value =
  if String.equal (String.trim value) "" then Error (label ^ " must not be empty") else Ok ()
;;

let validate_judgment (judgment : Candidate.judgment) =
  let* () = nonempty "partition judgment slot_id" judgment.slot_id in
  let* () =
    match judgment.source with
    | Candidate.Cli_lane_slot -> Ok ()
    | Candidate.Vendor_system_one provenance ->
      let* () =
        nonempty
          "partition judgment vendor destination"
          provenance.destination_uri
      in
      let* () =
        nonempty
          "partition judgment vendor answering identity"
          provenance.answering_model_id
      in
      let* () =
        nonempty
          "partition judgment vendor request digest"
          provenance.request_body_sha256
      in
      if String.equal judgment.slot_id provenance.answering_model_id
      then Ok ()
      else Error "partition judgment vendor identity must equal slot_id"
    | Candidate.Exact_attempt { call_id; plan_fingerprint; request_body_sha256 } ->
      let* () = nonempty "partition judgment call_id" call_id in
      let* () = nonempty "partition judgment plan_fingerprint" plan_fingerprint in
      nonempty "partition judgment request_body_sha256" request_body_sha256
  in
  let* () = valid_time "partition judgment judged_at" judgment.judged_at in
  Keeper_board_attention_judgment.of_yojson
    (Keeper_board_attention_judgment.to_yojson judgment.verdict)
  |> Result.map ignore
;;

let validate_visit = Candidate.validate_visit ~context:"partition visit"

let validate_slot = function
  | Http_slot { slot_id } -> nonempty "partition HTTP slot id" slot_id
  | Cli_slot { runtime_id } -> nonempty "partition CLI slot runtime_id" runtime_id
;;

let validate_durable_progress = function
  | Bound visit -> validate_visit visit
  | Advancing { last_bound; next } ->
    let* () =
      match last_bound with
      | Some visit ->
        let* () = validate_visit visit in
        if slot_equal (slot_of_visit visit) next
        then Error "advancing progress names the slot it last bound as its next slot"
        else Ok ()
      | None -> Ok ()
    in
    validate_slot next
  | Unbound -> Error "unbound execution cannot retain durable progress"
;;

let validate_classified_failure detail progress =
  let* () = nonempty "classified execution failure detail" detail in
  match progress with
  | Some progress -> validate_durable_progress progress
  | None -> Ok ()
;;

let validate_blocked_reason = function
  | Candidate_membership_conflict detail ->
    nonempty "candidate membership conflict detail" detail
  | Durable_partition_invariant detail ->
    nonempty "durable partition invariant detail" detail
  | Exact_flow_replayed (Some progress) -> validate_durable_progress progress
  | Exact_flow_replayed None -> Ok ()
  | Exact_flow_bookkeeping_failed { detail; progress }
  | Exact_completion_failed { detail; progress }
  | Unexpected_worker_failure { detail; progress } ->
    validate_classified_failure detail progress
  | Exact_execution_quarantined progress -> validate_durable_progress progress
;;

let advance_state partition state =
  if partition.state = state
  then Ok partition
  else
    let* generation = Generation.next partition.generation in
    Ok { partition with generation; state }
;;

(* [decide] runs under the partition mutation lock. It receives
   [missing_roots], which computes the roots [candidates] still lack in the
   locked view, and returns the rows to append with its own result. *)
let ensure_roots_under_lock ~base_path ~keeper_name ~candidates decide =
  (* Board reads take Eio mutexes. Observe pending comments in the caller's
     fiber, before [update] offloads its serialized filesystem transaction to
     a system thread. The transaction still rereads/validates its candidates. *)
  let visibility = Hashtbl.create (List.length candidates) in
  List.iter (fun (candidate : Candidate.candidate) ->
    match candidate.status with
    | Candidate.Pending _ ->
      Hashtbl.replace visibility candidate.candidate_id
        (candidate, Candidate.candidate_parent_visibility_filter candidate)
    | Candidate.Judged _ | Candidate.Judgment_failed _ | Candidate.Consumed _ -> ())
    candidates;
  update ~base_path ~keeper_name (fun view ->
    let missing_roots () =
      candidates
      |> List.sort compare_candidate
      |> List.fold_left
           (fun result (candidate : Candidate.candidate) ->
              let* roots = result in
              if not (String.equal candidate.keeper_name keeper_name)
              then Error "candidate Keeper differs from partition ledger Keeper"
              else
                let* () = valid_time "candidate recorded_at" candidate.recorded_at in
                let resolve_root () =
                  let* context_key = Candidate.Context_key.of_candidate candidate in
                  match Id_map.find_opt candidate.candidate_id view.live_candidate_owner with
                  | Some owner_id ->
                    (match Id_map.find_opt owner_id view.by_id with
                     | Some owner
                       when Candidate.Context_key.equal owner.context_key context_key ->
                       Ok roots
                     | Some owner ->
                       Error
                         (Printf.sprintf
                            "candidate %s authority differs from live partition %s"
                            candidate.candidate_id
                            owner.partition_id)
                     | None -> Error ("live owner index lost partition " ^ owner_id))
                  | None ->
                    let partition_id =
                      root_id ~keeper_name ~context_key ~candidate_id:candidate.candidate_id
                    in
                    (match Id_map.find_opt partition_id view.by_id with
                     | None ->
                       Ok
                         ({ partition_id
                          ; keeper_name
                          ; context_key
                          ; candidate_id = candidate.candidate_id
                          ; created_at = candidate.recorded_at
                          ; generation = Generation.initial
                          ; state = Ready
                          }
                          :: roots)
                     | Some historical
                       when String.equal historical.candidate_id candidate.candidate_id
                            && Candidate.Context_key.equal historical.context_key context_key ->
                       (* [candidate_id] is the stable typed Board-event identity and
                          [root_id] hashes it with this exact context. [recorded_at]
                          deliberately participates in neither identity. A compacted
                          candidate ledger can be reconstructed after its partition
                          has already settled, giving the same event a later
                          observation time. Requiring that volatile time here turned
                          the deterministic root into a collision with itself and
                          stopped the whole Keeper's attention worker. The only
                          root that is not live is [Settled], which records a
                          judgment and never opens again. *)
                       Ok roots
                     | Some _ -> Error ("partition identity collision: " ^ partition_id))
                in
                match candidate.status with
                (* A consumed candidate needs no root, and a failed one is
                   never walked again. *)
                | Candidate.Consumed _ | Candidate.Judgment_failed _ -> Ok roots
                | Candidate.Pending _ ->
                  let* observed = match Hashtbl.find_opt visibility candidate.candidate_id with
                    | Some (original, observed) when original = candidate -> Ok observed
                    | Some _ | None -> Error "Board attention candidate changed before root restoration"
                  in
                  (match observed with
                   | Ok Candidate.Keep_discoverable_comment -> resolve_root ()
                   | Ok Candidate.Skip_non_discoverable_comment -> Ok roots
                   | Error detail ->
                     Log.Keeper.warn ~keeper_name
                       "Board attention comment parent unavailable candidate=%s: %s"
                       candidate.candidate_id detail;
                     Ok roots)
                | Candidate.Judged _ -> resolve_root ())
           (Ok [])
      |> Result.map List.rev
    in
    decide ~missing_roots)
;;

let ensure_roots ~base_path ~keeper_name candidates =
  ensure_roots_under_lock ~base_path ~keeper_name ~candidates (fun ~missing_roots ->
    let* roots = missing_roots () in
    Ok (roots, List.length roots))
;;

type root_restoration =
  | Roots_ensured of int
  | Candidates_changed

let ensure_current_roots ~base_path ~keeper_name candidates =
  ensure_roots_under_lock ~base_path ~keeper_name ~candidates (fun ~missing_roots ->
    (* The partition mutation lock encloses this candidate read and the root
       append. Purge removes candidates before partitions: a stale request
       either finishes before partition purge or sees the missing candidate.
       Re-reading before taking the partition lock would leave that race open.
       The settled-receipt prune holds the same lock and drops a receipt only
       once its candidate is consumed or gone, so a candidate read here with
       the caller's value never had its receipt dropped. *)
    let* current = Candidate.load_candidates ~base_path ~keeper_name in
    if List.for_all (fun candidate -> List.mem candidate current) candidates
    then (
      let* roots = missing_roots () in
      Ok (roots, Roots_ensured (List.length roots)))
    else Ok ([], Candidates_changed))
;;

type settled_receipt_gate =
  | Keep_all_settled
  | Drop_unless_open of
      { open_candidates : Id_set.t (* candidate ids still non-terminal *)
      ; released_pending_roots : Id_set.t
          (* [Settled] root ids whose matching [(keeper_name, context_key,
             candidate_id)] candidate is [Pending] on the drain seam *)
      }

let settled_receipt_droppable gate (partition : t) =
  match gate with
  | Keep_all_settled -> false
  | Drop_unless_open { open_candidates; released_pending_roots } ->
    Id_set.mem partition.partition_id released_pending_roots
    || not (Id_set.mem partition.candidate_id open_candidates)
;;

let is_released_pending_root gate (partition : t) =
  match gate with
  | Keep_all_settled -> false
  | Drop_unless_open { released_pending_roots; _ } ->
    Id_set.mem partition.partition_id released_pending_roots
;;

(* #41422: a settled receipt is droppable unless its candidate is still
   non-terminal on the candidate ledger — Pending, Judged, or failed and not
   yet delivered.
   Such a candidate replayed later must still find the settled root instead of
   re-minting a Ready root and re-running the judgment. A Consumed candidate,
   or one already pruned from the candidate ledger by the cursor-gated
   cleanup, adds nothing durable to the receipt, so the receipt goes with it.
   An unreadable candidate ledger keeps every receipt: nothing here loses the
   durable judgment record. The caller holds the partition mutation lock.
   When [release_pending_mutual_pin] is set (only on the worker drain seam
   that prunes receipts before candidates), a [Settled] receipt whose matching
   [(keeper_name, context_key, candidate_id)] row is [Pending] is released so
   a pre-existing mutual pin cannot strand the candidate forever; [Judged] and
   [Judgment_failed] receipts remain protected, and any already-delivered
   [Relevant] event is deduplicated by the event queue's [event_id]. *)
let settled_receipt_gate ~release_pending_mutual_pin ~base_path ~keeper_name view =
  let has_settled =
    List.exists
      (fun (partition : t) ->
         match partition.state with
         | Settled _ -> true
         | Ready | Running _ | Completed _ | Failed _ | Blocked _ -> false)
      view
  in
  if not has_settled
  then
    Drop_unless_open
      { open_candidates = Id_set.empty; released_pending_roots = Id_set.empty }
  else
    match Candidate.load_candidates_with_rejections ~base_path ~keeper_name with
    | Error _ | Ok (_, _ :: _) ->
      (* Unreadable ledger, or rows the decoder refused: the hidden
         candidate may be non-terminal, so every receipt stays. *)
      Keep_all_settled
    | Ok (candidates, []) ->
      let open_candidates, released_pending_roots =
        List.fold_left
          (fun (open_candidates, released_pending_roots)
               (candidate : Candidate.candidate) ->
             match candidate.status with
             | Candidate.Consumed _ -> open_candidates, released_pending_roots
             | Candidate.Judged _ | Candidate.Judgment_failed _ ->
               Id_set.add candidate.candidate_id open_candidates, released_pending_roots
             | Candidate.Pending _ ->
               let open_candidates =
                 Id_set.add candidate.candidate_id open_candidates
               in
               let released_pending_roots =
                 if (not release_pending_mutual_pin)
                    || not (String.equal candidate.keeper_name keeper_name)
                 then released_pending_roots
                 else
                   match Candidate.Context_key.of_candidate candidate with
                   | Ok context_key ->
                     let partition_id =
                       root_id
                         ~keeper_name
                         ~context_key
                         ~candidate_id:candidate.candidate_id
                     in
                     Id_set.add partition_id released_pending_roots
                   | Error _ -> released_pending_roots
               in
               open_candidates, released_pending_roots)
          (Id_set.empty, Id_set.empty)
          candidates
      in
      Drop_unless_open { open_candidates; released_pending_roots }
;;

(* The rewrite that returns a Blocked root to Ready drops its reason and time
   from the ledger, so this line keeps them. *)
let log_released_blocked_root partition =
  match partition.state with
  | Blocked { reason; blocked_at } ->
    Log.Keeper.warn
      ~keeper_name:partition.keeper_name
      "board_attention_partition_released keeper=%s candidate=%s partition=%s blocked_at=%.3f reason=%s"
      partition.keeper_name
      partition.candidate_id
      partition.partition_id
      blocked_at
      (Yojson.Safe.to_string (blocked_reason_to_yojson reason))
  | Ready | Running _ | Completed _ | Failed _ | Settled _ -> ()
;;

let recover_for_process_start ~now ~base_path ~keeper_name =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let* () = valid_time "partition process-start recovery time" now in
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-process-start" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      mark_attempt ();
      match
        (* Process-start recovery only: a torn tail from a mid-append crash is
           truncated to the last complete row; general reads keep hard-failing. *)
        Fs_compat.recover_private_jsonl_durable_locked_result ledger_path
        |> snapshot_result ~ledger_path
      with
      | Error error -> Error error
      | Ok snapshot ->
        let* rows, confirmations = parse snapshot.bytes in
        let* current = apply_rows (empty_view snapshot.cursor) rows in
        let* () = validate_keeper_identity ~keeper_name current in
        let view = view_partitions current in
        let settled_receipt_gate =
          settled_receipt_gate
            ~release_pending_mutual_pin:false
            ~base_path
            ~keeper_name
            view
        in
        let* recovered, latest =
          view
          |> List.fold_left
               (fun result partition ->
                  let* recovered, latest = result in
                  match partition.state with
                  | Running _ | Blocked _ ->
                    (* Neither a restart that cut a run nor a record masc
                       could not write is a judgment about the candidate. The
                       judgment lane is a read-only model call and every
                       claim starts a fresh walk whose HTTP flows get their
                       own flow ids, so the next claim re-dispatches without
                       meeting the earlier attempt. The live ledger held 49
                       cut runs on 2026-09-26, each waiting for an operator
                       before this returned them, and 13 Blocked roots on
                       2026-12-23, each stopped by one refused ledger lock.
                       A root whose ledgers still disagree is Blocked again
                       by the next claim, without a model call. *)
                    let* released = advance_state partition Ready in
                    Ok (recovered + 1, released :: latest)
                  | Settled _ when settled_receipt_droppable settled_receipt_gate partition ->
                    (* The candidate ledger holds the terminal judgment or
                       no candidate at all, so the receipt adds nothing
                       durable. Keeping every settled receipt made the
                       partition ledger grow with consumed board events,
                       one row per judgment, for the keeper's whole life. *)
                    Ok (recovered, latest)
                  | Ready | Completed _ | Failed _ | Settled _ ->
                    Ok (recovered, partition :: latest))
               (Ok (0, []))
        in
        let latest = List.rev latest in
        let canonical = serialize latest ^ serialize_confirmations confirmations in
        if String.equal canonical snapshot.bytes
        then (
          Atomic.set entry.cached (Some current);
          Ok recovered)
        else
          (mark_attempt ();
           match
             Fs_compat.rewrite_private_jsonl_durable_locked_at_cursor_result
               ledger_path
               ~expected:snapshot.cursor
               canonical
             |> cursor_result ~ledger_path
           with
           | Error error -> Error error
           | Ok cursor ->
             List.iter log_released_blocked_root view;
             let* compacted = apply_rows (empty_view cursor) latest in
             Atomic.set entry.cached (Some compacted);
             Ok recovered)))
  )
;;

(* Caller holds [entry.mutation_mutex]. Returns the number of dropped receipts
   and the candidate id of every partition row that remains on disk (including
   any unpruned [Settled] receipt). *)
let prune_settled_receipts_locked
      ~release_pending_mutual_pin
      ~mark_attempt
      ~entry
      ~ledger_path
      ~base_path
      ~keeper_name
  =
  let* cached = read_view_blocking ledger_path in
  let* () = validate_keeper_identity ~keeper_name cached in
  let any_settled =
    Id_map.exists
      (fun _ (partition : t) ->
         match partition.state with
         | Settled _ -> true
         | Ready | Running _ | Completed _ | Failed _ | Blocked _ -> false)
      cached.by_id
  in
  if not any_settled
  then
    Ok
      ( 0
      , Id_map.fold
          (fun _ (partition : t) ids -> partition.candidate_id :: ids)
          cached.by_id
          [] )
  else
    (* The rewrite must carry every row and confirmation, so it reads the
       whole ledger rather than the cached view. *)
    match
      Fs_compat.read_private_jsonl_durable_locked_result ledger_path ~after:None
      |> snapshot_result ~ledger_path
    with
    | Error error -> Error error
    | Ok snapshot ->
      let* rows, confirmations = parse snapshot.bytes in
      let* current = apply_rows (empty_view snapshot.cursor) rows in
      let* () = validate_keeper_identity ~keeper_name current in
      let view = view_partitions current in
      let gate =
        settled_receipt_gate
          ~release_pending_mutual_pin
          ~base_path
          ~keeper_name
          view
      in
      let kept_rev, released_pending_rev =
        List.fold_left
          (fun (kept, released_pending) (partition : t) ->
             match partition.state with
             | Settled { settled_at }
               when settled_receipt_droppable gate partition ->
               let released_pending =
                 if is_released_pending_root gate partition
                 then
                   (partition.partition_id, partition.candidate_id, settled_at)
                   :: released_pending
                 else released_pending
               in
               kept, released_pending
             | Settled _ | Ready | Running _ | Completed _ | Failed _ | Blocked _ ->
               partition :: kept, released_pending)
          ([], [])
          view
      in
      let kept = List.rev kept_rev in
      let released_pending = List.rev released_pending_rev in
      let surviving_ids =
        List.map (fun (partition : t) -> partition.candidate_id) kept
      in
      let removed = List.length view - List.length kept in
      if removed = 0
      then (
        Atomic.set entry.cached (Some current);
        Ok (0, surviving_ids))
      else (
        mark_attempt ();
        match
          Fs_compat.rewrite_private_jsonl_durable_locked_at_cursor_result
            ledger_path
            ~expected:snapshot.cursor
            (serialize kept ^ serialize_confirmations confirmations)
          |> cursor_result ~ledger_path
        with
        | Error error ->
          Atomic.set entry.cached None;
          Error error
        | Ok cursor ->
          let* compacted = apply_rows (empty_view cursor) kept in
          Atomic.set entry.cached (Some compacted);
          List.iter
            (fun (partition_id, candidate_id, settled_at) ->
               Log.Keeper.warn
                 ~keeper_name
                 "board_attention_settled_receipt_released_for_pending keeper=%s partition=%s candidate=%s settled_at=%.6f"
                 keeper_name
                 partition_id
                 candidate_id
                 settled_at)
            released_pending;
          Ok (removed, surviving_ids))
;;

(* Startup recovery is not the only place a settled receipt can go: a Keeper
   that stays up drains for its whole run, and each judgment it settles would
   otherwise leave one row until the next restart. This applies the same gate
   on a drain, without releasing [Running] roots, which only a restart cuts. *)
let prune_settled_receipts ~base_path ~keeper_name =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-settled-prune" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      Result.map
        fst
        (prune_settled_receipts_locked
           ~release_pending_mutual_pin:false
           ~mark_attempt
           ~entry
           ~ledger_path
           ~base_path
           ~keeper_name)))
  )
;;

(* Hold [entry.mutation_mutex] across both prunes (lock order: partition then
   candidate, matching [ensure_current_roots]). Dropping [Settled] receipts
   first while retaining every surviving partition row's candidate ensures a
   [Consumed] row is never removed while its [Settled] receipt remains on disk,
   so a late [Candidate.record] cannot re-insert [Pending] into a mutual pin. *)
let prune_settled_and_consumed_behind_cursor ~base_path ~keeper_name cursor =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-and-candidate-prune" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      let* receipts_removed, surviving_candidate_ids =
        prune_settled_receipts_locked
          ~release_pending_mutual_pin:true
          ~mark_attempt
          ~entry
          ~ledger_path
          ~base_path
          ~keeper_name
      in
      let candidate_result =
        Candidate.prune_consumed_behind_cursor
          ~base_path
          ~keeper_name
          ~open_partition_candidates:surviving_candidate_ids
          cursor
      in
      Ok (receipts_removed, candidate_result)))
  )
;;

type claim_error =
  | Claim_not_written of string
  | Claim_may_be_written of string

let claim_error_to_string = function
  | Claim_not_written detail | Claim_may_be_written detail -> detail
;;

let claim_not_written result =
  Result.map_error (fun detail -> Claim_not_written detail) result
;;

let claim_ready_exact
      ~now
      ~worker_epoch
      ~base_path
      ~keeper_name
      ~partition_id
      ~generation
  =
  Keeper_board_attention_change.with_attempt ~base_path ~keeper_name
    ~source:Keeper_board_attention_change.Partition (fun mark_attempt ->
  let* () = claim_not_written (valid_time "partition claim time" now) in
  let* () = claim_not_written (nonempty "partition claim id" partition_id) in
  let ledger_path = path ~base_path ~keeper_name in
  run_blocking "board-attention-partition-exact-claim" (fun () ->
    let entry = cache_entry ledger_path in
    Stdlib.Mutex.protect entry.mutation_mutex (fun () ->
      let* view = claim_not_written (read_view_blocking ledger_path) in
      let* () = claim_not_written (validate_keeper_identity ~keeper_name view) in
      match Id_map.find_opt partition_id view.by_id with
      | None -> Ok None
      | Some selected when Generation.equal selected.generation generation ->
        (match selected.state with
         | Ready ->
           let* claimed =
             advance_state
               selected
               (Running { worker_epoch; started_at = now; progress = Unbound })
             |> claim_not_written
           in
           let* updated = claim_not_written (apply_rows view [ claimed ]) in
           let suffix = serialize [ claimed ] in
           (mark_attempt ();
            match
              Fs_compat.append_private_jsonl_durable_locked_at_cursor_result
                ledger_path
                ~expected:view.cursor
                suffix
            with
            | Error (Fs_compat.Cursor_mismatch _) ->
              Atomic.set entry.cached None;
              Ok None
            | Error (Fs_compat.Stable_lock_contended _ as error) ->
              Error (Claim_not_written (store_error error))
            | (Error
                 ( Fs_compat.Transaction_content_changed _
                 | Fs_compat.Invalid_transaction_suffix
                 | Fs_compat.Unexpected_stable_lock_permissions _
                 | Fs_compat.Invalid_stable_lock_state _
                 | Fs_compat.Unexpected_transaction_file_kind _
                 | Fs_compat.Ambiguous_transaction_file_identity _
                 | Fs_compat.Transaction_path_binding_changed _
                 | Fs_compat.Incomplete_transaction_tail _
                 | Fs_compat.Private_jsonl_operation_failed _
                 | Fs_compat.Rewrite_stage_failed _
                 | Fs_compat.Rewrite_published_durability_unknown _
                 | Fs_compat.Transaction_settlement_failed _
                 | Fs_compat.Transaction_append_failed _ )
              | Ok _) as append_result ->
              let* cursor =
                cursor_result ~ledger_path append_result
                |> Result.map_error (fun detail -> Claim_may_be_written detail)
              in
              Atomic.set entry.cached (Some { updated with cursor });
              Ok (Some claimed))
         | Running _ | Completed _ | Failed _ | Settled _ | Blocked _ -> Ok None)
      | Some _ -> Ok None))
  )
;;

let transition_running_exact ~base_path ~partition ~worker_epoch decide =
  let* (partition, changed), write_outcome =
    update_exact ~base_path ~keeper_name:partition.keeper_name (fun view ->
      match Id_map.find_opt partition.partition_id view.by_id with
      | None -> Error ("Board attention partition not found: " ^ partition.partition_id)
      | Some current ->
        (match current.state with
         | Running running when Worker_epoch.equal running.worker_epoch worker_epoch ->
           let* state = decide running in
           let* updated = advance_state current state in
           Ok ([ updated ], (updated, updated <> current))
         | Running running ->
           Error
             (Printf.sprintf
                "partition %s is owned by worker %s"
                partition.partition_id
                (Worker_epoch.to_string running.worker_epoch))
         | Ready | Completed _ | Failed _ | Settled _ | Blocked _ ->
           Error ("partition is not Running: " ^ partition.partition_id)))
  in
  Ok { partition; changed; write_outcome }
;;

let bind_visit ~worker_epoch ~base_path ~partition visit =
  let* () = validate_visit visit in
  transition_running_exact
    ~base_path
    ~partition
    ~worker_epoch
    (fun running ->
      match running.progress with
      | Unbound ->
        Ok (Running { running with progress = Bound visit })
      | Bound current when visit_equal current visit ->
        Ok (Running running)
      | Bound _ ->
        Error "bind conflicts with the durable bound visit; the walk records its move first"
      | Advancing { next; last_bound = _ } when slot_equal next (slot_of_visit visit) ->
        Ok (Running { running with progress = Bound visit })
      | Advancing _ ->
        Error "bind names another slot than the durable move")
;;

let record_advance ~worker_epoch ~base_path ~partition ~left ~next =
  let* () = validate_slot left in
  let* () = validate_slot next in
  if slot_equal left next
  then Error "a move must name another slot than the one it left"
  else
    transition_running_exact
      ~base_path
      ~partition
      ~worker_epoch
      (fun running ->
        match running.progress with
        | Unbound ->
          Ok (Running { running with progress = Advancing { last_bound = None; next } })
        | Bound visit when slot_equal (slot_of_visit visit) left ->
          Ok
            (Running { running with progress = Advancing { last_bound = Some visit; next } })
        | Bound _ -> Error "a move leaves another slot than the durable bound visit"
        | Advancing { last_bound; next = named } when slot_equal named left ->
          Ok (Running { running with progress = Advancing { last_bound; next } })
        | Advancing _ -> Error "a move leaves another slot than the durable move named")
;;

let validate_completion ~now ~(partition : t) ~(item : completed_item) =
  let* () = valid_time "partition completion time" now in
  let* () = validate_judgment item.judgment in
  if not (String.equal item.candidate_id partition.candidate_id)
  then Error "partition completion candidate identity mismatch"
  else Ok ()
;;

let complete ~now ~worker_epoch ~base_path ~partition ~item =
  let* () = validate_completion ~now ~partition ~item in
  transition_running_exact
    ~base_path
    ~partition
    ~worker_epoch
    (fun running ->
      match running.progress, item.judgment.source with
      (* A vendor answer comes before the walk binds any slot. *)
      | Unbound, Candidate.Vendor_system_one _ -> Ok (Completed { item; completed_at = now })
      | Unbound, (Candidate.Exact_attempt _ | Candidate.Cli_lane_slot) ->
        Error "a slot's answer completes only from the durable visit of that slot"
      | ( Bound _
        , (Candidate.Exact_attempt _ | Candidate.Cli_lane_slot | Candidate.Vendor_system_one _) ) ->
        if legal_completion running.progress item.judgment
        then Ok (Completed { item; completed_at = now })
        else Error "judgment differs from the durable bound visit"
      | ( Advancing _
        , (Candidate.Exact_attempt _ | Candidate.Cli_lane_slot | Candidate.Vendor_system_one _) ) ->
        Error "partition completion cannot bypass pending advancement")
;;

let complete_existing_judgment ~now ~worker_epoch ~base_path ~partition ~item =
  let* () = validate_completion ~now ~partition ~item in
  transition_running_exact
    ~base_path
    ~partition
    ~worker_epoch
    (fun running ->
      match running.progress with
      | Unbound -> Ok (Completed { item; completed_at = now })
      | Bound _ ->
        Error "existing judgment completion cannot bypass a durable exact binding"
      | Advancing _ ->
        Error "existing judgment completion cannot bypass pending advancement")
;;

let confirm_completed ~base_path ~(partition : t) =
  match partition.state with
  | Completed { item; completed_at } ->
    let* () = validate_completion ~now:completed_at ~partition ~item in
    let* (confirmed, changed), write_outcome =
      update_exact ~base_path ~keeper_name:partition.keeper_name (fun view ->
        match Id_map.find_opt partition.partition_id view.by_id with
        | None ->
          Error ("Board attention partition not found: " ^ partition.partition_id)
        | Some ({ state = Completed _; _ } as current)
          when current = partition -> Ok ([ current ], (current, false))
        | Some { state = Completed _; _ } ->
          Error
            ("completed partition item conflicts with durable state: "
             ^ partition.partition_id)
        | Some { state = Ready | Running _ | Failed _ | Settled _ | Blocked _; _ } ->
          Error ("partition is not Completed: " ^ partition.partition_id))
    in
    Ok { partition = confirmed; changed; write_outcome }
  | Ready | Running _ | Failed _ | Settled _ | Blocked _ ->
    Error ("partition is not Completed: " ^ partition.partition_id)
;;

let block ~now ~worker_epoch ~base_path ~partition reason =
  let* () = valid_time "partition block time" now in
  let* () = validate_blocked_reason reason in
  transition_running_exact
    ~base_path
    ~partition
    ~worker_epoch
    (fun _ -> Ok (Blocked { reason; blocked_at = now }))
;;

let fail ~now ~worker_epoch ~base_path ~partition =
  let* () = valid_time "partition failure time" now in
  transition_running_exact
    ~base_path
    ~partition
    ~worker_epoch
    (fun running ->
      Ok (Failed { last_visit = last_bound running.progress; failed_at = now }))
;;

let defer ~worker_epoch ~base_path ~partition =
  transition_running_exact
    ~base_path
    ~partition
    ~worker_epoch
    (fun (_ : running_state) -> Ok Ready)
;;

let confirm_blocked ~base_path ~(partition : t) =
  match partition.state with
  | Blocked { reason; blocked_at } ->
    let* () = valid_time "partition block time" blocked_at in
    let* () = validate_blocked_reason reason in
    let* (confirmed, changed), write_outcome =
      update_exact ~base_path ~keeper_name:partition.keeper_name (fun view ->
        match Id_map.find_opt partition.partition_id view.by_id with
        | None ->
          Error ("Board attention partition not found: " ^ partition.partition_id)
        | Some ({ state = Blocked _; _ } as durable)
          when durable = partition ->
          Ok ([ durable ], (durable, false))
        | Some { state = Blocked _; _ } ->
          Error
            ("blocked partition generation conflicts with durable state: "
             ^ partition.partition_id)
        | Some
            { state = Ready | Running _ | Completed _ | Failed _ | Settled _; _ } ->
          Error ("partition is not Blocked: " ^ partition.partition_id))
    in
    Ok { partition = confirmed; changed; write_outcome }
  | Ready | Running _ | Completed _ | Failed _ | Settled _ ->
    Error ("partition is not Blocked: " ^ partition.partition_id)
;;

let confirm_failed ~base_path ~(partition : t) =
  match partition.state with
  | Failed { last_visit = _; failed_at } ->
    let* () = valid_time "partition failure time" failed_at in
    let* (confirmed, changed), write_outcome =
      update_exact ~base_path ~keeper_name:partition.keeper_name (fun view ->
        match Id_map.find_opt partition.partition_id view.by_id with
        | None ->
          Error ("Board attention partition not found: " ^ partition.partition_id)
        | Some ({ state = Failed _; _ } as durable)
          when durable = partition ->
          Ok ([ durable ], (durable, false))
        | Some { state = Failed _; _ } ->
          Error
            ("failed partition generation conflicts with durable state: "
             ^ partition.partition_id)
        | Some
            { state = Ready | Running _ | Completed _ | Settled _ | Blocked _; _ } ->
          Error ("partition is not Failed: " ^ partition.partition_id))
    in
    Ok { partition = confirmed; changed; write_outcome }
  | Ready | Running _ | Completed _ | Settled _ | Blocked _ ->
    Error ("partition is not Failed: " ^ partition.partition_id)
;;

let confirm_ready ~base_path ~(partition : t) =
  match partition.state with
  | Ready ->
    let* (confirmed, changed), write_outcome =
      update_exact
        ~ready_confirmation:partition
        ~base_path
        ~keeper_name:partition.keeper_name
        (fun view ->
        match Id_map.find_opt partition.partition_id view.by_id with
        | None ->
          Error ("Board attention partition not found: " ^ partition.partition_id)
        | Some current when current = partition ->
          Ok ([ current ], (current, false))
        | Some { state = Ready; _ } ->
          Error
            ("ready partition identity changed before fsync confirmation: "
             ^ partition.partition_id)
        | Some { state = Blocked _ | Running _ | Completed _ | Failed _
               | Settled _; _ } ->
          Error
            ("partition advanced before Ready fsync confirmation: "
             ^ partition.partition_id))
    in
    Ok { partition = confirmed; changed; write_outcome }
  | Blocked _ | Running _ | Completed _ | Failed _ | Settled _ ->
    Error ("partition is not Ready: " ^ partition.partition_id)
;;

let completed ~base_path ~keeper_name =
  let* view = read_view (path ~base_path ~keeper_name) in
  let* () = validate_keeper_identity ~keeper_name view in
  Id_set.fold
    (fun partition_id result ->
       let* completed = result in
       match Id_map.find_opt partition_id view.by_id with
       | Some partition -> Ok (partition :: completed)
       | None -> Error ("completed index lost partition " ^ partition_id))
    view.completed
    (Ok [])
  |> Result.map (List.sort compare_partition)
;;

let settle ~now ~base_path ~partition =
  let* () = valid_time "partition settlement time" now in
  update ~base_path ~keeper_name:partition.keeper_name (fun view ->
    match Id_map.find_opt partition.partition_id view.by_id with
    | None -> Error ("partition settlement target not found: " ^ partition.partition_id)
    | Some ({ state = Settled _; _ } as current) -> Ok ([], current)
    | Some ({ state = Completed _; _ } as current) ->
      let* settled = advance_state current (Settled { settled_at = now }) in
      Ok ([ settled ], settled)
    | Some ({ state = Ready | Running _ | Failed _ | Blocked _; _ } as current) ->
      Error ("only a Completed partition can settle: " ^ current.partition_id))
;;

(* The candidate is the proof the failure was delivered: it consumed the
   failure of exactly this root, at the generation the root failed with. *)
let settle_failed ~now ~base_path ~partition (consumed : Candidate.candidate) =
  let* () = valid_time "partition settlement time" now in
  let* failure =
    match consumed.status with
    | Candidate.Consumed { resolution = Candidate.Failed_and_delivered { failure; _ }; _ }
      when String.equal consumed.candidate_id partition.candidate_id
           && String.equal failure.partition_id partition.partition_id -> Ok failure
    | Candidate.Pending _
    | Candidate.Judged _
    | Candidate.Judgment_failed _
    | Candidate.Consumed
        { resolution = Candidate.Failed_and_delivered _ | Candidate.Judged_and_delivered _
        ; _
        } ->
      Error
        ("a Failed partition settles only after its candidate consumed its failure: "
         ^ partition.partition_id)
  in
  update ~base_path ~keeper_name:partition.keeper_name (fun view ->
    match Id_map.find_opt partition.partition_id view.by_id with
    | None -> Error ("partition settlement target not found: " ^ partition.partition_id)
    | Some ({ state = Settled _; _ } as current) -> Ok ([], current)
    | Some ({ state = Failed _; _ } as current)
      when Generation.equal current.generation failure.partition_generation ->
      let* settled = advance_state current (Settled { settled_at = now }) in
      Ok ([ settled ], settled)
    | Some ({ state = Failed _; _ } as current) ->
      Error
        ("the consumed failure names another generation of partition "
         ^ current.partition_id)
    | Some ({ state = Ready | Running _ | Completed _ | Blocked _; _ } as current) ->
      Error ("only a Failed partition settles a consumed failure: " ^ current.partition_id))
;;

let ledger_path = path
;;

(* For [Heap_roots]: walk the table under its own lock, so the diagnostic
   never counts a bucket array another domain is resizing. Never called from
   inside this module's critical sections; the lock is not reentrant. *)
let heap_root walk = Stdlib.Mutex.protect cache_registry_mutex (fun () -> walk (Obj.repr cache_registry))
