(* See the interface. *)

module Shutdown = Masc.Shutdown
module Sse = Masc.Sse

let signal_poll_interval_s = 0.05
let board_flush_timeout_s = 2.0

type t =
  { startup_config : Shutdown.config
  ; signal : Shutdown.signal option Atomic.t
  ; watchdog : Shutdown.watchdog option Atomic.t
  }

let create ~startup_config =
  { startup_config; signal = Atomic.make None; watchdog = Atomic.make None }

(* A signal handler does the minimum async-signal-safe work: mark the sticky
   global flag so any fiber that observes [Eio.Cancel.Cancelled] before the
   waiting fiber wakes up can still classify itself as a graceful drop
   ([Keeper_registry_types_failure.fiber_drop_cause]: [Graceful_shutdown]),
   then leave the signal for that fiber. [Atomic.set]/[Atomic.get] are
   lock-free and signal-safe. *)
let request t signal =
  Shutdown.mark_shutting_down ();
  Runtime_codex_process.mark_shutting_down ();
  if Option.is_none (Atomic.get t.signal) then Atomic.set t.signal (Some signal)

let install_signal_handlers t =
  Sys.set_signal Sys.sigterm (Sys.Signal_handle (fun _ -> request t Shutdown.Sigterm));
  Sys.set_signal Sys.sigint (Sys.Signal_handle (fun _ -> request t Shutdown.Sigint))

let rec await_signal t ~clock =
  match Atomic.exchange t.signal None with
  | Some signal -> signal
  | None ->
    Eio.Time.sleep clock signal_poll_interval_s;
    await_signal t ~clock

let live_config t =
  match Shutdown.config_from_env_result () with
  | Ok config -> config
  | Error error ->
    Log.Server.warn
      "[Shutdown] Invalid live shutdown configuration (%s); using startup fallback"
      (Shutdown.config_error_to_string error);
    t.startup_config

(* [started_at] is when the signal was taken: a line of a phase says how long
   the phase took and how long the whole shutdown has taken. *)
type run =
  { config : Shutdown.config
  ; signal_name : string
  ; started_at : float
  }

let elapsed_since started_at = Unix.gettimeofday () -. started_at
let active_connections = Server_mcp_transport_http_conn.active_session_count

(* One part of a phase. A part that fails, or that a timeout has cut with
   [Eio.Time.Timeout], is logged, and the shutdown goes on without it. *)
let logged run ~part ~when_cut action =
  let started_at = Unix.gettimeofday () in
  match action () with
  | () ->
    Log.Server.info "[Shutdown] Phase %s: done (%.2fs, total=%.1fs) [active conn: %d]"
      part (elapsed_since started_at) (elapsed_since run.started_at)
      (active_connections ())
  | exception Eio.Time.Timeout ->
    Log.Server.warn "[Shutdown] Phase %s: timeout after %.1fs; %s (total=%.1fs)"
      part (elapsed_since started_at) when_cut (elapsed_since run.started_at)
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Server.warn "[Shutdown] Phase %s: failed after %.2fs: %s"
      part (elapsed_since started_at) (Printexc.to_string exn)

let bounded run ~clock ~timeout_s ~part ~when_cut action =
  logged run ~part ~when_cut (fun () ->
    Eio.Time.with_timeout_exn clock timeout_s action)

let shutdown_event = "notifications/shutdown"

let notify_clients run ~clock =
  let started_at = Unix.gettimeofday () in
  Masc.Sse_announcement.send ~event:shutdown_event (fun () ->
    Sse.broadcast ~about:Sse.About.Workspace
      (`Assoc
        [ "jsonrpc", `String "2.0"
        ; "method", `String shutdown_event
        ; ( "params"
          , `Assoc
              [ "reason", `String run.signal_name
              ; "message", `String "Server is shutting down, please reconnect"
              ] )
        ]));
  (* Each subscriptions/listen stream gets its cancellation and completion
     result now, while its sender can still write them; the delay below lets
     them go out before the switch is cancelled. A listen opened from here on
     gets them after its acknowledgement. *)
  let listens =
    Mcp_subscriptions.shut_down ~reason:("server shutdown: " ^ run.signal_name)
  in
  List.iter
    (fun exn ->
      Log.Server.warn "[Shutdown] subscriptions/listen closing failed: %s"
        (Printexc.to_string exn))
    listens.Mcp_subscriptions.failed;
  Log.Server.info
    "[Shutdown] Phase 1/4 NOTIFY: sent to %d SSE clients, handed the closing to %d subscriptions/listen streams (%d refused, %d failed) (%.2fs) [active conn: %d]"
    (Sse.client_count ())
    listens.Mcp_subscriptions.closed
    listens.Mcp_subscriptions.refused
    (List.length listens.Mcp_subscriptions.failed)
    (elapsed_since started_at)
    (active_connections ());
  Eio.Time.sleep clock run.config.notify_delay_s

(* The time for the cleanup that follows the Keeper stop. What a slow stop has
   left before the process deadline goes to the Board flush first. *)
let cleanup_timeout_s run =
  run.config.force_timeout_s -. elapsed_since run.started_at -. board_flush_timeout_s
  |> Float.min run.config.cleanup_timeout_s
  |> Float.max 0.

(* The hooks stop the Keeper owners first, and the cleanup timeout starts for
   the hooks after that stop. Native Lane Add-on instances are detached beside
   the hooks, under the configured timeout from the start of the phase, by the
   binary that wrote their cleanup descriptors. There is no room after the Board
   flush: the switch cancel that follows takes seconds more before the process
   deadline is disarmed. A detach the timeout cuts short leaves its binding for
   the next server. The last Hive usage report goes out beside them too, while
   the connection pool's switch is alive. *)
let run_hooks run ~clock =
  let timeout_s = run.config.cleanup_timeout_s in
  Log.Server.info
    "[Shutdown] Phase 2/4 HOOKS: starting (Keeper stop first, cleanup timeout=%.1fs)"
    timeout_s;
  let part name ~when_cut action () =
    bounded run ~clock ~timeout_s ~part:("2/4 " ^ name) ~when_cut action
  in
  let hive_usage =
    Masc.Shutdown_hooks.hive_usage_send ()
    |> Option.map (part "HIVE" ~when_cut:"the send goes on until the server cancel")
    |> Option.to_list
  in
  Eio.Fiber.all
    ((fun () ->
        logged run ~part:"2/4 HOOKS" ~when_cut:"proceeding" (fun () ->
          Masc.Shutdown_hooks.run_all ~clock
            ~cleanup_timeout_s:(fun () -> cleanup_timeout_s run)))
     :: part "LANE" ~when_cut:"the next server recovers what is left"
          Masc.Shutdown_hooks.run_lane_addon_shutdown
     :: hive_usage)

let flush_board run ~clock =
  Log.Server.info "[Shutdown] Phase 3/4 BOARD: flush starting (timeout=%.1fs)"
    board_flush_timeout_s;
  bounded run ~clock ~timeout_s:board_flush_timeout_s ~part:"3/4 BOARD"
    ~when_cut:"proceeding" Masc.Board_dispatch.flush

let log_signal_kind = function
  | Shutdown.Sigterm -> Log.Sigterm
  | Shutdown.Sigint -> Log.Sigint

let run_when_signalled t ~clock =
  let signal = await_signal t ~clock in
  let config = live_config t in
  let run =
    { config; signal_name = Shutdown.signal_name signal; started_at = Unix.gettimeofday () }
  in
  Atomic.set t.watchdog
    (Some
       (Shutdown.start_process_deadline_watchdog_or_exit ~timeout_s:config.force_timeout_s));
  Log.Server.info
    ~diagnostic_kind:(Log.External_signal (log_signal_kind signal))
    "[MASC] Received %s, shutting down gracefully (timeout=%.0fs, hard_exit=%d)..."
    run.signal_name config.force_timeout_s Shutdown.process_deadline_exit_code;
  notify_clients run ~clock;
  run_hooks run ~clock;
  flush_board run ~clock;
  Log.Server.info "[Shutdown] Phase 4/4 CANCEL: server cancel (total=%.1fs) [active conn: %d]"
    (elapsed_since run.started_at) (active_connections ())

let disarm t =
  match Atomic.get t.watchdog with
  | None -> ()
  | Some watchdog ->
    (match Shutdown.disarm_deadline_watchdog watchdog with
     | Shutdown.Disarmed | Shutdown.Already_disarmed -> ()
     | Shutdown.Already_fired -> Shutdown.await_deadline_watchdog watchdog)
