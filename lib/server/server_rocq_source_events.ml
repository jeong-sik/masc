module Native = Native_file_change
module Plan = Server_rocq_source_plan
module Refresh = Verification_report_laws.Refresh
module Retry = Server_observation_retry

type error = Native of Native.error | Filesystem of Unix.error

let describe = function
  | Native error -> Native.error_to_string error
  | Filesystem error -> "Rocq source inventory: " ^ Unix.error_message error
;;

type state = Starting | Available | Unavailable of error | Stopped

(* One process publishes coverage. Retire the previous worker through
   its promise, so that only its own fiber closes the native handles. *)
type publication =
  { owner : unit Eio.Promise.u option
  ; coverage : state
  }

let state = Atomic.make { owner = None; coverage = Starting }

let owns worker publication =
  match publication.owner with
  | None -> false
  | Some owner -> owner == worker
;;

(* There is only one writer inside a worker. A failed CAS means a
   successor acquired the slot, so do not retry against that successor. *)
let publish worker coverage =
  let observed = Atomic.get state in
  match Runtime_concurrency_laws.settle_slot (owns worker observed) (Published coverage) with
  | Preserve | Evict -> None
  | Install coverage ->
    let owner = match coverage with
      | Stopped -> None
      | Starting | Available | Unavailable _ -> observed.owner in
    if Atomic.compare_and_set state observed {owner; coverage}
    then Some observed.coverage
    else None
;;

let health_json () =
  let status, action, reasons = match (Atomic.get state).coverage with
    | Starting -> "unavailable", false, [ "kernel file observation is starting" ]
    | Available -> "ok", false, []
    | Unavailable error -> "unavailable", true, [ describe error ]
    | Stopped -> "unavailable", false, [ "kernel file observation is stopped" ]
  in
  `Assoc [ "status", `String status; "operator_action_required", `Bool action;
    "status_reasons", `List (List.map (fun reason -> `String reason) reasons) ]
;;

let start ~sw ~mono_clock ~report =
  let announce () = Dashboard_observation_commit.process_written `Verification_rocq in
  let filesystem error = Filesystem error in
  let scan () = Result.map_error filesystem (Plan.scan ()) in
  let inspect plan changed =
    let files, directories = List.partition (fun (target : Native.target) ->
      target.kind = Native.File) changed in
    let notice = if List.is_empty files then Refresh.Unchanged else Refresh.Invalidate in
    match directories with
    | [] -> Ok (notice, false)
    | _ :: _ ->
      Systhread_host.run ~label:__FUNCTION__ (fun () -> Plan.drift plan directories)
      |> Result.map_error filesystem
      |> Result.map (fun drift -> notice, drift)
  in
  let retired, worker = Eio.Promise.create () in
  let current () = owns worker (Atomic.get state) in
  let update next =
    match publish worker next with
    | None -> false
    | Some prior ->
      if prior <> next then (
        report next;
        match next with
        | Unavailable _ -> if current () then announce ()
        | Starting | Available | Stopped -> ());
      current ()
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let previous = Atomic.exchange state {owner = Some worker; coverage = Starting} in
    let owned = ref None in
    let release () = Option.iter Native.close !owned; owned := None in
    let inventory () = Systhread_host.run ~label:__FUNCTION__ scan in
    let rec apply delay current event =
      match Refresh.decide current event with
      | Listen (generation, notice) ->
        if not (update Available) then `Stop_daemon
        else (
          (match notice with Invalidate -> announce () | Unchanged -> ());
          Eio.Fiber.yield ();
          observe generation)
      | Rebind ->
        if not (update Starting) then `Stop_daemon
        else (
          Eio.Fiber.yield ();
          establish Retry.initial_delay_s)
      | Retry error ->
        release ();
        if not (update (Unavailable error)) then `Stop_daemon
        else (
          Eio.Time.Mono.sleep mono_clock delay;
          establish (Retry.next_delay_s delay))
    and establish delay =
      let step = apply delay None in
      match inventory () with
      | Error error -> step (Failed error)
      | Ok plan ->
        match Native.create ~sw ~targets:(Plan.targets plan) with
        | Error error -> step (Failed (Native error))
        | Ok fresh ->
          (* Arm before releasing the previous descriptors. Recheck
             bindings before accepting any batch from this generation. *)
          release ();
          owned := Some fresh;
          match inventory () with
          | Error error -> step (Failed error)
          | Ok after -> step (Armed ((fresh, plan), Plan.equal plan after))
    and observe ((watcher, plan) as generation) =
      let step = apply Retry.initial_delay_s (Some generation) in
      match Native.await watcher with
      | Error error -> step (Failed (Native error))
      | Ok (Coverage_lost _) -> step Lost
      | Ok (Changed changed) ->
        match inspect plan changed with
        | Error error -> step (Failed error)
        | Ok (notice, drift) -> step (Batch (notice, drift))
    in
    Fun.protect
      ~finally:(fun () ->
        ignore (publish worker Stopped);
        release ())
      (fun () ->
        Option.iter (fun stop -> Eio.Promise.resolve stop ()) previous.owner;
        Eio.Fiber.first
          (fun () -> Eio.Promise.await retired; `Stop_daemon)
          (fun () ->
            if previous.coverage <> Starting then report Starting;
            if current () then establish Retry.initial_delay_s else `Stop_daemon)))
;;
