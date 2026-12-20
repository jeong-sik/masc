module Json = struct
  let object_fields = function
    | `Assoc fields -> Ok fields
    | json ->
      Error
        (Printf.sprintf
           "expected object, got %s"
           (Yojson.Safe.to_string json))
  ;;

  let exact_fields ~required ?(optional = []) fields =
    let expected = List.sort_uniq String.compare (required @ optional) in
    let actual = List.map fst fields in
    let unique_actual = List.sort_uniq String.compare actual in
    let missing = List.filter (fun key -> not (List.mem key unique_actual)) required in
    let unknown = List.filter (fun key -> not (List.mem key expected)) unique_actual in
    let duplicate_count = List.length actual - List.length unique_actual in
    match missing, unknown, duplicate_count with
    | [], [], 0 -> Ok ()
    | _ ->
      Error
        (Printf.sprintf
           "object fields mismatch (missing=[%s], unknown=[%s], duplicates=%d)"
           (String.concat "," missing)
           (String.concat "," unknown)
           duplicate_count)
  ;;

  let field name fields =
    match List.assoc_opt name fields with
    | Some json -> Ok json
    | None -> Error (Printf.sprintf "missing field %s" name)
  ;;

  let string_field name fields =
    match field name fields with
    | Error _ as error -> error
    | Ok (`String value) -> Ok value
    | Ok json ->
      Error
        (Printf.sprintf
           "field %s expected string, got %s"
           name
           (Yojson.Safe.to_string json))
  ;;

  let float_field name fields =
    match field name fields with
    | Error _ as error -> error
    | Ok (`Float value) -> Ok value
    | Ok (`Int value) -> Ok (float_of_int value)
    | Ok json ->
      Error
        (Printf.sprintf
           "field %s expected float, got %s"
           name
           (Yojson.Safe.to_string json))
  ;;

  let optional_string_field name fields =
    match List.assoc_opt name fields with
    | None -> Ok None
    | Some (`String value) -> Ok (Some value)
    | Some json ->
      Error
        (Printf.sprintf
           "field %s expected string when present, got %s"
           name
           (Yojson.Safe.to_string json))
  ;;

  let optional_string_list_field name fields =
    let expected_list json =
      Error
        (Printf.sprintf
           "field %s expected a list of strings when present, got %s"
           name
           (Yojson.Safe.to_string json))
    in
    match List.assoc_opt name fields with
    | None -> Ok None
    | Some (`List items as json) ->
      let rec strings acc = function
        | [] -> Ok (Some (List.rev acc))
        | `String value :: rest -> strings (value :: acc) rest
        | _ :: _ -> expected_list json
      in
      strings [] items
    | Some json -> expected_list json
  ;;
end

module type Payload = sig
  type registration
  type completion

  val name : string
  val registration_to_yojson : registration -> Yojson.Safe.t
  val registration_of_yojson : Yojson.Safe.t -> (registration, string) result
  val retired_registration_of_yojson : Yojson.Safe.t -> (string option, string) result
  val completion_to_yojson : completion -> Yojson.Safe.t
  val completion_of_yojson : Yojson.Safe.t -> (completion, string) result

  (* The value with any heavy payload dropped, for the copy the store keeps.
     Identity where rows are small. *)
  val shed_registration : registration -> registration
  val shed_completion : completion -> completion
  val running_noun : string
  val restart_reason : string
  val replayed_running_completion
    : (started_at:float -> registration -> completion) option
  val completed_retention : [ `All | `Latest of int ]
  val retention_group : (registration -> string) option
end

module Observer = struct
  type t = (unit -> unit) Atomic.t

  let make () : t = Atomic.make (fun () -> ())

  (* A change notification is a latency hint, not a delivery contract: the
     durable append already happened, so an observer failure is logged, never
     propagated. Cancellation is the one exception — an observer that dies to
     cancellation must not swallow it. *)
  let notify t ~on_failure =
    try (Atomic.get t) () with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | exn -> on_failure exn
  ;;
end

type persistence_state =
  | Not_persisted
  | Durability_unknown

type persistence_failure =
  { detail : string
  ; state : persistence_state
  }

type replay_report =
  { lines_read : int
  ; malformed_lines : int
  ; retired_registrations : int
  ; retired_completions : int
  ; dropped_running : int
  ; reached_end : bool
  }

type replay_status =
  | Not_replayed
  | Log_absent
  | Replayed of replay_report

type cut_report =
  { lines_read : int
  ; malformed_lines : int
  ; retired_registrations : int
  ; retired_completions : int
  ; retained_entries : int
  ; reached_end : bool
  ; rewritten : bool
  }

type live_compaction_result =
  | Compacted
  | Nothing_to_compact
  | Skipped_volatile
  | Skipped_retained_history
  | Skipped_unbounded_retention
  | Skipped_incomplete_startup of replay_report
  | Skipped_unterminated_tail
  | Skipped_malformed of string
  | Compaction_failed of
      { rewritten : bool
      ; detail : string
      }

module Make (Payload : Payload) = struct
  type status =
    | Running
    | Completed of Payload.completion

  type entry =
    { id : string
    ; started_at : float
    ; registration : Payload.registration
    ; status : status
    }

  module Id_map = Map.Make (String)
  module Group_map = Map.Make (String)

  (* Total newest-first order over retained entries: newest [started_at] first,
     breaking equal-timestamp ties by descending monotonic [seq] (matching
     stable prepend-then-sort recency) and then descending [id]. *)
  module Entry_order = struct
    type t =
      { started_at : float
      ; seq : int
      ; id : string
      }

    let compare left right =
      match Float.compare right.started_at left.started_at with
      | 0 ->
        (match Int.compare right.seq left.seq with
         | 0 -> String.compare right.id left.id
         | order -> order)
      | order -> order
    ;;
  end

  module Ordered_map = Map.Make (Entry_order)

  type stored_entry =
    { entry : entry
    ; key : Entry_order.t
    ; group : string option
    ; payload_shed : bool
    }

  type snapshot =
    { by_id : stored_entry Id_map.t
    ; completed_groups : stored_entry Ordered_map.t Group_map.t
    ; all_ordered : entry Ordered_map.t
    ; next_seq : int
    ; cached_list : entry list option Atomic.t
    }

  type mutation_delta =
    { updated : entry option
    ; evicted : string list
    }

  type observer_index = { device:int; inode:int; boundary:int; modified:float; changed:float;
    line_no:int; rows:entry Id_map.t; retired:unit Id_map.t }

  type t =
    { state : snapshot Atomic.t
    ; path : string option
    ; mutation_mutex : Cross_context_mutex.t
    ; replay_status : replay_status
    ; retired_ids : string list
    ; retain_completed_history : bool
    ; mutable observer_index : observer_index option
    }

  type event =
    | Register of
        { id : string
        ; started_at : float
        ; registration : Payload.registration
        }
    | Complete of
        { id : string
        ; completion : Payload.completion
        }

  type parsed_event =
    | Live of event
    | Retired_register of
        { id : string
        ; started_at : float
        ; reason : string
        }

  module Row_map = Map.Make (Int)

  (* Positions count the nonblank rows visited by [fold_appended_lines], not
     bytes: blank lines advance its byte boundary without invoking the fold. *)
  type event_rows =
    { registration_row : int
    ; completion_row : int option
    }

  type replay_snapshot =
    { retained_snapshot : snapshot
    ; retained_entries : entry list
    ; rows : event_rows Id_map.t
    ; retired_rows : int list
    ; retired_ids : string list
    ; malformed : string list
    ; retired_registrations : int
    ; retired_completions : int
    ; reached_end : bool
    ; boundary : int
    ; lines_read : int
    ; dropped_running : int
    }

  type retained_row =
    | Original_event
    | Registration_with_restart of event

  let ( let* ) = Result.bind
  let max_completed_retained =
    match Payload.completed_retention with
    | `Latest count when count > 0 -> count
    | `Latest count ->
      invalid_arg
        (Printf.sprintf "%s completed retention must be positive, got %d" Payload.name count)
    | `All -> max_int
  ;;

  let is_running entry =
    match entry.status with
    | Running -> true
    | Completed _ -> false
  ;;

  let empty_snapshot =
    { by_id = Id_map.empty
    ; completed_groups = Group_map.empty
    ; all_ordered = Ordered_map.empty
    ; next_seq = 0
    ; cached_list = Atomic.make (Some [])
    }
  ;;

  let group_key_of registration =
    match Payload.retention_group with
    | None -> ""
    | Some group_of -> group_of registration
  ;;

  let remove_from_completed_groups completed_groups grp key =
    match Group_map.find_opt grp completed_groups with
    | None -> completed_groups
    | Some group_map ->
      let group_map = Ordered_map.remove key group_map in
      if Ordered_map.is_empty group_map
      then Group_map.remove grp completed_groups
      else Group_map.add grp group_map completed_groups
  ;;

  let remove_existing_id snap id =
    match Id_map.find_opt id snap.by_id with
    | None -> snap
    | Some prev ->
      let completed_groups =
        match prev.group with
        | None -> snap.completed_groups
        | Some grp -> remove_from_completed_groups snap.completed_groups grp prev.key
      in
      { by_id = Id_map.remove id snap.by_id
      ; completed_groups
      ; all_ordered = Ordered_map.remove prev.key snap.all_ordered
      ; next_seq = snap.next_seq
      ; cached_list = Atomic.make None
      }
  ;;

  let upsert_snapshot ~enforce_retention ?(preserve_seq = false) ~payload_shed snap entry =
    let prev_seq =
      if preserve_seq
      then Option.map (fun stored -> stored.key.seq) (Id_map.find_opt entry.id snap.by_id)
      else None
    in
    let base = remove_existing_id snap entry.id in
    let seq, next_seq =
      match prev_seq with
      | Some prev_seq -> prev_seq, base.next_seq
      | None -> base.next_seq, base.next_seq + 1
    in
    let key = { Entry_order.started_at = entry.started_at; seq; id = entry.id } in
    if is_running entry
    then (
      let stored = { entry; key; group = None; payload_shed } in
      let next =
        { by_id = Id_map.add entry.id stored base.by_id
        ; completed_groups = base.completed_groups
        ; all_ordered = Ordered_map.add key entry base.all_ordered
        ; next_seq
        ; cached_list = Atomic.make None
        }
      in
      next, { updated = Some entry; evicted = [] })
    else (
      let grp = group_key_of entry.registration in
      let stored = { entry; key; group = Some grp; payload_shed } in
      let by_id = Id_map.add entry.id stored base.by_id in
      let all_ordered = Ordered_map.add key entry base.all_ordered in
      let group_map =
        Group_map.find_opt grp base.completed_groups
        |> Option.value ~default:Ordered_map.empty
        |> Ordered_map.add key stored
      in
      let rec evict_excess by_id all_ordered group_map evicted =
        match enforce_retention, Payload.completed_retention with
        | false, _ | true, `All -> by_id, all_ordered, group_map, evicted
        | true, `Latest limit ->
          if Ordered_map.cardinal group_map <= limit
          then by_id, all_ordered, group_map, evicted
          else (
            (* [Ordered_map] is newest-first, so [max_binding] is the oldest entry. *)
            let oldest_key, oldest_stored = Ordered_map.max_binding group_map in
            let group_map = Ordered_map.remove oldest_key group_map in
            let by_id = Id_map.remove oldest_stored.entry.id by_id in
            let all_ordered = Ordered_map.remove oldest_key all_ordered in
            evict_excess by_id all_ordered group_map (oldest_stored.entry.id :: evicted))
      in
      let by_id, all_ordered, group_map, evicted_rev =
        evict_excess by_id all_ordered group_map []
      in
      let evicted = List.rev evicted_rev in
      let completed_groups =
        if Ordered_map.is_empty group_map
        then Group_map.remove grp base.completed_groups
        else Group_map.add grp group_map base.completed_groups
      in
      let updated =
        if Id_map.mem entry.id by_id then Some entry else None
      in
      let next =
        { by_id
        ; completed_groups
        ; all_ordered
        ; next_seq
        ; cached_list = Atomic.make None
        }
      in
      next, { updated; evicted })
  ;;

  let prune_all_groups snap =
    match Payload.completed_retention with
    | `All -> snap
    | `Latest limit ->
      let rec evict_group by_id all_ordered group_map =
        if Ordered_map.cardinal group_map <= limit
        then by_id, all_ordered, group_map
        else (
          let oldest_key, oldest_stored = Ordered_map.max_binding group_map in
          let group_map = Ordered_map.remove oldest_key group_map in
          let by_id = Id_map.remove oldest_stored.entry.id by_id in
          let all_ordered = Ordered_map.remove oldest_key all_ordered in
          evict_group by_id all_ordered group_map)
      in
      let by_id, all_ordered, completed_groups, changed =
        Group_map.fold
          (fun grp group_map (by_id, all_ordered, completed_groups, changed) ->
             if Ordered_map.cardinal group_map <= limit
             then by_id, all_ordered, Group_map.add grp group_map completed_groups, changed
             else (
               let by_id, all_ordered, group_map = evict_group by_id all_ordered group_map in
               let completed_groups =
                 if Ordered_map.is_empty group_map
                 then completed_groups
                 else Group_map.add grp group_map completed_groups
               in
               by_id, all_ordered, completed_groups, true))
          snap.completed_groups
          (snap.by_id, snap.all_ordered, Group_map.empty, false)
      in
      if not changed
      then snap
      else
        { by_id
        ; completed_groups
        ; all_ordered
        ; next_seq = snap.next_seq
        ; cached_list = Atomic.make None
        }
  ;;

  let entries_of_snapshot snap =
    match Atomic.get snap.cached_list with
    | Some entries -> entries
    | None ->
      let entries =
        Ordered_map.fold (fun _key entry acc -> entry :: acc) snap.all_ordered []
        |> List.rev
      in
      Atomic.set snap.cached_list (Some entries);
      entries
  ;;

  let create ?path () =
    { state = Atomic.make empty_snapshot
    ; path
    ; mutation_mutex = Cross_context_mutex.create ()
    ; observer_index = None
    ; replay_status = Not_replayed
    ; retired_ids = []
    ; retain_completed_history = false
    }

  let replay_status t = t.replay_status
  let retired_ids (t : t) = t.retired_ids

  let event_to_yojson = function
    | Register { id; started_at; registration } ->
      `Assoc
        [ "event", `String "register"
        ; "id", `String id
        ; "started_at", `Float started_at
        ; "registration", Payload.registration_to_yojson registration
        ]
    | Complete { id; completion } ->
      `Assoc
        [ "event", `String "complete"
        ; "id", `String id
        ; "completion", Payload.completion_to_yojson completion
        ]
  ;;

  let event_of_yojson json =
    let* fields = Json.object_fields json in
    let* event = Json.string_field "event" fields in
    match event with
    | "register" ->
      let* () =
        Json.exact_fields
          ~required:[ "event"; "id"; "started_at"; "registration" ]
          fields
      in
      let* id = Json.string_field "id" fields in
      let* started_at = Json.float_field "started_at" fields in
      let* registration_json =
        match List.assoc_opt "registration" fields with
        | Some value -> Ok value
        | None -> Error "missing field registration"
      in
      let* registration = Payload.registration_of_yojson registration_json in
      Ok (Register { id; started_at; registration })
    | "complete" ->
      let* () =
        Json.exact_fields ~required:[ "event"; "id"; "completion" ] fields
      in
      let* id = Json.string_field "id" fields in
      let* completion_json =
        match List.assoc_opt "completion" fields with
        | Some value -> Ok value
        | None -> Error "missing field completion"
      in
      let* completion = Payload.completion_of_yojson completion_json in
      Ok (Complete { id; completion })
    | label -> Error (Printf.sprintf "unknown %s event %S" Payload.name label)
  ;;

  let parsed_event_of_yojson json =
    let* fields = Json.object_fields json in
    let* event = Json.string_field "event" fields in
    match event with
    | "register" ->
      let* () =
        Json.exact_fields
          ~required:[ "event"; "id"; "started_at"; "registration" ]
          fields
      in
      let* id = Json.string_field "id" fields in
      let* started_at = Json.float_field "started_at" fields in
      let* registration_json =
        match List.assoc_opt "registration" fields with
        | Some value -> Ok value
        | None -> Error "missing field registration"
      in
      (match Payload.retired_registration_of_yojson registration_json with
       | Error _ as error -> error
       | Ok (Some reason) -> Ok (Retired_register { id; started_at; reason })
       | Ok None ->
         let* registration = Payload.registration_of_yojson registration_json in
         Ok (Live (Register { id; started_at; registration })))
    | "complete" ->
      let* () =
        Json.exact_fields ~required:[ "event"; "id"; "completion" ] fields
      in
      let* id = Json.string_field "id" fields in
      let* completion_json =
        match List.assoc_opt "completion" fields with
        | Some value -> Ok value
        | None -> Error "missing field completion"
      in
      let* completion = Payload.completion_of_yojson completion_json in
      Ok (Live (Complete { id; completion }))
    | label -> Error (Printf.sprintf "unknown %s event %S" Payload.name label)
  ;;

  let validate_event_json json = Result.map (fun _ -> ()) (event_of_yojson json)

  let append_event_result t event =
    match t.path with
    | None -> Ok ()
    | Some path ->
      let suffix = Yojson.Safe.to_string (event_to_yojson event) ^ "\n" in
      (match Fs_compat.append_private_jsonl_durable_locked_result path suffix with
       | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
       | exception exn ->
         Error
           { detail =
               Printf.sprintf
                 "%s: durable append raised for %s: %s"
                 Payload.name
                 path
                 (Printexc.to_string exn)
           ; state = Durability_unknown
           }
       | Private_file_succeeded () -> Ok ()
       | Private_file_succeeded_with_cleanup_failure
           { value = (); cleanup_failure } ->
         Log.Misc.error
           "%s: durable append committed for %s but descriptor settlement failed: %s"
           Payload.name
           path
           (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
         Ok ()
       | Private_file_failed error ->
         let state =
           match error with
           | Durable_jsonl_append_failed { rollback_failures = _ :: _; _ } ->
             Durability_unknown
           | Incomplete_jsonl_tail
           | Incomplete_jsonl_tail_truncate_failed _
           | Existing_jsonl_refused _
           | Invalid_jsonl_suffix
           | Negative_expected_end_offset _
           | End_offset_mismatch _
           | Durable_jsonl_append_failed { rollback_failures = []; _ } ->
             Not_persisted
         in
         Error
           { detail =
               Printf.sprintf
                 "%s: durable append failed for %s: %s"
                 Payload.name
                 path
                 (Fs_compat.private_jsonl_append_error_to_string error)
           ; state
           }
       | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
         let state =
           match error with
           | Durable_jsonl_append_failed { rollback_failures = _ :: _; _ } ->
             Durability_unknown
           | Incomplete_jsonl_tail
           | Incomplete_jsonl_tail_truncate_failed _
           | Existing_jsonl_refused _
           | Invalid_jsonl_suffix
           | Negative_expected_end_offset _
           | End_offset_mismatch _
           | Durable_jsonl_append_failed { rollback_failures = []; _ } ->
             Not_persisted
         in
         Error
           { detail =
               Printf.sprintf
                 "%s: durable append failed for %s: %s; descriptor settlement failed: %s"
                 Payload.name
                 path
                 (Fs_compat.private_jsonl_append_error_to_string error)
                 (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
           ; state
           })
  ;;

  let append_event_exn t event =
    match append_event_result t event with
    | Ok () -> ()
    | Error failure -> raise (Sys_error failure.detail)
  ;;

  let replace_entry_locked t ~payload_shed entry =
    let current = Atomic.get t.state in
    let next, delta = upsert_snapshot ~enforce_retention:true ~payload_shed current entry in
    Atomic.set t.state next;
    delta
  ;;

  let prepare_registration t ~id ~started_at ~registration =
    (* A disk-backed store keeps the shed copy, as replay does. An in-memory
       store has no other source from which to recover a dropped payload. *)
    let shed_reg, payload_shed =
      match t.path with
      | None -> registration, false
      | Some _ ->
        let shed = Payload.shed_registration registration in
        shed, shed != registration
    in
    { id
    ; started_at
    ; registration = shed_reg
    ; status = Running
    }, payload_shed
  ;;

  let register_with_delta t ~id ~started_at ~registration =
    let entry, payload_shed = prepare_registration t ~id ~started_at ~registration in
    (* Memory publication and JSONL append are one ordered mutation. Without
       this registry-local lock, a completion on another domain can observe the
       new row after the CAS and append [Complete] before this [Register]
       reaches the path-level append lock. Replay then skips the completion as
       unknown and drops the trailing register as stale Running.

       [Cross_context_mutex], not [Stdlib.Mutex]: the critical section performs
       a durable JSONL append, which suspends the fiber. A raw pthread mutex
       held across that suspension is still held by the *same OS thread* when
       the scheduler runs another fiber on this domain, so the second fiber's
       lock attempt is a recursive acquisition and raises
       [Sys_error "Mutex.lock: Resource deadlock avoided"]. Measured on the
       live fleet: 218 occurrences on 2026-08-11 and 37 on 2026-08-10, most
       swallowed by worker handlers and one fatal in
       [Completion_authority_agent.process_task_once], which took the server
       down. The Eio gate makes a waiting fiber yield instead; the durable
       variant keeps cancellation out of the committed transaction. *)
    Cross_context_mutex.with_durable_lock t.mutation_mutex (fun () ->
      append_event_exn t (Register { id; started_at; registration });
      replace_entry_locked t ~payload_shed entry)
  ;;

  let register t ~id ~started_at ~registration =
    ignore (register_with_delta t ~id ~started_at ~registration)
  ;;

  let register_if_absent_with_delta t ~id ~started_at ~registration =
    let entry, payload_shed = prepare_registration t ~id ~started_at ~registration in
    Cross_context_mutex.with_durable_lock t.mutation_mutex (fun () ->
      let current = Atomic.get t.state in
      if Id_map.mem id current.by_id
      then `Already_exists
      else (
        append_event_exn t (Register { id; started_at; registration });
        `Registered (replace_entry_locked t ~payload_shed entry)))
  ;;

  let register_if_absent t ~id ~started_at ~registration =
    match register_if_absent_with_delta t ~id ~started_at ~registration with
    | `Registered _ -> `Registered
    | `Already_exists -> `Already_exists
  ;;

  let complete_with_delta_internal t ~id ~make_completion =
    Cross_context_mutex.with_durable_lock t.mutation_mutex (fun () ->
      let current = Atomic.get t.state in
      match Id_map.find_opt id current.by_id with
      | None ->
        Log.Misc.warn "%s: completion for unknown id %s" Payload.name id;
        `Unknown
      | Some stored ->
        let entry = stored.entry in
        let previous =
          match entry.status with Running -> None | Completed completion -> Some completion
        in
        let completion = make_completion previous in
        let shed_completion, comp_shed =
          match t.path with
          | None -> completion, false
          | Some _ ->
            let shed = Payload.shed_completion completion in
            shed, shed != completion
        in
        let updated_entry = { entry with status = Completed shed_completion } in
        let payload_shed = stored.payload_shed || comp_shed in
        let next, delta =
          upsert_snapshot ~enforce_retention:true ~preserve_seq:true ~payload_shed current updated_entry
        in
        match append_event_result t (Complete { id; completion }) with
        | Error detail -> `Persistence_failed detail
        | Ok () ->
          Atomic.set t.state next;
          `Completed delta)
  ;;

  let complete_with t ~id ~make_completion =
    match complete_with_delta_internal t ~id ~make_completion with
    | `Completed _ -> `Completed
    | (`Unknown | `Persistence_failed _) as result -> result
  ;;

  let complete_with_delta t ~id ~completion =
    complete_with_delta_internal t ~id ~make_completion:(fun _ -> completion)
  ;;

  let complete t ~id ~completion =
    complete_with t ~id ~make_completion:(fun _ -> completion)
  ;;

  let list_entries t = entries_of_snapshot (Atomic.get t.state)

  let entries_in_registration_order t =
    Id_map.fold (fun _id stored found -> stored :: found) (Atomic.get t.state).by_id []
    |> List.sort (fun a b -> Int.compare a.key.Entry_order.seq b.key.Entry_order.seq)
    |> List.map (fun stored -> stored.entry)
  ;;

  let parse_event_line ~path ~line_no line =
    match String.trim line with
    | "" -> Ok None
    | line ->
      (match
         try Ok (Yojson.Safe.from_string line) with
         | Yojson.Json_error message -> Error ("invalid JSON: " ^ message)
       with
       | Error _ as error -> error
       | Ok json -> Result.map Option.some (parsed_event_of_yojson json))
      |> Result.map_error (fun message ->
        Printf.sprintf "%s:%d: %s" path line_no message)
  ;;

  let settle_and_prune_snapshot snap =
    let running_rev =
      Ordered_map.fold
        (fun _key entry acc -> if is_running entry then entry :: acc else acc)
        snap.all_ordered
        []
    in
    let running_count = List.length running_rev in
    let dropped_running, settled_snap =
      match running_rev, Payload.replayed_running_completion with
      | [], _ -> 0, snap
      | stale_rev, None ->
        Log.Misc.warn
          "%s: dropped %d replayed running %s; %s"
          Payload.name
          running_count
          Payload.running_noun
          Payload.restart_reason;
        let next =
          List.fold_left (fun acc entry -> remove_existing_id acc entry.id) snap stale_rev
        in
        running_count, next
      | stale_rev, Some completion_of ->
        Log.Misc.warn
          "%s: settled %d replayed running %s as terminal; %s"
          Payload.name
          running_count
          Payload.running_noun
          Payload.restart_reason;
        (* Fold oldest-first so newer settled running entries get higher [seq]
           and all settled running entries precede already-completed ties. *)
        let next =
          List.fold_left
            (fun acc entry ->
               let settled =
                 { entry with
                   status =
                     Completed
                       (completion_of ~started_at:entry.started_at entry.registration)
                 }
               in
               let payload_shed =
                 match Id_map.find_opt entry.id acc.by_id with
                 | Some stored -> stored.payload_shed
                 | None -> false
               in
               fst (upsert_snapshot ~enforce_retention:false ~payload_shed acc settled))
            snap
            stale_rev
        in
        0, next
    in
    dropped_running, prune_all_groups settled_snap
  ;;

  let compact_replay_log path (snapshot : replay_snapshot) =
    (* Only original rows can supply retained payloads. A new restart verdict
       is the sole synthesized event; a shed registration/completion is never
       serialized back over the row that owns its full input/output. *)
    let selected =
      List.fold_left
        (fun selected (entry : entry) ->
           let rows = Id_map.find entry.id snapshot.rows in
           match rows.completion_row, entry.status with
           | Some completed, _ ->
             selected
             |> Row_map.add rows.registration_row Original_event
             |> Row_map.add completed Original_event
           | None, Running ->
             Row_map.add rows.registration_row Original_event selected
           | None, Completed completion ->
             Row_map.add
               rows.registration_row
               (Registration_with_restart (Complete { id = entry.id; completion }))
               selected)
        Row_map.empty
        snapshot.retained_entries
    in
    let selected =
      List.fold_left
        (fun selected row -> Row_map.add row Original_event selected)
        selected
        snapshot.retired_rows
    in
    let result =
      Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
        let visited, boundary =
          Fs_compat.fold_appended_lines
            ~path
            ~from:0
            ~init:0
            ~f:(fun visited line ->
              let row = visited + 1 in
              (match Row_map.find_opt row selected with
               | None -> ()
               | Some retained ->
                 output_string oc line;
                 output_char oc '\n';
                 (match retained with
                  | Original_event -> ()
                  | Registration_with_restart event ->
                    output_string oc (Yojson.Safe.to_string (event_to_yojson event));
                    output_char oc '\n'));
              row)
        in
        if visited <> snapshot.lines_read
           || boundary <> snapshot.boundary
           || Fs_compat.file_size path <> Some boundary
        then raise (Sys_error (Payload.name ^ ": replay source changed before compaction")))
    in
    match result with
    | Ok () ->
      Fs_compat.invalidate_cached_writer path;
      true
    | Error failure ->
      let rewritten =
        match failure.Fs_compat.stage with
        | Fs_compat.Before_rename -> false
        | Fs_compat.After_rename ->
          Fs_compat.invalidate_cached_writer path;
          true
      in
      (match failure.exception_ with
       | Eio.Cancel.Cancelled _ ->
         Printexc.raise_with_backtrace failure.exception_ failure.backtrace
       | _ ->
         Log.Misc.warn
           "%s: replay compaction failed for %s: %s"
           Payload.name
           path
           (Fs_compat.atomic_replace_failure_to_string failure);
         rewritten)
  ;;

  (* The whole entry, payloads included.

     The store keeps the shed copy, so this rebuilds the full one from the
     rows the entry was replayed from: the last [Register] for this id gives
     the registration, the last [Complete] gives the completion. One pass over
     the file, and only when a caller asks for one entry -- the list never
     comes here.

     The shed entry is the fallback rather than [None]. If the file is gone,
     truncated past this row, or unreadable, the caller still gets the run's
     identity and outcome and can say the payload is not there. Answering
     [None] would read as "no such run", which is a different fact. *)
  let full_entry_from_disk t (shed : entry) =
    match t.path with
    | None -> shed
    | Some path ->
      if not (Fs_compat.file_exists path)
      then shed
      else (
        try
          let (registration, completion), _boundary =
            Fs_compat.fold_appended_lines
              ~path
              ~from:0
              ~init:(None, None)
              ~f:(fun (registration, completion) line ->
                match parse_event_line ~path ~line_no:0 line with
                | Ok (Some (Live (Register r))) when String.equal r.id shed.id ->
                  Some r.registration, completion
                | Ok (Some (Live (Complete c))) when String.equal c.id shed.id ->
                  registration, Some c.completion
                | Ok (None | Some (Live (Register _ | Complete _) | Retired_register _)) | Error _ ->
                  registration, completion)
          in
          let entry =
            match registration with
            | Some registration -> { shed with registration }
            | None -> shed
          in
          match completion, entry.status with
          | Some completion, Completed _ -> { entry with status = Completed completion }
          | Some _, Running | None, _ -> entry
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Log.Misc.warn
            "%s: could not re-read the payload for %s from %s: %s"
            Payload.name
            shed.id
            path
            (Printexc.to_string exn);
          shed)
  ;;

  let get_metadata t ~id =
    Option.map (fun stored -> stored.entry) (Id_map.find_opt id (Atomic.get t.state).by_id)
  ;;

  let get t ~id =
    match Id_map.find_opt id (Atomic.get t.state).by_id with
    | None -> None
    | Some stored ->
      Some (if stored.payload_shed then full_entry_from_disk t stored.entry else stored.entry)
  ;;

  type current_read_error =
    | Volatile_store
    | Not_initialized
    | Incomplete_startup of replay_report
    | Non_regular_history of Unix.file_kind
    | Invalid_history of string
    | Incomplete_history
    | Snapshot_changed
    | Read_failed of string
    | Read_cleanup_failed of { primary : current_read_error option; detail : string }

  (* Shared wording for the strict current-source refusals. Task and Goal
     spell the same eight cases around their own registry name; the
     exact-lane registry keeps its own receipt wording. *)
  let rec source_error_to_string ~volatile ~proper = function
    | Volatile_store ->
      Printf.sprintf "A volatile %s cannot confirm durable publication" volatile
    | Not_initialized ->
      Printf.sprintf "%s startup authority has not been established" proper
    | Incomplete_startup _ ->
      Printf.sprintf "%s startup history was incomplete or malformed" proper
    | Non_regular_history _ ->
      Printf.sprintf "%s history is not a regular file" proper
    | Invalid_history detail | Read_failed detail -> detail
    | Incomplete_history ->
      Printf.sprintf "%s history has an incomplete tail" proper
    | Snapshot_changed ->
      Printf.sprintf "%s history changed during observation" proper
    | Read_cleanup_failed { primary; detail } ->
      (match primary with
       | None -> detail
       | Some error ->
         source_error_to_string ~volatile ~proper error ^ "; " ^ detail)
  ;;

  let read_current_from_log t ~id =
    Cross_context_mutex.with_lock t.mutation_mutex (fun () ->
      match t.path, t.replay_status with
      | None, (Not_replayed | Log_absent | Replayed _) -> Error Volatile_store
      | Some _, Not_replayed -> Error Not_initialized
      | Some _, Replayed report
          when report.malformed_lines <> 0 || not report.reached_end ->
        Error (Incomplete_startup report)
      | Some path, (Log_absent | Replayed _) ->
        (* Track every active and retired registration identity to reject
           unrelated orphan completions while recognizing paired retired rows,
           and retain full payloads only for the requested id.
           Never reuse the append-only index as current-source authority. *)
        let folded = Fs_compat.fold_private_jsonl_locked_result path
          ~init:(Ok (Id_map.empty, Id_map.empty, None), 1)
          ~f:(fun (reading, line_no) line ->
            let reading = Result.bind reading (fun (registered, retired, selected) ->
              match parse_event_line ~path ~line_no line with
              | Error detail -> Error (Invalid_history detail)
              | Ok None -> Ok (registered, retired, selected)
              | Ok (Some (Live (Register r))) ->
                let selected = if String.equal r.id id then
                    Some {id=r.id;started_at=r.started_at;registration=r.registration;status=Running}
                  else selected in
                Ok (Id_map.add r.id () registered, Id_map.remove r.id retired, selected)
              | Ok (Some (Retired_register r)) ->
                let selected = if String.equal r.id id then None else selected in
                Ok (Id_map.remove r.id registered, Id_map.add r.id () retired, selected)
              | Ok (Some (Live (Complete c))) ->
                if Id_map.mem c.id registered then
                  if String.equal c.id id then
                    (match selected with
                     | Some entry -> Ok (registered, retired, Some {entry with status=Completed c.completion})
                     | None -> Error (Invalid_history "requested completion has no selected registration"))
                  else Ok (registered, retired, selected)
                else if Id_map.mem c.id retired then
                  Ok (registered, retired, selected)
                else
                  Error (Invalid_history (Printf.sprintf "%s:%d: completion has no matching registration" path line_no))) in
            reading, line_no + 1) in
        let read_error = function
          | Fs_compat.Private_jsonl_fold.Snapshot_changed -> Snapshot_changed
          | Read_error (Fs_compat.Private_jsonl_rows.Non_regular_file kind) -> Non_regular_history kind
          | Read_error (Io_failed exn) -> Read_failed (Printexc.to_string exn) in
        let observed = function
          | Fs_compat.Private_jsonl_fold.Missing -> Ok None
          | Present {value=(reading,_);rows_end;end_offset} ->
            if rows_end <> end_offset then Error Incomplete_history
            else Result.map (fun (_, _, selected) -> selected) reading in
        match folded with
        | Fs_compat.Private_file_failed error -> Error (read_error error)
        | Private_file_failed_with_cleanup_failure {error;cleanup_failure} ->
          Error (Read_cleanup_failed {primary=Some (read_error error);
            detail=Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure})
        | Private_file_succeeded_with_cleanup_failure {value;cleanup_failure} ->
          let primary = match observed value with Ok (Some _ | None) -> None | Error error -> Some error in
          Error (Read_cleanup_failed {primary;
            detail=Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure})
        | Private_file_succeeded value -> observed value)
  ;;

  type reconciliation_change =
    | Confirm_current
    | Register_original of { started_at:float; registration:Payload.registration;
        completion:Payload.completion option }
    | Complete_original of Payload.completion

  type 'error reconciliation_error =
    | Current_source_unavailable of current_read_error
    | Decision_refused of 'error
    | Invalid_change of string
    | Publication_failed of persistence_failure

  let strict_current_bytes ~path ~id bytes =
    let length=String.length bytes in
    if length>0 && not (Char.equal bytes.[length-1] '\n') then Error Incomplete_history else
    let rec rows offset line_no registered retired selected =
      match String.index_from_opt bytes offset '\n' with
      | None -> Ok selected
      | Some newline ->
        let line=String.sub bytes offset (newline-offset) in
        let* event=parse_event_line ~path ~line_no line |> Result.map_error (fun e -> Invalid_history e) in
        let* registered,retired,selected=match event with
          | None -> Ok (registered,retired,selected)
          | Some (Live (Register r)) ->
            if not (Float.is_finite r.started_at) || r.started_at<0. then
              Error (Invalid_history "registration time must be finite and nonnegative") else
            let selected=if String.equal r.id id then
                Some {id=r.id;started_at=r.started_at;registration=r.registration;status=Running}
              else selected in
            Ok (Id_map.add r.id () registered,Id_map.remove r.id retired,selected)
          | Some (Retired_register r) ->
            if not (Float.is_finite r.started_at) || r.started_at<0. then
              Error (Invalid_history "registration time must be finite and nonnegative") else
            let selected=if String.equal r.id id then None else selected in
            Ok (Id_map.remove r.id registered,Id_map.add r.id () retired,selected)
          | Some (Live (Complete c)) ->
            if Id_map.mem c.id registered then
              if not (String.equal c.id id) then Ok (registered,retired,selected)
              else match selected with
                | None -> Error (Invalid_history "selected completion has no registration")
                | Some entry -> Ok (registered,retired,Some {entry with status=Completed c.completion})
            else if Id_map.mem c.id retired then Ok (registered,retired,selected)
            else Error (Invalid_history (Printf.sprintf "%s:%d: orphan completion" path line_no)) in
        rows (newline+1) (line_no+1) registered retired selected in
    rows 0 1 Id_map.empty Id_map.empty None
  ;;

  let reconcile_current t ~id ~decide =
    match Cross_context_mutex.with_durable_lock t.mutation_mutex (fun () ->
      match t.path,t.replay_status with
      | None,(Not_replayed | Log_absent | Replayed _) -> Error (Current_source_unavailable Volatile_store)
      | Some _,Not_replayed -> Error (Current_source_unavailable Not_initialized)
      | Some _,Replayed report when report.malformed_lines<>0 || not report.reached_end ->
        Error (Current_source_unavailable (Incomplete_startup report))
      | Some path,(Log_absent | Replayed _) ->
        let attempted_append=ref false in
        let transaction=Fs_compat.reconcile_private_file_durable_locked_result path (fun bytes ->
          let reject error=Fs_compat.Refuse_update (Error error) in
          match strict_current_bytes ~path ~id bytes with
          | Error error -> reject (Current_source_unavailable error)
          | Ok current ->
            match decide current with
            | Error error -> reject (Decision_refused error)
            | Ok (change,value) ->
              let planned=match change,current with
                | Confirm_current,Some entry -> Ok (entry,[])
                | Confirm_current,None -> Error "absent history cannot be confirmed"
                | Register_original _,Some _ -> Error "registration cannot reset an existing original"
                | Complete_original _,None -> Error "completion requires an original registration"
                | Register_original r,None ->
                  if not (Float.is_finite r.started_at) || r.started_at<0. then
                    Error "original registration time must be finite and nonnegative" else
                  let entry={id;started_at=r.started_at;registration=r.registration;
                    status=(match r.completion with None -> Running | Some c -> Completed c)} in
                  let events=Register {id;started_at=r.started_at;registration=r.registration} ::
                    (match r.completion with None -> [] | Some completion -> [Complete {id;completion}]) in
                  Ok (entry,events)
                | Complete_original completion,Some entry ->
                  Ok ({entry with status=Completed completion},[Complete {id;completion}]) in
              match planned with
              | Error detail -> reject (Invalid_change detail)
              | Ok (entry,events) ->
                let serialized=List.map (fun event ->
                  let json=event_to_yojson event in
                  let* ()=validate_event_json json in
                  Ok (Yojson.Safe.to_string json ^ "\n")) events in
                let rec combine acc = function
                  | [] -> Ok (String.concat "" (List.rev acc))
                  | Ok row::rest -> combine (row::acc) rest
                  | Error detail::_ -> Error detail in
                match combine [] serialized with
                | Error detail -> reject (Invalid_change detail)
                | Ok suffix ->
                  if events=[] then Fs_compat.Confirm_existing (Ok (entry,value))
                  else (attempted_append:=true; Fs_compat.Append_confirmed (suffix,Ok (entry,value)))) in
        let failure error=Publication_failed {detail=Fs_compat.durable_append_error_to_string error;
          state=(if !attempted_append && error.Fs_compat.rollback_failures=[] then Not_persisted
            else Durability_unknown)} in
        let settled=match transaction with
          | Fs_compat.Private_file_succeeded value -> value
          | Private_file_succeeded_with_cleanup_failure {value;cleanup_failure} ->
            Log.Misc.error "%s reconciliation descriptor settlement: %s" Payload.name
              (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure); value
          | Private_file_failed error -> Error (failure error)
          | Private_file_failed_with_cleanup_failure {error;cleanup_failure} ->
            let error=failure error in
            Log.Misc.error "%s failed reconciliation descriptor settlement: %s" Payload.name
              (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
            Error error in
        match settled with
        | Error error -> Error error
        | Ok (entry,value) ->
          let shed_reg = Payload.shed_registration entry.registration in
          let reg_shed = shed_reg != entry.registration in
          let status, comp_shed = match entry.status with
            | Running -> Running, false
            | Completed c ->
              let shed_c = Payload.shed_completion c in
              Completed shed_c, shed_c != c
          in
          let payload_shed = reg_shed || comp_shed in
          ignore (replace_entry_locked t ~payload_shed {entry with registration=shed_reg;status});
          t.observer_index <- None;
          Ok value) with
    | result -> result
    | exception ((Sys_error _ | Unix.Unix_error _) as exn) ->
      Error (Publication_failed {detail=Printexc.to_string exn;state=Durability_unknown})
  ;;

  let completed_from_log t ~id =
    Cross_context_mutex.with_lock t.mutation_mutex (fun () ->
      match t.path with
      | None -> Ok None
      | Some path ->
        try
          let before = Unix.stat path in
          let cached = match t.observer_index with
            | Some index when index.device = before.Unix.st_dev && index.inode = before.Unix.st_ino
                && before.Unix.st_size >= index.boundary
                && (before.Unix.st_size > index.boundary
                    || (index.modified = before.Unix.st_mtime && index.changed = before.Unix.st_ctime)) -> Some index
            | Some _ | None -> None in
          let from, rows, retired, line_no = match cached with
            | Some index -> index.boundary, index.rows, index.retired, index.line_no
            | None -> 0, Id_map.empty, Id_map.empty, 1 in
          let (reading, line_no), boundary = Fs_compat.fold_appended_lines
            ~path ~from ~init:(Ok (rows, retired), line_no)
            ~f:(fun (reading, line_no) line ->
              let reading = Result.bind reading (fun (rows, retired) ->
                match parse_event_line ~path ~line_no line with
                | Error detail -> Error detail
                | Ok (Some (Live (Register r))) ->
                  Ok
                    ( Id_map.add r.id {id=r.id;started_at=r.started_at;
                        registration=r.registration;status=Running} rows
                    , Id_map.remove r.id retired )
                | Ok (Some (Retired_register r)) ->
                  Ok (Id_map.remove r.id rows, Id_map.add r.id () retired)
                | Ok (Some (Live (Complete c))) ->
                  (match Id_map.find_opt c.id rows with
                   | Some entry ->
                     Ok (Id_map.add c.id {entry with status=Completed c.completion} rows, retired)
                   | None ->
                     if Id_map.mem c.id retired then Ok (rows, retired)
                     else Error "completion has no matching registration")
                | Ok None -> Ok (rows, retired)) in
              reading, line_no + 1) in
          let after = Unix.stat path in
          if before.Unix.st_dev <> after.Unix.st_dev || before.Unix.st_ino <> after.Unix.st_ino
             || before.Unix.st_size <> after.Unix.st_size || boundary <> after.Unix.st_size
             || before.Unix.st_mtime <> after.Unix.st_mtime || before.Unix.st_ctime <> after.Unix.st_ctime
          then Error "run history contains an incomplete or changing tail"
          else Result.map (fun (rows, retired) ->
            t.observer_index <- Some {device=after.Unix.st_dev;inode=after.Unix.st_ino;boundary;
              modified=after.Unix.st_mtime;changed=after.Unix.st_ctime;line_no;rows;retired};
            match Id_map.find_opt id rows with
            | Some ({status=Completed _;_} as entry) -> Some entry
            | Some {status=Running;_} | None -> None) reading
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn -> Error (Printexc.to_string exn))
  ;;

  let fold_replay_entries ?(retain_completed_history = false) path =
    let unread =
      { retained_snapshot = empty_snapshot
      ; retained_entries = []
      ; rows = Id_map.empty
      ; retired_rows = []
      ; retired_ids = []
      ; malformed = []
      ; retired_registrations = 0
      ; retired_completions = 0
      ; reached_end = false
      ; boundary = 0
      ; lines_read = 0
      ; dropped_running = 0
      }
    in
    if not (Fs_compat.file_exists path)
    then unread
    else (
      try
        let (snap, rows, retired_rows, _registered, retired, malformed, retired_registrations, retired_completions, line_no), boundary =
          Fs_compat.fold_appended_lines
            ~path
            ~from:0
            ~init:(empty_snapshot, Id_map.empty, [], Id_map.empty, Id_map.empty, [], 0, 0, 1)
            ~f:(fun (snap, rows, retired_rows, registered, retired, malformed, retired_registrations, retired_completions, line_no) line ->
              match parse_event_line ~path ~line_no line with
              | Ok None ->
                snap, rows, retired_rows, registered, retired, malformed, retired_registrations, retired_completions, line_no + 1
              | Ok (Some (Retired_register { id; _ })) ->
                let snap = remove_existing_id snap id in
                let rows = if retain_completed_history then Id_map.empty else Id_map.remove id rows in
                let retired_rows = if retain_completed_history then [] else line_no :: retired_rows in
                ( snap
                , rows
                , retired_rows
                , Id_map.remove id registered
                , Id_map.add id () retired
                , malformed
                , retired_registrations + 1
                , retired_completions
                , line_no + 1 )
              | Ok (Some (Live (Register { id; started_at; registration }))) ->
                let registered = Id_map.add id () registered in
                let retired = Id_map.remove id retired in
                let shed_reg = Payload.shed_registration registration in
                let entry =
                  { id
                  ; started_at
                  ; registration = shed_reg
                  ; status = Running
                  }
                in
                let snap, _delta =
                  upsert_snapshot
                    ~enforce_retention:retain_completed_history
                    ~payload_shed:(shed_reg != registration)
                    snap
                    entry
                in
                let rows =
                  if retain_completed_history
                  then Id_map.empty
                  else Id_map.add id { registration_row = line_no; completion_row = None } rows
                in
                snap, rows, retired_rows, registered, retired, malformed, retired_registrations, retired_completions, line_no + 1
              | Ok (Some (Live (Complete { id; completion }))) ->
                (* Track all valid registrations, independently of projection
                   retention. Paired retired completions are preserved in-place
                   and counted separately; a true orphan prevents
                   compaction/sweep and cannot disappear before a later strict
                   conditional transaction. *)
                if Id_map.mem id registered
                then (
                  let snap =
                    match Id_map.find_opt id snap.by_id with
                    | Some stored ->
                      let shed_comp = Payload.shed_completion completion in
                      let updated =
                        { stored.entry with
                          status = Completed shed_comp
                        }
                      in
                      fst
                        (upsert_snapshot
                           ~enforce_retention:retain_completed_history
                           ~preserve_seq:true
                           ~payload_shed:(stored.payload_shed || shed_comp != completion)
                           snap
                           updated)
                    | None ->
                      Log.Misc.warn "%s: replay skipped completion for unknown id %s" Payload.name id;
                      snap
                  in
                  let rows =
                    if retain_completed_history
                    then Id_map.empty
                    else
                      Id_map.update
                        id
                        (Option.map (fun source -> { source with completion_row = Some line_no }))
                        rows
                  in
                  snap, rows, retired_rows, registered, retired, malformed, retired_registrations, retired_completions, line_no + 1)
                else if Id_map.mem id retired
                then (
                  let retired_rows = if retain_completed_history then [] else line_no :: retired_rows in
                  ( snap
                  , rows
                  , retired_rows
                  , registered
                  , retired
                  , malformed
                  , retired_registrations
                  , retired_completions + 1
                  , line_no + 1 ))
                else (
                  let malformed =
                    Printf.sprintf "%s:%d: completion has no matching registration" path line_no
                    :: malformed
                  in
                  Log.Misc.warn "%s: replay skipped completion for unknown id %s" Payload.name id;
                  snap, rows, retired_rows, registered, retired, malformed, retired_registrations, retired_completions, line_no + 1)
              | Error message ->
                ( snap
                , rows
                , retired_rows
                , registered
                , retired
                , message :: malformed
                , retired_registrations
                , retired_completions
                , line_no + 1 ))
        in
        let reached_end =
          match Fs_compat.file_size path with
          | Some size when boundary < size ->
            Log.Misc.warn
              "%s: replay left unterminated tail in %s (%d/%d bytes consumed)"
              Payload.name
              path
              boundary
              size;
            false
          | Some _ -> true
          | None ->
            Log.Misc.warn "%s: replay stat failed after streaming %s" Payload.name path;
            false
        in
        let dropped_running, retained_snapshot = settle_and_prune_snapshot snap in
        let entries = entries_of_snapshot retained_snapshot in
        let retired_ids = Id_map.fold (fun id () acc -> id :: acc) retired [] |> List.rev in
        { retained_snapshot
        ; retained_entries = entries
        ; rows
        ; retired_rows = List.rev retired_rows
        ; retired_ids
        ; malformed = List.rev malformed
        ; retired_registrations
        ; retired_completions
        ; reached_end
        ; boundary
        ; lines_read = line_no - 1
        ; dropped_running
        }
      with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      | exn ->
        Log.Misc.warn
          "%s: replay stream failed for %s: %s"
          Payload.name
          path
          (Printexc.to_string exn);
        unread)
  ;;

  let replay_with_policy ~retain_completed_history path =
    let existed = Fs_compat.file_exists path in
    let snapshot = fold_replay_entries ~retain_completed_history path in
    if snapshot.retired_registrations > 0 || snapshot.retired_completions > 0
    then
      Log.Misc.info
        "%s: skipped %d retired registration(s) and %d paired completion(s) during replay"
        Payload.name
        snapshot.retired_registrations
        snapshot.retired_completions;
    (match snapshot.malformed with
     | [] -> ()
     | first :: _ as errors ->
       Log.Misc.warn
         "%s: skipped %d malformed replay line(s); first=%s"
         Payload.name
         (List.length errors)
         first);
    if not retain_completed_history && snapshot.reached_end && snapshot.malformed = [] && Payload.completed_retention <> `All
    then (
      (* See [compact_replay_log]: it reports failure; replay still publishes the parsed state. *)
      ignore (compact_replay_log path snapshot));
    { state = Atomic.make snapshot.retained_snapshot
    ; path = Some path
    ; mutation_mutex = Cross_context_mutex.create ()
    ; observer_index = None
    ; retired_ids = snapshot.retired_ids
    ; retain_completed_history
    ; replay_status =
        if not existed then Log_absent
        else Replayed
          { lines_read = snapshot.lines_read
          ; malformed_lines = List.length snapshot.malformed
          ; retired_registrations = snapshot.retired_registrations
          ; retired_completions = snapshot.retired_completions
          ; dropped_running = snapshot.dropped_running
          ; reached_end = snapshot.reached_end
          }
    }
  ;;

  let replay path = replay_with_policy ~retain_completed_history:false path
  let replay_with_retained_history path =
    replay_with_policy ~retain_completed_history:true path

  let compact_live_log_locked t =
    match t.path with
    | None -> Skipped_volatile
    | Some path ->
      if t.retain_completed_history
      then Skipped_retained_history
      else if Payload.completed_retention = `All
      then Skipped_unbounded_retention
      else (
        match t.replay_status with
        | Replayed report when report.malformed_lines <> 0 || not report.reached_end ->
          Skipped_incomplete_startup report
        | Not_replayed | Log_absent | Replayed _ ->
          (match Unix.stat path with
           | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Nothing_to_compact
           | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
           | exception exn ->
             Compaction_failed { rewritten = false; detail = Printexc.to_string exn }
           | before_stat when before_stat.Unix.st_kind <> Unix.S_REG ->
             Compaction_failed
               { rewritten = false; detail = path ^ ": log is not a regular file" }
           | before_stat ->
             (match
                let (rows, retired_rows, _registered, _retired, first_malformed, line_no), boundary =
                  Fs_compat.fold_appended_lines
                    ~path
                    ~from:0
                    ~init:(Id_map.empty, [], Id_map.empty, Id_map.empty, None, 1)
                    ~f:(fun (rows, retired_rows, registered, retired, first_malformed, line_no) line ->
                      match first_malformed with
                      | Some _ -> rows, retired_rows, registered, retired, first_malformed, line_no + 1
                      | None ->
                        (match parse_event_line ~path ~line_no line with
                         | Ok None ->
                           rows, retired_rows, registered, retired, None, line_no + 1
                         | Ok (Some (Retired_register { id; _ })) ->
                           ( Id_map.remove id rows
                           , line_no :: retired_rows
                           , Id_map.remove id registered
                           , Id_map.add id () retired
                           , None
                           , line_no + 1 )
                         | Ok (Some (Live (Register { id; _ }))) ->
                           ( Id_map.add id { registration_row = line_no; completion_row = None } rows
                           , retired_rows
                           , Id_map.add id () registered
                           , Id_map.remove id retired
                           , None
                           , line_no + 1 )
                         | Ok (Some (Live (Complete { id; _ }))) ->
                           if Id_map.mem id registered
                           then (
                             let rows =
                               Id_map.update
                                 id
                                 (Option.map (fun source -> { source with completion_row = Some line_no }))
                                 rows
                             in
                             rows, retired_rows, registered, retired, None, line_no + 1)
                           else if Id_map.mem id retired
                           then rows, line_no :: retired_rows, registered, retired, None, line_no + 1
                           else
                             ( rows
                             , retired_rows
                             , registered
                             , retired
                             , Some
                                 (Printf.sprintf
                                    "%s:%d: completion has no matching registration"
                                    path
                                    line_no)
                             , line_no + 1 )
                         | Error message ->
                           rows, retired_rows, registered, retired, Some message, line_no + 1))
                in
                match Fs_compat.file_size path with
                | None ->
                  Compaction_failed
                    { rewritten = false; detail = path ^ ": stat failed after scan" }
                | Some size when boundary < size -> Skipped_unterminated_tail
                | Some _ ->
                  (match first_malformed with
                   | Some detail -> Skipped_malformed detail
                   | None ->
                     let live_snap = Atomic.get t.state in
                     let selected =
                       Id_map.fold
                         (fun id source selected ->
                            let keep =
                              Id_map.mem id live_snap.by_id
                              || Option.is_none source.completion_row
                            in
                            if not keep
                            then selected
                            else (
                              let selected = Row_map.add source.registration_row () selected in
                              match source.completion_row with
                              | None -> selected
                              | Some completed -> Row_map.add completed () selected))
                         rows
                         Row_map.empty
                     in
                     let selected =
                       List.fold_left
                         (fun selected row -> Row_map.add row () selected)
                         selected
                         retired_rows
                     in
                     let total_rows = line_no - 1 in
                     if Row_map.cardinal selected = total_rows
                     then Nothing_to_compact
                     else (
                       let write_result =
                         Fs_compat.write_file_atomic_strict_staged path ~write:(fun oc ->
                           Unix.fchmod (Unix.descr_of_out_channel oc) 0o600;
                           let visited, write_boundary =
                             Fs_compat.fold_appended_lines
                               ~path
                               ~from:0
                               ~init:0
                               ~f:(fun visited line ->
                                 let row = visited + 1 in
                                 if Row_map.mem row selected
                                 then (
                                   output_string oc line;
                                   output_char oc '\n');
                                 row)
                           in
                           let after_stat = Unix.stat path in
                           if visited <> total_rows
                              || write_boundary <> boundary
                              || after_stat.Unix.st_dev <> before_stat.Unix.st_dev
                              || after_stat.Unix.st_ino <> before_stat.Unix.st_ino
                              || after_stat.Unix.st_size <> boundary
                           then
                             raise
                               (Sys_error
                                  (Payload.name ^ ": compaction source changed before rewrite")))
                       in
                       match write_result with
                       | Ok () ->
                         t.observer_index <- None;
                         Fs_compat.invalidate_cached_writer path;
                         Compacted
                       | Error failure ->
                         let rewritten =
                           match failure.Fs_compat.stage with
                           | Fs_compat.Before_rename -> false
                           | Fs_compat.After_rename ->
                             t.observer_index <- None;
                             Fs_compat.invalidate_cached_writer path;
                             true
                         in
                         (match failure.exception_ with
                          | Eio.Cancel.Cancelled _ ->
                            Printexc.raise_with_backtrace
                              failure.exception_
                              failure.backtrace
                          | _ ->
                            Compaction_failed
                              { rewritten
                              ; detail = Fs_compat.atomic_replace_failure_to_string failure
                              })))
              with
              | result -> result
              | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
              | exception exn ->
                Compaction_failed { rewritten = false; detail = Printexc.to_string exn })))
  ;;

  let compact_retained_log t =
    Cross_context_mutex.with_durable_lock t.mutation_mutex (fun () ->
      compact_live_log_locked t)
  ;;

  (* A row the current decoder refuses can never be read again: the field it
     carries was hard cut, and production holds no compatibility reader for it.
     [replay] will not compact while such a row is on disk, and the row only
     leaves through compaction — so the store stays poisoned and its retention
     bound stops applying to it.

     The cut breaks that by rewriting from the rows that do decode. It drops
     what the operator can see it is dropping, which is why it is a deliberate
     deployment step and not something [replay] does on its own. The
     unterminated-tail guard still holds: a partial read must not become a
     truncating rewrite. *)
  let cut_replay_log ~execute path =
    let snapshot = fold_replay_entries path in
    let rewritten =
      execute && snapshot.reached_end && compact_replay_log path snapshot
    in
    { lines_read = snapshot.lines_read
    ; malformed_lines = List.length snapshot.malformed
    ; retired_registrations = snapshot.retired_registrations
    ; retired_completions = snapshot.retired_completions
    ; retained_entries = List.length snapshot.retained_entries
    ; reached_end = snapshot.reached_end
    ; rewritten
    }
  ;;
end

module Global (Registry : sig
    type t

    val initial : t
  end) = struct
  type t = Registry.t
  type install_error = Already_installed

  type state =
    | Awaiting_install of t
    | Installed of t

  let state = Atomic.make (Awaiting_install Registry.initial)

  let current () =
    match Atomic.get state with
    | Awaiting_install registry | Installed registry -> registry
  ;;

  let rec install registry =
    let observed = Atomic.get state in
    match observed with
    | Installed _ -> Error Already_installed
    | Awaiting_install _ ->
      if Atomic.compare_and_set state observed (Installed registry)
      then Ok ()
      else install registry
  ;;
end
