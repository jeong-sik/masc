open Masc_tui_core
open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let fetch_planning_with_tasks ~observed_at ~fetch_planning ~fetch_tasks =
  match fetch_planning () with
  | Error error -> Error (Msg.Planning_goals_failed error)
  | Ok (snap : Wire_planning.planning_snapshot) when snap.tasks <> [] -> Ok snap
  | Ok snap -> (
      match fetch_tasks () with
      | Ok tasks ->
          Ok (Wire_planning.enrich_planning_with_tasks ~observed_at snap tasks)
      | Error error ->
          Error (Msg.Planning_tasks_failed error))

let fetch_planning_graphql ~observed_at ~timeout_sec t ~epoch ~path =
  let ep, slot =
    Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
        let slot =
          match t.Executor_state.planning_graphql_cache with
          | Some (owner, slot) when Epoch.equal epoch owner -> slot
          | Some _ | None ->
              let slot = Http_client.revalidation_slot () in
              if Epoch.compare epoch (Atomic.get t.Executor_state.stream_epoch) >= 0 then
                t.Executor_state.planning_graphql_cache <- Some (epoch, slot);
              slot
        in
        (Executor_state.current_endpoint t, slot))
  in
  let publish (snap : Wire_planning.planning_snapshot)
      (counts : Wire_planning.task_backlog_counts) =
    Ui_bus.publish_snapshot t.Executor_state.bus
      ~key:(Executor_bus.Key_get (epoch, path ^ "#backlog"))
      (Msg.Http_reply { epoch; reply = Msg.Reply_planning_backlog counts });
    Ui_bus.publish_stream_receipt t.Executor_state.bus
      (Msg.Http_reply { epoch; reply = Msg.Reply_planning_goals snap.goals })
  in
  match
    Http_client.get_revalidated ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec ~slot ep
      ~path
  with
  | Error err -> Error (Executor_http.msg_error_of_http err)
  | Ok (Unchanged (snap, counts)) ->
      publish snap counts;
      Ok snap
  | Ok (Body (body, remember)) ->
      let decoded =
        Executor_http.decode_raw_json ~is_graphql:(Executor_http.is_graphql_path path) t body
          ~decode:(Wire_planning.decode_planning_graphql ~observed_at)
      in
      (match decoded with
      | Ok ((snap, counts) as pair) ->
          remember (Some pair);
          publish snap counts;
          Ok snap
      | Error _ as err ->
          remember None;
          err)

let fetch_planning_tasks ~timeout_sec t ~epoch =
  let ep, slot = Stdlib.Mutex.protect t.Executor_state.endpoint_mu (fun () ->
    let slot = match t.Executor_state.planning_task_cache with
      | Some (owner, slot) when Epoch.equal epoch owner -> slot
      | _ ->
        let slot = Http_client.revalidation_slot () in
        if Epoch.compare epoch (Atomic.get t.Executor_state.stream_epoch) >= 0 then
          t.Executor_state.planning_task_cache <- Some (epoch, slot);
        slot in
    Executor_state.current_endpoint t, slot) in
  let path = Wire_tasks.execution_tasks_path in
  match Http_client.get_revalidated ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec ~slot ep ~path with
  | Error err -> Error (Executor_http.msg_error_of_http err)
  | Ok (Unchanged tasks) -> Ok tasks
  | Ok (Body (body, remember)) ->
    let decoded =
      Executor_http.decode_raw_json ~is_graphql:(Executor_http.is_graphql_path path) t body
        ~decode:Wire_tasks.decode_tasks_graphql
    in
    remember (Result.to_option decoded);
    decoded
