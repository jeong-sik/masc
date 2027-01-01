module Remote = Keeper_sandbox_remote
module Request = Remote.Stdio_request
module Stderr = Keeper_sandbox_remote_stderr

type 'e failure =
  | Refused of Request.refusal
  | Dispatch_declined of 'e
  | Process_unavailable of Process_eio.stdio_refusal
  | Guest_unavailable of Keeper_guest_socket.stdio_error
  | Runtime_unavailable of string
  | Connection_not_ready of string
  | Host_timeout

exception Not_ready of string

(* Raised, not returned: a callback that returns has its session closed by
   end of input, which an ssh client that is still connecting does not read.
   One that raises has its client stopped. *)
let await_ready clock ~within_sec input =
  let not_ready cause =
    raise (Not_ready (Remote.request_not_ready ~waited_sec:within_sec cause))
  in
  match
    Eio.Time.with_timeout clock within_sec (fun () ->
      Ok (Eio_process_capture.read_first_line input ~expected:Remote.ready_line))
  with
  | Ok Eio_process_capture.Expected_line -> ()
  | Ok (Eio_process_capture.Other_line line) ->
    not_ready (Keeper_ssh_connection.Other_first_line line)
  | Ok Eio_process_capture.No_line -> not_ready (Keeper_ssh_connection.Ended_before_ready None)
  | Error `Timeout -> not_ready Keeper_ssh_connection.Ready_line_late
;;

let with_stdio prepared ~on_dispatch ~on_receipt ~on_stderr_chunk
    ~on_stdout_tail use =
  let observation = ref (Remote.Execution_unavailable Remote.Request_not_sent) in
  let notify () =
    match Fs_compat.execution_context () with
    | Fs_compat.Eio_fiber -> Eio.Cancel.protect (fun () -> on_receipt !observation)
    | Fs_compat.Non_eio -> on_receipt !observation
  in
  let run_launch runtime (launch : Request.launch) =
    let request_written = ref false in
    let on_request_write () =
      request_written := true;
      (* A failed first write can still have delivered a prefix. *)
      observation := Remote.Execution_unavailable
        (Remote.Transport_unavailable
          (if launch.acceptance_frame then Remote.Acceptance_not_read
           else Remote.Acceptance_not_asked))
    in
    let stderr = Stderr.create ~callback:on_stderr_chunk
        ~acceptance_frame:launch.acceptance_frame
        ~on_accepted:(fun () ->
          observation := Remote.Execution_unavailable
            (Remote.Transport_unavailable Remote.Acceptance_read)) ()
    in
    let finish value terminal =
      Stderr.settle_head stderr;
      let raw_stderr = Stderr.tail stderr in
      let completion = Request.complete prepared ~terminal ~raw_stderr ~prior:!observation in
      observation := completion.execution;
      let payload = match Stderr.split_final_trailer raw_stderr with
        | Ok (payload, _) -> payload
        | Error _ -> raw_stderr
      in
      Stderr.flush_payload stderr payload;
      Ok (value, completion)
    in
    match runtime, launch.carrier with
    | `Process context, Request.Process { argv; env; ready_within_sec } ->
      (
         match on_dispatch () with
         | Error refusal -> Error (Dispatch_declined refusal)
         | Ok () ->
           let clock = Process_eio.stdio_context_clock context in
           (* The host budget starts now, or for OpenSSH at the ready line. *)
           let ready, resolve_ready = Eio.Promise.create () in
           if Option.is_none ready_within_sec then Eio.Promise.resolve resolve_ready ();
           let unsent detail =
             observation := Remote.Execution_unavailable Remote.Connection_not_ready;
             Request.record_incomplete prepared ~failure:Remote.Not_sent ~detail;
             Error (Connection_not_ready detail)
           in
           let run () =
             let phase_ref = ref Eio_process_capture.Spawning in
             let prepare input =
               match ready_within_sec with
               | None -> Ok ()
               | Some within_sec ->
                 await_ready clock ~within_sec input;
                 match launch.admit_ready with
                 | Some wait when Option.is_none (Eio_process_capture.before_exit !phase_ref wait) ->
                   (* Return without writing so the process owner can drain
                      the channel's stderr and report the actual exit. *)
                   Error within_sec
                 | Some _ | None ->
                   Eio.Promise.resolve resolve_ready ();
                   Ok ()
             in
             match Process_eio.with_stdio ~context ~env ~phase_ref
                 ~on_stderr_chunk:(Stderr.stream_chunk stderr) ~on_stdout_tail
                 argv (fun ~input ~output ->
                   Result.map (fun () ->
                     on_request_write ();
                     Eio.Flow.copy_string launch.frame output;
                     use ~input ~output) (prepare input))
             with
             | Error refusal -> Error (Process_unavailable refusal)
             | Ok (Ok value, status) -> finish value (Request.Local_status status)
             | Ok (Error waited_sec, status) ->
               Stderr.settle_head stderr;
               Stderr.flush_payload stderr (Stderr.tail stderr);
               unsent (Remote.request_not_ready ~waited_sec
                 (Keeper_ssh_connection.Ended_before_input (Some status)))
             | exception Not_ready detail -> unsent detail
           in
           let budget_spent () =
             Eio.Promise.await ready;
             Eio.Time.sleep clock launch.budget_sec;
             Error `Timeout
           in
           match Eio.Fiber.first budget_spent (fun () -> Ok (run ())) with
           | Ok result -> result
           | Error `Timeout ->
             Request.record_incomplete prepared ~failure:Remote.Local_timeout
               ~detail:"interactive carrier exceeded its host wall-clock budget";
             Error Host_timeout)
    | `Guest (net, clock), Request.Guest { agent; connect_budget_sec } ->
      (
         match Keeper_guest_socket.with_stdio ~net ~clock ~connection:agent.connection
             ~expected:agent.expected ~socket:agent.host_socket
             ~connect_budget_sec ~budget_sec:launch.budget_sec ~frame:launch.frame
             ~on_dispatch ~on_request_write
             ~on_stderr_chunk:(Stderr.stream_chunk stderr) ~on_stdout_tail use with
         | Ok (value, status) -> finish value (Request.Guest_exit status)
         | Error (Keeper_guest_socket.Dispatch_declined refusal) ->
           Error (Dispatch_declined refusal)
         | Error (Keeper_guest_socket.Transport_failed failure) ->
           if !request_written then
             Request.record_incomplete prepared ~failure:Remote.Transport_failed
               ~detail:(Keeper_guest_socket.stdio_error_to_string failure);
           Error (Guest_unavailable failure))
    | `Process _, Request.Guest _ | `Guest _, Request.Process _ ->
      Error (Runtime_unavailable "prepared carrier and acquired runtime disagree")
  in
  let run () =
    match Fs_compat.execution_context () with
    | Fs_compat.Non_eio ->
      Error (Runtime_unavailable "remote stdio requires an active Eio fiber")
    | Fs_compat.Eio_fiber ->
      let runtime = match Request.runtime prepared with
        | Request.Process_runtime ->
          (match Process_eio.capture_stdio_context () with
           | Ok context -> Ok (`Process context)
           | Error detail -> Error detail)
        | Request.Guest_runtime ->
          (match Eio_context.get_net_opt (), Eio_context.get_clock_opt () with
           | Some net, Some clock -> Ok (`Guest (net, clock))
           | None, (Some _ | None) | Some _, None ->
             Error "guest stdio requires an initialized Eio network and clock")
      in
      match runtime with
      | Error detail -> Error (Runtime_unavailable detail)
      | Ok runtime ->
        match Request.with_lease prepared (run_launch runtime) with
        | Error refusal -> Error (Refused refusal)
        | Ok result -> result
  in
  match run () with
  | result -> notify (); result
  | exception primary ->
    let backtrace = Printexc.get_raw_backtrace () in
    (match notify () with
     | () -> ()
     | exception secondary ->
       let secondary_backtrace = Printexc.get_raw_backtrace () in
       (match Log.Misc.warn
           "[remote stdio] receipt notification failed during exception cleanup: %s\n%s"
           (Printexc.to_string secondary)
           (Printexc.raw_backtrace_to_string secondary_backtrace) with
        | () -> ()
        | exception _reporter_failure -> ()));
    Printexc.raise_with_backtrace primary backtrace
