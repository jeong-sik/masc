open Masc_tui_core
open Masc_tui_net
open Masc_tui_store

(* A terminal answer must follow any earlier notice that invalidated it. These
   keep their place in the stream, so an active GET and its coalesced
   follow-up both arrive, even if they finish before one UI drain. *)
let publish t ~key (req : Cmd.get_request) msg =
  (match req with
  | Get_planning | Get_keeper_turns | Get_tool_series _
  | Get_keeper_operator_note { modal_prefill_id = Some _; _ } ->
      Ui_bus.publish_stream_receipt t.Executor_state.bus msg
  | _ -> Ui_bus.publish_snapshot t.Executor_state.bus ~key msg)
  [@warning "-4"]

let rec execute_get t ~epoch req =
  let path = Cmd.get_request_path req in
  let requested_at = Clock.Mono.now () in
  let running_key, key = Executor_bus.get_request_keys ~epoch ~path ~requested_at req in
  let show key = Ui_bus.publish_snapshot t.Executor_state.bus ~key in
  let closed () = Atomic.get t.Executor_state.closed in
  (* [release] ends this read's turn and gives the request that waited for it. *)
  let run ~release =
    let abandon () = ignore (release () : (Epoch.t * Cmd.get_request) option) in
    if closed () then abandon ()
    else
      try
        Executor_state.fork_safe t (fun () ->
            match
              Cmd_read_answer.answer t ~epoch ~path ~requested_at ~show:(show key)
                ~show_meta:(show (Executor_bus.Key_get (epoch, path ^ "#meta")))
                req
              |> publish t ~key req
            with
            | exception ex ->
                abandon ();
                raise ex
            | () -> (
                match release () with
                | Some (epoch, req) when not (closed ()) -> execute_get t ~epoch req
                | Some _ | None -> ()))
      with ex ->
        abandon ();
        raise ex
  in
  match running_key with
  | None -> run ~release:(fun () -> None)
  | Some key ->
      let running = t.Executor_state.in_flight_gets in
      Coalesced_reads.admit running ~key (epoch, req)
      |> Option.iter (fun slot -> run ~release:(fun () -> Coalesced_reads.finish running slot))
