module Native = Native_file_change
module Refresh = Verification_report_laws.Refresh
module Retry = Server_observation_retry

type topic = Sse_event.Types.dashboard_observation_topic

module Make (Error : sig
  type t
  val native : Native.error -> t
  val describe : t -> string
end) = struct
  type state = Starting | Available | Unavailable of Error.t | Stopped

  let state = Atomic.make Starting

  let health_json () =
    let status, action, reasons = match Atomic.get state with
      | Starting -> "unavailable", false, [ "kernel file observation is starting" ]
      | Available -> "ok", false, []
      | Unavailable error -> "unavailable", true, [ Error.describe error ]
      | Stopped -> "unavailable", false, [ "kernel file observation is stopped" ]
    in
    `Assoc [ "status", `String status; "operator_action_required", `Bool action;
      "status_reasons", `List (List.map (fun reason -> `String reason) reasons) ]
  ;;

  let start ~sw ~mono_clock ~report ~all ~scan ~equal ~targets ~inspect =
    let announce (topics : topic list) =
      List.iter Dashboard_observation_commit.process_written topics in
    let update next =
      let prior = Atomic.exchange state next in
      if prior <> next then begin
        report next;
        match next with
        | Unavailable _ -> announce all
        | Starting | Available | Stopped -> ()
      end
    in
    update Starting;
    Eio.Fiber.fork_daemon ~sw (fun () ->
      let owned = ref None in
      let release () = Option.iter Native.close !owned; owned := None in
      let inventory () = Systhread_host.run ~label:__FUNCTION__ scan in
      let rec apply delay current event =
        match Refresh.decide all current event with
        | Listen (generation, topics) ->
          update Available;
          announce topics;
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
          match Native.create ~sw ~targets:(targets plan) with
          | Error error -> step (Failed (Error.native error))
          | Ok fresh ->
            (* Arm before releasing the previous descriptors. Recheck
               bindings before accepting any batch from this generation. *)
            release ();
            owned := Some fresh;
            match inventory () with
            | Error error -> step (Failed error)
            | Ok after -> step (Armed ((fresh, plan), equal plan after))
      and observe ((watcher, plan) as generation) =
        let step = apply Retry.initial_delay_s (Some generation) in
        match Native.await watcher with
        | Error error -> step (Failed (Error.native error))
        | Ok (Coverage_lost _) -> step Lost
        | Ok (Changed changed) ->
          match inspect plan changed with
          | Error error -> step (Failed error)
          | Ok (topics, drift) -> step (Batch (topics, drift))
      in
      Fun.protect ~finally:(fun () -> release (); Atomic.set state Stopped)
        (fun () -> establish Retry.initial_delay_s))
  ;;
end
