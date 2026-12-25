module Record = Keeper_check_run_record
module Owed_signals = Patchbay_owed_signals

type unset =
  | Runner_unset
  | Harness_unset
  | Timeout_unset

let unset_to_string = function
  | Runner_unset -> "Runner_unset: the check names no checker box (runner)"
  | Harness_unset -> "Harness_unset: the check names no harness bundle (harness_sha256)"
  | Timeout_unset -> "Timeout_unset: the check names no time limit (timeout_sec)"
;;

type runnable =
  { definition : Keeper_group_check.t
  ; runner : string
  ; harness_sha256 : Agent_core_sha256.t
  ; timeout_sec : int
  ; definition_sha256 : Agent_core_sha256.t
  }

let strings values = `List (List.map (fun value -> `String value) values)

(* The five fields in a fixed order, as one JSON array: each field is
   delimited, so no two definitions share the text. *)
let runnable (definition : Keeper_group_check.t) =
  match definition.runner, definition.harness_sha256, definition.timeout_sec with
  | None, _, _ -> Error Runner_unset
  | Some _, None, _ -> Error Harness_unset
  | Some _, Some _, None -> Error Timeout_unset
  | Some runner, Some harness_sha256, Some timeout_sec ->
    let definition_sha256 =
      `List
        [ `String runner
        ; `String (Agent_core_sha256.to_hex harness_sha256)
        ; `Int timeout_sec
        ; strings definition.argv
        ; strings definition.steps
        ]
      |> Yojson.Safe.to_string
      |> Agent_core_sha256.digest_string
    in
    Ok { definition; runner; harness_sha256; timeout_sec; definition_sha256 }
;;

(* A run this server still holds: one whose end the record does not have. No
   other run of its chain starts meanwhile, so the record takes a chain's ends
   in the order its runs started, and a failure is compared with every one
   before it. *)
type held =
  { registration : Record.registration
  ; state : held_state
  }

(* [stop] is resolved at most once, and [stopped] answers whether it has been. *)
and held_state =
  | Live of
      { stopped : Record.canceller Eio.Promise.t
      ; stop : Record.canceller Eio.Promise.u
      }  (** Running, as {!cancel} reaches it. *)
  | Unwritten of Record.completion  (** Ended; its completion could not be written. *)

type publish_end =
  happened_at:float -> Patchbay_producer.check_finish -> (unit, string) result

type t =
  { base_path : string
  ; masc_dir : string
  ; ssh_bin : string option
  ; record : Record.t
  ; config_root : string
  ; held : (string, held) Hashtbl.t
  ; held_mutex : Stdlib.Mutex.t
  ; sweeping : bool Atomic.t
  ; settling : bool Atomic.t
  ; on_change : unit -> unit
  ; publish_end : publish_end
  ; owed_ends : string Owed_signals.t
    (** The runs whose end is recorded and not routed. *)
  }

(* The end a run has in the record and whose event no patch was given yet. *)
let unrouted_end (run : Record.run) =
  match run.status with
  | Running | Ended { signal = Routed; _ } -> None
  | Ended ({ signal = Unrouted; _ } as completion) ->
    Record.ending run.registration completion.outcome
    |> Option.map (fun ending -> completion, ending)
;;

let note_if_unrouted t (run : Record.run) =
  if Option.is_some (unrouted_end run)
  then Owed_signals.note t.owed_ends ~masc_dir:t.masc_dir run.run_id
;;

let create ?ssh_bin ~base_path ~record ~on_change ~publish_end () =
  let t =
    { base_path
    ; masc_dir = Common.masc_dir_from_base_path ~base_path
    ; ssh_bin
    ; record
    ; config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path
    ; held = Hashtbl.create 8
    ; held_mutex = Stdlib.Mutex.create ()
    ; sweeping = Atomic.make false
    ; settling = Atomic.make false
    ; on_change
    ; publish_end
    ; owed_ends = Owed_signals.create ~compare:String.compare
    }
  in
  List.iter (note_if_unrouted t) (Record.runs record);
  t
;;

let record t = t.record

let with_held t f = Stdlib.Mutex.protect t.held_mutex (fun () -> f t.held)

type request =
  { keeper : string
  ; group : Patchbay_first_class.slug
  ; definition : Keeper_group_check.t
  ; task : string
  ; artifacts : string list
  ; deliverable : string
  ; channel : Keeper_continuation_channel.t
  }

type start_refusal =
  | Definition_unset of unset
  | Harness_missing of Agent_core_sha256.t
  | Harness_unreadable of string
  | Box_refused of Keeper_check_box_run.refusal
  | Check_running of
      { run_id : string
      ; keeper : string
      }
  | Record_unwritten of string

let start_refusal_to_string = function
  | Definition_unset unset -> unset_to_string unset
  | Harness_missing sha256 ->
    Printf.sprintf "Harness_missing: no harness bundle %s in the config folder's %s"
      (Agent_core_sha256.to_hex sha256) Keeper_check_harness_store.dirname
  | Harness_unreadable detail -> "Harness_unreadable: " ^ detail
  | Box_refused refusal -> Keeper_check_box_run.refusal_to_string refusal
  | Check_running { run_id; keeper } ->
    Printf.sprintf
      "Check_running: run %s, which %s started, checks the same files for the same Task with the same definition, and its end is not recorded yet"
      run_id keeper
  | Record_unwritten detail -> "Record_unwritten: " ^ detail
;;

let cleanup_of_box : Keeper_check_box_run.cleanup -> Record.cleanup = function
  | Removed -> Removed
  | Nothing_made -> Nothing_made
  | Left reason -> Left reason
;;

let outcome_of_box ~record ~registration ~steps
  : Record.canceller Keeper_check_box_run.outcome -> Record.outcome
  = function
  | Exited { status; stdout; stderr = _ } ->
    (match Keeper_check_verdict.of_output ~steps stdout with
     | Ok verdict ->
       let chain = Keeper_check_chain.of_registration registration in
       Judged { verdict = Keeper_check_chain.verdict chain ~record verdict; status }
     | Error reason -> Not_judged { reason; status })
  | Timed_out { stdout = _; stderr = _ } -> Timed_out
  | Box_failed { step; reason } -> Box_failed { step; reason }
  | Command_unreached reason -> Command_unreached reason
  | Stopped by -> Cancelled by
  | Raised detail -> Run_raised detail
;;

(* Wake the Keeper that called the run and write down that it was told. When
   either fails the run still owes its notice and {!settle_owed} repeats this:
   the queue takes a run's row once, also after a turn has read it. *)
let tell t (run : Record.run) (completion : Record.completion) =
  match Keeper_check_run_wake.deliver ~base_path:t.base_path run completion with
  | Held_by_shutdown operation_id ->
    (* The first pass after the shutdown lets the Keeper's intake go. *)
    Log.Keeper.routine ~keeper_name:run.registration.keeper
      "check run notice held by shutdown: run %s: operation %s" run.run_id
      (Keeper_shutdown_types.Operation_id.to_string operation_id)
  | Not_queued detail ->
    Log.Keeper.error ~keeper_name:run.registration.keeper
      "check_run_notice_unqueued: run %s: %s" run.run_id detail
  | Queued ->
    (match
       Record.complete t.record ~run_id:run.run_id (fun previous ->
         { (Option.value previous ~default:completion) with notice = Queued })
     with
     | Ok () -> ()
     | Error detail ->
       Log.Keeper.error ~keeper_name:run.registration.keeper
         "check_run_notice_unrecorded: run %s: %s" run.run_id detail)
;;

(* An interrupted run is told once its sweep has written its completion: until
   then the record may hold a completion that did not read. *)
let tell_if_owed t (run : Record.run) =
  match run.status with
  | Ended ({ notice = Owed; cleanup = Removed | Nothing_made | Left _; _ } as completion) ->
    tell t run completion
  | Ended { notice = Owed; cleanup = Awaiting_sweep; _ } | Ended { notice = Queued; _ } | Running
    -> ()
;;

(* The event of a run's end is handed to the patches, and then the record says
   it was. When either fails the run still owes it and {!settle_owed} repeats
   this: the event keeps its id, so a receiver that has it is not given it
   again. *)
let publish_owed_end t run_id =
  let publish () =
    let open Result.Syntax in
    match Record.find t.record ~run_id with
    | None -> Ok ()
    | Some run ->
      (match unrouted_end run with
       | None -> Ok ()
       | Some (completion, ending) ->
         let registration = run.registration in
         let* () =
           t.publish_end ~happened_at:completion.ended_at
             { run_id
             ; group = registration.group
             ; check = registration.check
             ; keeper_name = registration.keeper
             ; task_id = registration.task
             ; ending
             ; revision_digest = Record.ending_digest ~run_id registration completion
             }
         in
         Record.complete t.record ~run_id (fun previous ->
           { (Option.value previous ~default:completion) with signal = Routed }))
  in
  match
    Owed_signals.publish_once t.owed_ends ~masc_dir:t.masc_dir ~request_id:run_id publish
  with
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.warn "check_run_end_unrouted: run %s still owes its signal: %s" run_id detail
;;

(* Write a run's completion, then wake its Keeper and route its event. The
   completion is known by now, so a server that stops does not keep it from
   the record. *)
let finish t ~run_id ~registration completion =
  match
    Eio.Cancel.protect (fun () ->
      Record.complete t.record ~run_id (fun (_ : Record.completion option) -> completion))
  with
  | Ok () ->
    with_held t (fun held -> Hashtbl.remove held run_id);
    t.on_change ();
    let ended = Record.find t.record ~run_id in
    Option.iter (note_if_unrouted t) ended;
    Option.iter (tell_if_owed t) ended;
    publish_owed_end t run_id
  | Error detail ->
    let first_failure =
      with_held t (fun held ->
        let previous = Hashtbl.find_opt held run_id in
        Hashtbl.replace held run_id { registration; state = Unwritten completion };
        match previous with
        | Some { state = Unwritten _; _ } -> false
        | Some { state = Live _; _ } | None -> true)
    in
    (* The listing reads an unwritten completion as the run's end. A retry
       that fails again changes nothing a reader sees. *)
    if first_failure then t.on_change ();
    Log.Keeper.error "check_run_record_unwritten: run %s: %s" run_id detail
;;

let run_to_end t ~run_id ~registration ~(runnable : runnable) ~box ~stop ~harness ~deliverable
  =
  Fun.protect
    ~finally:(fun () ->
      with_held t (fun held ->
        match Hashtbl.find_opt held run_id with
        | Some { state = Live _; _ } -> Hashtbl.remove held run_id
        | Some { state = Unwritten _; _ } | None -> ()))
    (fun () ->
       (* [run_on] raises only a cancellation: the server is stopping, and a
          restart reads the run back as interrupted. *)
       let report =
         Keeper_check_box_run.run_on ~stop box ~argv:runnable.definition.argv ~harness
           ~deliverable
       in
       finish t ~run_id ~registration
         { Record.ended_at = Time_compat.now ()
         ; outcome =
             outcome_of_box ~record:t.record ~registration ~steps:runnable.definition.steps
               report.outcome
         ; cleanup = cleanup_of_box report.cleanup
         ; notice = Owed
         ; signal = Unrouted
         })
;;

let start t ~sw (request : request) =
  let open Result.Syntax in
  let* runnable =
    runnable request.definition |> Result.map_error (fun unset -> Definition_unset unset)
  in
  let* harness =
    match
      Keeper_check_harness_store.read ~config_root:t.config_root
        ~sha256:runnable.harness_sha256
    with
    | Ok (Some bytes) -> Ok bytes
    | Ok None -> Error (Harness_missing runnable.harness_sha256)
    | Error error -> Error (Harness_unreadable (Keeper_check_harness_store.read_error_to_string error))
  in
  let run_id = Keeper_check_box_run.fresh_run_id () in
  let* box =
    Keeper_check_box_run.admit ?ssh_bin:t.ssh_bin ~base_path:t.base_path
      ~runner:runnable.runner ~run_id ~timeout_sec:runnable.timeout_sec ()
    |> Result.map_error (fun refusal -> Box_refused refusal)
  in
  let id = Keeper_check_box_run.run_id_to_string run_id in
  let registration : Record.registration =
    { keeper = request.keeper
    ; group = request.group
    ; check = request.definition.name
    ; definition_sha256 = runnable.definition_sha256
    ; runner = runnable.runner
    ; place = Keeper_check_box_run.place box
    ; timeout_sec = runnable.timeout_sec
    ; task = request.task
    ; artifacts = List.sort_uniq String.compare request.artifacts
    ; deliverable_sha256 = Agent_core_sha256.digest_string request.deliverable
    ; channel = request.channel
    }
  in
  let chain = Keeper_check_chain.of_registration registration in
  (* The run is reachable by {!cancel} before its row is written, so a cancel
     that reads the row always finds the run. *)
  let stop, resolve = Eio.Promise.create () in
  let* () =
    with_held t (fun held ->
      let in_this_chain =
        Hashtbl.to_seq held
        |> Seq.find (fun ((_ : string), (other : held)) ->
          Keeper_check_chain.equal chain (Keeper_check_chain.of_registration other.registration))
      in
      match in_this_chain with
      | Some (run_id, other) ->
        Error (Check_running { run_id; keeper = other.registration.keeper })
      | None ->
        Hashtbl.replace held id
          { registration; state = Live { stopped = stop; stop = resolve } };
        Ok ())
  in
  match Record.register t.record ~run_id ~started_at:(Time_compat.now ()) registration with
  | exception exn ->
    (* The turn was cancelled while it waited to write, so there is no row and
       no run. The chain must not stay taken by it. *)
    let backtrace = Printexc.get_raw_backtrace () in
    with_held t (fun held -> Hashtbl.remove held id);
    Printexc.raise_with_backtrace exn backtrace
  | Error detail ->
    with_held t (fun held -> Hashtbl.remove held id);
    Error (Record_unwritten detail)
  | Ok () ->
    t.on_change ();
    (* The fiber lives on the server's switch, so nothing but a cancellation
       may leave it. *)
    Eio.Fiber.fork ~sw (fun () ->
      match
        run_to_end t ~run_id:id ~registration ~runnable ~box ~stop ~harness
          ~deliverable:request.deliverable
      with
      | () -> ()
      | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
      | exception exn ->
        Log.Keeper.error "check_run_fiber_raised: run %s: %s" id (Printexc.to_string exn));
    Ok run_id
;;

type cancel_request =
  | Keeper_cancel of string
  | Operator_cancel

type cancel_result =
  | Stop_requested
  | Already_ended
  | Not_callers_run
  | Unknown_run

let cancel t ~run_id request =
  let allowed keeper =
    match request with
    | Keeper_cancel asking -> String.equal asking keeper
    | Operator_cancel -> true
  in
  let by : Record.canceller =
    match request with
    | Keeper_cancel _ -> By_keeper
    | Operator_cancel -> By_operator
  in
  match with_held t (fun held -> Hashtbl.find_opt held run_id) with
  | Some { registration; state = Live running } ->
    if not (allowed registration.keeper)
    then Not_callers_run
    else (
      (* A second cancel finds the stop already resolved; the first one's
         canceller stands. *)
      if Eio.Promise.try_resolve running.stop by then t.on_change ();
      Stop_requested)
  | Some { state = Unwritten _; _ } | None ->
    (* Not running in this server, whatever the record says. *)
    (match Record.find t.record ~run_id with
     | None -> Unknown_run
     | Some run ->
       if not (allowed run.registration.keeper) then Not_callers_run else Already_ended)
;;

let stop_requested t ~run_id =
  match with_held t (fun held -> Hashtbl.find_opt held run_id) with
  | Some { state = Live running; _ } -> Eio.Promise.peek running.stopped
  | Some { state = Unwritten _; _ } | None -> None
;;

module String_map = Map.Make (String)

module Slug_set = Set.Make (struct
    type t = Patchbay_first_class.slug

    let compare = Patchbay_first_class.compare_slug
  end)

let group_runs t ~group ~checks =
  let unwritten =
    with_held t (fun held ->
      Hashtbl.fold
        (fun run_id { state; registration = (_ : Record.registration) } found ->
           match state with
           | Unwritten completion -> String_map.add run_id completion found
           | Live _ -> found)
        held String_map.empty)
  in
  let as_known (run : Record.run) =
    match run.status, String_map.find_opt run.run_id unwritten with
    | Running, Some completion -> { run with status = Ended completion }
    | Running, None | Ended _, (Some _ | None) -> run
  in
  (* From the newest start: the first ended run of a check met is its last. *)
  let (_ : Slug_set.t), oldest_first =
    List.fold_right
      (fun (run : Record.run) (checks_seen, kept) ->
         if not (Patchbay_first_class.equal_slug run.registration.group group)
         then checks_seen, kept
         else (
           let run = as_known run in
           let check = run.registration.check in
           match run.status with
           | Running -> checks_seen, run :: kept
           | Ended _ ->
             if
               List.exists (Patchbay_first_class.equal_slug check) checks
               && not (Slug_set.mem check checks_seen)
             then Slug_set.add check checks_seen, run :: kept
             else checks_seen, kept))
      (Record.runs_in_start_order t.record)
      (Slug_set.empty, [])
  in
  List.rev oldest_first
;;

let sweep_one t (run : Record.run) (interrupted : Record.completion) =
  let cleanup : Record.cleanup =
    match Keeper_check_box_run.run_id_of_string run.run_id with
    | Error detail -> Left detail
    | Ok run_id ->
      (match
         Keeper_check_box_run.admit ?ssh_bin:t.ssh_bin ~base_path:t.base_path
           ~runner:run.registration.runner ~run_id
           ~timeout_sec:run.registration.timeout_sec ()
       with
       | Error refusal -> Left (Keeper_check_box_run.refusal_to_string refusal)
       | Ok box ->
         (* Removing a path that is not there succeeds, so a runner that now
            names another account or root would be reported as removed. *)
         if Keeper_check_box_run.place box = run.registration.place
         then cleanup_of_box (Keeper_check_box_run.remove_folder box)
         else
           Left
             (Printf.sprintf
                "check_run_box_moved: runner %s now names another account or root than when the run started"
                run.registration.runner))
  in
  (* Nothing else writes a run whose folder awaits the sweep. *)
  finish t ~run_id:run.run_id ~registration:run.registration { interrupted with cleanup }
;;

let sweep_pending t =
  match Record.replay_reached_end t.record, Record.unreadable_rows t.record with
  | false, _ ->
    Log.Keeper.error
      "check_run_sweep_skipped: startup could not read %s to the end; inspect the file before retrying"
      Record.storage_filename
  | true, 0 ->
    List.iter
      (fun (run : Record.run) ->
         match run.status with
         | Ended ({ cleanup = Awaiting_sweep; _ } as interrupted) -> sweep_one t run interrupted
         | Ended { cleanup = Removed | Nothing_made | Left _; _ } | Running -> ())
      (Record.runs t.record)
  | true, rows ->
    (* One of them may be the completion of a run that reads as interrupted.
       A row written now would be the later one and hide it. *)
    Log.Keeper.error
      "check_run_sweep_skipped: %d rows of %s do not read, so no interrupted run is settled; stop the server and run deployment_preflight_helper cut-run-registries"
      rows Record.storage_filename
;;

let sweep t =
  if Atomic.compare_and_set t.sweeping false true
  then
    Fun.protect
      ~finally:(fun () -> Atomic.set t.sweeping false)
      (fun () -> sweep_pending t)
;;

let settle_owed t =
  if Atomic.compare_and_set t.settling false true
  then
    Fun.protect
      ~finally:(fun () -> Atomic.set t.settling false)
      (fun () ->
         with_held t (fun held ->
           Hashtbl.fold
             (fun run_id { state; registration } owed ->
                match state with
                | Unwritten completion -> (run_id, registration, completion) :: owed
                | Live _ -> owed)
             held [])
         |> List.iter (fun (run_id, registration, completion) ->
           finish t ~run_id ~registration completion);
         List.iter (tell_if_owed t) (Record.runs t.record);
         List.iter (publish_owed_end t)
           (Owed_signals.listed t.owed_ends ~masc_dir:t.masc_dir))
;;

let installed : t option Atomic.t = Atomic.make None
let not_installed = "check_runs_unavailable: this server has no check run service"

let boot ~base_path ~on_change ~publish_end =
  let path =
    Filename.concat (Common.masc_dir_from_base_path ~base_path) Record.storage_filename
  in
  let service = create ~base_path ~record:(Record.replay path) ~on_change ~publish_end () in
  if Atomic.compare_and_set installed None (Some service)
  then Ok service
  else Error `Already_installed
;;

let global () = Atomic.get installed
