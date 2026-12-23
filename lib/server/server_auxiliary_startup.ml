type component =
  | Ready_notification
  | Scheduler_probe
  | Heap_roots
  | Owner_lanes
  | Discord_gateway
  | Slack_gateway
  | Imessage_gateway
  | Telegram_gateway
  | Startup_banner
  | Task_history_prewarm

type starts =
  { ready_notification : unit -> unit
  ; scheduler_probe : unit -> unit
  ; heap_roots : unit -> unit
  ; owner_lanes : unit -> unit
  ; discord_gateway : unit -> unit
  ; slack_gateway : unit -> unit
  ; imessage_gateway : unit -> unit
  ; telegram_gateway : unit -> unit
  ; startup_banner : unit -> unit
  ; task_history_prewarm : unit -> unit
  }

type failure =
  { cause : exn
  ; backtrace : Printexc.raw_backtrace
  }

type attempt = Not_attempted | Starting | Returned | Failed of failure | Cancelled

module Components = Map.Make (struct
  type t = component
  let component_rank = function
    | Ready_notification -> 0
    | Scheduler_probe -> 1
    | Heap_roots -> 2
    | Owner_lanes -> 3
    | Discord_gateway -> 4
    | Slack_gateway -> 5
    | Imessage_gateway -> 6
    | Telegram_gateway -> 7
    | Startup_banner -> 8
    | Task_history_prewarm -> 9
  let compare a b = Int.compare (component_rank a) (component_rank b)
end)

type t = { state : attempt Components.t Atomic.t }
let create () = { state = Atomic.make Components.empty }
let global = create ()

let component_name = function
  | Ready_notification -> "ready_notification"
  | Scheduler_probe -> "scheduler_probe"
  | Heap_roots -> "heap_roots"
  | Owner_lanes -> "owner_lanes"
  | Discord_gateway -> "discord_gateway"
  | Slack_gateway -> "slack_gateway"
  | Imessage_gateway -> "imessage_gateway"
  | Telegram_gateway -> "telegram_gateway"
  | Startup_banner -> "startup_banner"
  | Task_history_prewarm -> "task_history_prewarm"

let bindings starts =
  [ Ready_notification, starts.ready_notification
  ; Scheduler_probe, starts.scheduler_probe
  ; Heap_roots, starts.heap_roots
  ; Owner_lanes, starts.owner_lanes
  ; Discord_gateway, starts.discord_gateway
  ; Slack_gateway, starts.slack_gateway
  ; Imessage_gateway, starts.imessage_gateway
  ; Telegram_gateway, starts.telegram_gateway
  ; Startup_banner, starts.startup_banner
  ; Task_history_prewarm, starts.task_history_prewarm
  ]

let components starts = List.map fst (bindings starts)
let snapshot t = Components.bindings (Atomic.get t.state)

let set t component attempt =
  Atomic_util.update t.state (Components.add component attempt)

let check_cancellation () =
  match Eio_guard.execution_context () with
  | Eio_fiber -> Eio.Fiber.check ()
  | Non_eio -> ()

let run_all t starts =
  let ordered = bindings starts in
  Atomic.set t.state
    (List.fold_left
       (fun state (component, _) -> Components.add component Not_attempted state)
       Components.empty ordered);
  let rec run failures = function
    | [] ->
        check_cancellation ();
        List.rev failures
    | (component, start) :: rest ->
        check_cancellation ();
        set t component Starting;
        match start () with
        | () ->
            set t component Returned;
            run failures rest
        | exception cause ->
            let backtrace = Printexc.get_raw_backtrace () in
            (match cause with
             | Eio.Cancel.Cancelled _ ->
                 set t component Cancelled;
                 Printexc.raise_with_backtrace cause backtrace
             | _ ->
                 let failure = { cause; backtrace } in
                 set t component (Failed failure);
                 run ((component, failure) :: failures) rest)
  in
  run [] ordered

let phase = function
  | Not_attempted -> "not_attempted"
  | Starting -> "starting"
  | Returned -> "returned"
  | Failed _ -> "failed"
  | Cancelled -> "cancelled"

let to_yojson t =
  let observed = snapshot t in
  let failed, incomplete =
    List.fold_left
      (fun (failed, incomplete) (component, attempt) ->
        match attempt with
        | Failed _ -> (component :: failed, incomplete)
        | Not_attempted | Starting | Cancelled -> (failed, true)
        | Returned -> (failed, incomplete))
      ([], observed = []) observed
  in
  let failed = List.rev failed in
  let status =
    match failed, incomplete with
    | _ :: _, _ -> "degraded"
    | [], true -> "warming"
    | [], false -> "ok"
  in
  let reasons =
    List.map (fun component -> `String (component_name component ^ ":start_failed")) failed
  in
  `Assoc
    [ "status", `String status
    ; "status_reasons", `List reasons
    ; "operator_action_required", `Bool (failed <> [])
    ; "operator_action_reasons", `List reasons
    ; "components", `List
        (List.map
           (fun (component, attempt) ->
             `Assoc
               [ "component", `String (component_name component)
               ; "phase", `String (phase attempt)
               ])
           observed)
    ]
