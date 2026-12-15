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

let state = Atomic.make Starting

let health_json () =
  let status, action, reasons = match Atomic.get state with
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
  let update next =
    let prior = Atomic.exchange state next in
    if prior <> next then begin
      report next;
      match next with
      | Unavailable _ -> announce ()
      | Starting | Available | Stopped -> ()
    end
  in
  update Starting;
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let owned = ref None in
    let release () = Option.iter Native.close !owned; owned := None in
    let inventory () = Systhread_host.run ~label:__FUNCTION__ scan in
    let rec apply delay current event =
      match Refresh.decide current event with
      | Listen (generation, notice) ->
        update Available;
        (match notice with Invalidate -> announce () | Unchanged -> ());
        Eio.Fiber.yield ();
        observe generation
      | Rebind ->
        update Starting;
        Eio.Fiber.yield ();
        establish Retry.initial_delay_s
      | Retry error ->
        release ();
        update (Unavailable error);
        Eio.Time.Mono.sleep mono_clock delay;
        establish (Retry.next_delay_s delay)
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
    Fun.protect ~finally:(fun () -> release (); Atomic.set state Stopped)
      (fun () -> establish Retry.initial_delay_s))
;;
