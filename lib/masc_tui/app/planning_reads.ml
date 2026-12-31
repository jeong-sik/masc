open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let fetch_planning_with_tasks ~fetch_goals ~fetch_tasks =
  match fetch_goals () with
  | Error error -> Error (Msg.Planning_goals_failed error)
  | Ok goals -> (
      match fetch_tasks () with
      | Ok { Wire_tasks.tasks; linked_counts } ->
          Ok { Wire_planning.goals; tasks; linked_counts }
      | Error error ->
          Error (Msg.Planning_tasks_failed error))

let fetch_planning_graphql ~timeout_sec t ~epoch ~path =
  let ep, slot =
    Account_connection.planning_slot t.Executor_state.account ~epoch
      ~stream_epoch:(Atomic.get t.Executor_state.stream_epoch)
  in
  let publish (goals : Wire_goals.goal list)
      (counts : Wire_planning.task_backlog_counts) =
    Ui_bus.publish_snapshot t.Executor_state.bus
      ~key:(Executor_bus.Key_get (epoch, path ^ "#backlog"))
      (Msg.Http_reply { epoch; reply = Msg.Reply_planning_backlog counts });
    Ui_bus.publish_stream_receipt t.Executor_state.bus
      (Msg.Http_reply { epoch; reply = Msg.Reply_planning_goals goals })
  in
  match
    Http_client.get_revalidated ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec ~slot ep
      ~path
  with
  | Error err -> Error (Executor_http.msg_error_of_http err)
  | Ok (Unchanged (goals, counts)) ->
      publish goals counts;
      Ok goals
  | Ok (Body (body, remember)) ->
      let decoded =
        Executor_http.decode_raw_json ~is_graphql:(Executor_http.is_graphql_path path) t body
          ~decode:(Wire_planning.decode_planning_graphql)
      in
      (match decoded with
      | Ok ((goals, counts) as pair) ->
          remember (Some pair);
          publish goals counts;
          Ok goals
      | Error _ as err ->
          remember None;
          err)

let fetch_planning_tasks ~timeout_sec t ~epoch =
  let ep, slot =
    Account_connection.task_slot t.Executor_state.account ~epoch
      ~stream_epoch:(Atomic.get t.Executor_state.stream_epoch)
  in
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
