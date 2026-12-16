module Record = Keeper_check_run_record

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
  ; harness_sha256 : string
  ; timeout_sec : int
  ; definition_sha256 : string
  }

let sha256_hex bytes = Agent_core_sha256.(digest_string bytes |> to_hex)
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
        ; `String harness_sha256
        ; `Int timeout_sec
        ; strings definition.argv
        ; strings definition.steps
        ]
      |> Yojson.Safe.to_string
      |> sha256_hex
    in
    Ok { definition; runner; harness_sha256; timeout_sec; definition_sha256 }
;;

(* A running run, as {!cancel} reaches it. [stop] is resolved at most once. *)
type live =
  { keeper : string
  ; stop : Record.canceller Eio.Promise.u
  }

type t =
  { base_path : string
  ; ssh_bin : string option
  ; record : Record.t
  ; blobs : Tool_blob_store.t
  ; live : (string, live) Hashtbl.t
  ; live_mutex : Stdlib.Mutex.t
  ; sweeping : bool Atomic.t
  }

let create ?ssh_bin ~base_path ~record ~blobs () =
  { base_path
  ; ssh_bin
  ; record
  ; blobs
  ; live = Hashtbl.create 8
  ; live_mutex = Stdlib.Mutex.create ()
  ; sweeping = Atomic.make false
  }
;;

let record t = t.record

let with_live t f = Stdlib.Mutex.protect t.live_mutex (fun () -> f t.live)

type request =
  { keeper : string
  ; group : string
  ; definition : Keeper_group_check.t
  ; task : string
  ; artifacts : string list
  ; deliverable : string
  }

type start_refusal =
  | Definition_unset of unset
  | Harness_missing of string
  | Harness_unreadable of string
  | Box_refused of Keeper_check_box_run.refusal
  | Record_unwritten of string

let start_refusal_to_string = function
  | Definition_unset unset -> unset_to_string unset
  | Harness_missing sha256 ->
    Printf.sprintf "Harness_missing: no harness bundle %s in the blob store" sha256
  | Harness_unreadable detail -> "Harness_unreadable: " ^ detail
  | Box_refused refusal -> Keeper_check_box_run.refusal_to_string refusal
  | Record_unwritten detail -> "Record_unwritten: " ^ detail
;;

let cleanup_of_box : Keeper_check_box_run.cleanup -> Record.cleanup = function
  | Removed -> Removed
  | Nothing_made -> Nothing_made
  | Left reason -> Left reason
;;

let outcome_of_box ~steps : Record.canceller Keeper_check_box_run.outcome -> Record.outcome
  = function
  | Exited { status; stdout; stderr = _ } ->
    (match Keeper_check_verdict.of_output ~steps stdout with
     | Ok verdict -> Judged { verdict; status }
     | Error reason -> Not_judged { reason; status })
  | Timed_out { stdout = _; stderr = _ } -> Timed_out
  | Box_failed { step; reason } -> Box_failed { step; reason }
  | Command_unreached reason -> Command_unreached reason
  | Stopped by -> Cancelled by
  | Raised detail -> Run_raised detail
;;

(* The run has its result by now, so a server that stops does not keep it from
   the record. *)
let finish t ~run_id completion =
  match
    Eio.Cancel.protect (fun () ->
      Record.complete t.record ~run_id (fun (_ : Record.completion option) -> completion))
  with
  | Ok () -> ()
  | Error detail ->
    (* The run has ended but the record still says it runs; a restart reads it
       back as interrupted. *)
    Log.Keeper.error "check_run_record_unwritten: run %s: %s" run_id detail
;;

let run_to_end t ~run_id ~(runnable : runnable) ~box ~stop ~harness ~deliverable =
  Fun.protect
    ~finally:(fun () -> with_live t (fun live -> Hashtbl.remove live run_id))
    (fun () ->
       (* [run_on] raises only a cancellation: the server is stopping, and a
          restart reads the run back as interrupted. *)
       let report =
         Keeper_check_box_run.run_on ~stop box ~argv:runnable.definition.argv ~harness
           ~deliverable
       in
       finish t ~run_id
         { Record.ended_at = Time_compat.now ()
         ; outcome = outcome_of_box ~steps:runnable.definition.steps report.outcome
         ; cleanup = cleanup_of_box report.cleanup
         })
;;

let start t ~sw (request : request) =
  let open Result.Syntax in
  let* runnable =
    runnable request.definition |> Result.map_error (fun unset -> Definition_unset unset)
  in
  let* harness =
    match Tool_blob_store.fetch t.blobs ~sha256:runnable.harness_sha256 with
    | Ok (Some bytes) -> Ok bytes
    | Ok None -> Error (Harness_missing runnable.harness_sha256)
    | Error error -> Error (Harness_unreadable (Tool_blob_store.fetch_error_to_string error))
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
    ; check = Patchbay_first_class.slug_to_string request.definition.name
    ; definition_sha256 = runnable.definition_sha256
    ; runner = runnable.runner
    ; place = Keeper_check_box_run.place box
    ; timeout_sec = runnable.timeout_sec
    ; task = request.task
    ; artifacts = List.sort_uniq String.compare request.artifacts
    ; deliverable_sha256 = sha256_hex request.deliverable
    }
  in
  (* The run is reachable by {!cancel} before its row is written, so a cancel
     that reads the row always finds the run. *)
  let stop, resolve = Eio.Promise.create () in
  with_live t (fun live ->
    Hashtbl.replace live id ({ keeper = request.keeper; stop = resolve } : live));
  match Record.register t.record ~run_id ~started_at:(Time_compat.now ()) registration with
  | Error detail ->
    with_live t (fun live -> Hashtbl.remove live id);
    Error (Record_unwritten detail)
  | Ok () ->
    (* The fiber lives on the server's switch, so nothing but a cancellation
       may leave it. *)
    Eio.Fiber.fork ~sw (fun () ->
      match
        run_to_end t ~run_id:id ~runnable ~box ~stop ~harness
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
  match with_live t (fun live -> Hashtbl.find_opt live run_id) with
  | Some running ->
    if not (allowed running.keeper)
    then Not_callers_run
    else (
      (* A second cancel finds the stop already resolved; the first one's
         canceller stands. *)
      ignore (Eio.Promise.try_resolve running.stop by : bool);
      Stop_requested)
  | None ->
    (* Not running in this server. A run still running in the record has
       ended here, but its completion was not written. *)
    (match Record.find t.record ~run_id with
     | None -> Unknown_run
     | Some run ->
       if not (allowed run.registration.keeper) then Not_callers_run else Already_ended)
;;

let sweep_one t (run : Record.run) =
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
  match
    Record.complete t.record ~run_id:run.run_id (fun previous ->
      match previous with
      | Some completion -> { completion with cleanup }
      | None -> { Record.ended_at = Time_compat.now (); outcome = Interrupted; cleanup })
  with
  | Ok () -> ()
  | Error detail ->
    Log.Keeper.error "check_run_sweep_unrecorded: run %s: %s" run.run_id detail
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
         | Ended { cleanup = Awaiting_sweep; _ } -> sweep_one t run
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

let installed : t option Atomic.t = Atomic.make None

let boot ~base_path =
  let path =
    Filename.concat (Common.masc_dir_from_base_path ~base_path) Record.storage_filename
  in
  let service =
    create ~base_path ~record:(Record.replay path)
      ~blobs:(Tool_blob_store.create ~base_path) ()
  in
  if Atomic.compare_and_set installed None (Some service)
  then Ok service
  else Error `Already_installed
;;

let global () = Atomic.get installed
