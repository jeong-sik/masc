open Alcotest
module D = Tool_dispatch

let with_route name run =
  D.clear_hooks ();
  Fun.protect ~finally:D.clear_hooks (fun () ->
    let schema : Masc_domain.tool_schema =
      { name; description = "selected"; input_schema = `Assoc ["type", `String "object"] } in
    D.publish ~schema ~tag:Mod_task ~binding:Tag_dispatch;
    run (Result.get_ok (D.resolve ~name)) schema.input_schema)

type path = Endpoint_refused | Hook_refused | Declined | Handled

let test_settlement path () =
  let name = "keeper_named_endpoint" in
  with_route name @@ fun route schema ->
  let raw = `Assoc ["task", `String "old"] in
  let prepared = `Assoc ["task", `String "new"] in
  let response = match path with
    | Hook_refused | Endpoint_refused ->
      Tool_result.error ~tool_name:name ~start_time:(Tool_timing.start ())
        ~failure_class:Tool_result.Workflow_rejection "denied"
    | Handled | Declined ->
      Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ())
        ~data:(`Assoc ["nested", `List [prepared]]) () in
  let observed = ref [] and prepared_inputs = ref [] and executions = ref [] and spans = ref [] in
  D.register_dispatch_observer (fun outcome result -> observed := (outcome, result) :: !observed);
  D.register_pre_hook (fun ~schema ~name:_ ~args ->
    prepared_inputs := (schema, args) :: !prepared_inputs;
    if path = Hook_refused then D.Reject response else D.Proceed prepared);
  let before_arguments tag ~name:_ ~start_time:_ =
    check bool "endpoint sees the selected tag" true (tag = D.Mod_task);
    if path = Endpoint_refused then Some response else None in
  let handler tag ~start_time:_ ~args =
    executions := (tag, args) :: !executions;
    if path = Declined then None else Some response in
  let span_wrapper ?force_new_trace_id ?surface ~tool_name body =
    let result, label = body (fun () -> None) in
    spans := (tool_name, force_new_trace_id, surface, label) :: !spans;
    result, label in
  let result = D.guarded_mcp_dispatch ~route ~args:raw ~before_arguments ~handler ~span_wrapper in
  check bool "endpoint refusal precedes any hook" true
    (!prepared_inputs =
     (if path = Endpoint_refused then [] else [D.Host_schema schema, raw]));
  check bool "only admitted calls reach the tag with prepared arguments" true
    (!executions = (match path with
      | Endpoint_refused | Hook_refused -> []
      | Handled | Declined -> [D.Mod_task, prepared]));
  let expected = if path = Declined then Dispatch_outcome.No_handler else Dispatch_outcome.Handled in
  check bool "span and observer agree" true
    (!spans = [name, Some true, Some "mcp", Dispatch_outcome.to_string expected]);
  check bool "handler and refusal results are preserved" true
    (match path, result with
     | Declined, None -> true
     | (Endpoint_refused | Hook_refused | Handled), Some actual -> actual == response
     | Declined, Some _ | (Endpoint_refused | Hook_refused | Handled), None -> false);
  check bool "exactly one observer sees the same result" true
    (match !observed with
     | [outcome, value] -> Dispatch_outcome.equal expected outcome && value == result
     | [] | _ :: _ :: _ -> false)

let test_snapshot () =
  let name = "masc_reentrant" in
  with_route name @@ fun route _ ->
  let record seen = D.register_dispatch_observer (fun _ _ -> incr seen) in
  let first = ref 0 and later = ref 0 in
  record first;
  D.register_pre_hook (fun ~schema:_ ~name:_ ~args:_ ->
    D.clear_hooks ();
    record later;
    D.Pass);
  let spans = ref [] in
  let span_wrapper ?force_new_trace_id:_ ?surface ~tool_name:_ body =
    spans := surface :: !spans;
    body (fun () -> None) in
  let call () =
    ignore (D.guarded_mcp_dispatch ~route ~args:(`Assoc []) ~span_wrapper
      ~before_arguments:(fun _ ~name:_ ~start_time:_ -> None)
      ~handler:(fun _ ~start_time:_ ~args:_ -> None)) in
  call ();
  check (pair int int) "old observer finishes its call" (1, 0) (!first, !later);
  call ();
  check (pair int int) "new observer starts at the next call" (1, 1) (!first, !later);
  D.set_span_wrapper span_wrapper;
  ignore (D.guarded_keeper_dispatch ~route ~args:(`Assoc []) ~before_handler:(fun ~name:_ -> None)
    ~tag_handler:(fun ~name ~args ->
      Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data:args ()));
  check (list (option string)) "identical name, distinct entry points"
    [Some "keeper"; Some "mcp"; Some "mcp"] !spans

let () =
  run "MCP dispatch" [
    "endpoint", [
      test_case "unavailable tag" `Quick (test_settlement Endpoint_refused);
      test_case "hook refusal" `Quick (test_settlement Hook_refused);
      test_case "declined tag" `Quick (test_settlement Declined);
      test_case "structured result" `Quick (test_settlement Handled);
      test_case "hook replacement" `Quick test_snapshot;
    ]]
