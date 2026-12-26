(** The tool registry, and what surrounds one call: pre-hooks, the handler,
    observers and the span wrapper. *)

open Alcotest
module D = Tool_dispatch

let make_schema ?(props = []) name : Masc_domain.tool_schema =
  { name
  ; description = "test tool " ^ name
  ; input_schema =
      `Assoc
        [ "type", `String "object"
        ; ( "properties"
          , `Assoc (List.map (fun (field, kind) -> field, `Assoc [ "type", `String kind ]) props) )
        ]
  }
;;

let ok ~name data = Tool_result.make_ok ~tool_name:name ~start_time:(Tool_timing.start ()) ~data ()

let refused ~name message =
  Tool_result.error ~tool_name:name ~start_time:(Tool_timing.start ())
    ~failure_class:Tool_result.Workflow_rejection message
;;

let answer label ~name ~args:_ = ok ~name (`String label)

(* {1 Registry} *)

let call_registered name =
  let route = Result.get_ok (D.resolve ~name) in
  D.guarded_keeper_dispatch ~route ~args:(`Assoc []) ~before_handler:(fun ~name:_ -> None)
    ~tag_handler:(answer "tag")
  |> Tool_result.data
;;

let json = testable (Yojson.Safe.pretty_print ~std:false) Yojson.Safe.equal

let test_publication () =
  let name = "__route_publication" in
  let base = D.Snapshot.(handler_count (current ())) in
  let check_route label ~tag ~schema ~handlers ~answers =
    check int (label ^ ": direct implementations") (base + handlers)
      D.Snapshot.(handler_count (current ()));
    check bool (label ^ ": tag") true (D.lookup_tag name = Some tag);
    check (option json) (label ^ ": schema") (Some schema.Masc_domain.input_schema)
      (D.lookup_schema name);
    check json (label ^ ": implementation") (`String answers) (call_registered name)
  in
  check bool "an unregistered name has no route" true (Result.is_error (D.resolve ~name));
  let first = make_schema name in
  D.refresh_schema ~schema:first ~default_tag:Mod_task;
  check_route "a new name takes the default tag" ~tag:Mod_task ~schema:first ~handlers:0
    ~answers:"tag";
  D.publish ~schema:first ~tag:Mod_misc ~binding:(Registered (answer "direct"));
  let second = make_schema ~props:[ "version", "integer" ] name in
  D.refresh_schema ~schema:second ~default_tag:Mod_plan;
  check_route "a refresh keeps the tag and the implementation" ~tag:Mod_misc ~schema:second
    ~handlers:1 ~answers:"direct";
  D.publish ~schema:second ~tag:Mod_plan ~binding:Tag_dispatch;
  check_route "a tag replaces the implementation" ~tag:Mod_plan ~schema:second ~handlers:0
    ~answers:"tag"
;;

let test_concurrent_publication () =
  let domains = 4 and per_domain = 24 in
  let name domain index = Printf.sprintf "__test_dispatch_concurrent_%d_%d" domain index in
  let require_visible domain index =
    let name = name domain index in
    if D.lookup_tag name <> Some Mod_misc || D.lookup_schema name <> Some (make_schema name).input_schema
    then failf "%s was published but is not visible" name
  in
  let ready = Atomic.make 0 and start = Atomic.make false in
  let publish_all domain =
    Domain.spawn (fun () ->
      Atomic.incr ready;
      while not (Atomic.get start) do Domain.cpu_relax () done;
      for index = 1 to per_domain do
        let name = name domain index in
        D.publish ~schema:(make_schema name) ~tag:Mod_misc ~binding:(Registered (answer name));
        require_visible domain index
      done)
  in
  let before = D.Snapshot.(handler_count (current ())) in
  let running = List.init domains publish_all in
  while Atomic.get ready < domains do Domain.cpu_relax () done;
  Atomic.set start true;
  List.iter Domain.join running;
  for domain = 0 to domains - 1 do
    for index = 1 to per_domain do require_visible domain index done
  done;
  check int "no publication was lost" (before + (domains * per_domain))
    D.Snapshot.(handler_count (current ()))
;;

(* {1 One call} *)

let with_log run =
  D.clear_hooks ();
  let stages = ref [] in
  let note stage = stages := stage :: !stages in
  Fun.protect ~finally:D.clear_hooks (fun () ->
    run note;
    List.rev !stages)
;;

let pre_hook note label action =
  D.register_pre_hook (fun ~schema:_ ~name:_ ~args:_ ->
    note label;
    action)
;;

let call ?(args = `Assoc []) handler =
  D.guarded_external_dispatch ~name:"__one_call" ~schema:(make_schema "__one_call").input_schema
    ~args ~handler ()
;;

let test_order () =
  let prepared = `Assoc [ "value", `Int 2 ] in
  let stages =
    with_log (fun note ->
      pre_hook note "rewrite" (D.Proceed prepared);
      pre_hook note "look" D.Pass;
      List.iter
        (fun label ->
           D.register_dispatch_observer (fun outcome result ->
             check bool "observers see the settled result" true
               (match outcome, result with
                | Dispatch_outcome.Handled, Some result ->
                  Yojson.Safe.equal prepared (Tool_result.data result)
                | (Dispatch_outcome.Handled | No_handler), _ -> false);
             note label))
        [ "observer 1"; "observer 2" ];
      let result =
        call ~args:(`Assoc [ "value", `Int 1 ]) (fun ~name ~args ->
          note "handler";
          ok ~name args)
      in
      check json "the tool receives and returns the rewritten arguments" prepared
        (Tool_result.data result))
  in
  check (list string) "hooks, then the tool, then observers, each in registration order"
    [ "rewrite"; "look"; "handler"; "observer 1"; "observer 2" ] stages
;;

let test_first_refusal_wins () =
  let stages =
    with_log (fun note ->
      pre_hook note "pass" D.Pass;
      pre_hook note "refuse" (D.Reject (refused ~name:"__one_call" "denied"));
      pre_hook note "later" D.Pass;
      D.register_dispatch_observer (fun _ _ -> note "observer");
      let result = call (fun ~name ~args:_ -> note "handler"; ok ~name `Null) in
      check string "the refusal is the answer" "denied" (Tool_result.message result))
  in
  check (list string) "neither a later hook nor the tool runs" [ "pass"; "refuse"; "observer" ]
    stages
;;

let test_exception_is_a_failure () =
  let stages =
    with_log (fun note ->
      D.register_dispatch_observer (fun _ _ -> note "observer");
      let result = call (fun ~name:_ ~args:_ -> failwith "boom") in
      check bool "the call failed" false (Tool_result.is_success result);
      check bool "the answer names the error" true
        (String_util.contains_substring (Tool_result.message result) "boom"))
  in
  check (list string) "and it is observed once" [ "observer" ] stages
;;

let test_direct_completion_is_per_registration () =
  let observed run = with_log run in
  let source note _ _ = note "source" in
  let deliver ?already_observed_by result =
    D.run_dispatch_observers ?already_observed_by Dispatch_outcome.Handled (Some result)
  in
  let done_ = ok ~name:"__hook_direct" (`String "done") in
  let both note =
    D.register_dispatch_observer (fun _ _ -> note "audit");
    let id = D.register_identified_observer (source note) in
    D.register_dispatch_observer (source note);
    id
  in
  let everyone = [ "audit"; "source"; "source" ] in
  check (list string) "only the notified registration is skipped" [ "audit"; "source" ]
    (observed (fun note -> deliver ~already_observed_by:(both note) done_));
  check (list string) "a result nobody saw reaches everyone" everyone
    (observed (fun note -> ignore (both note); deliver done_));
  check (list string) "a failure always reaches everyone" everyone
    (observed (fun note ->
       deliver ~already_observed_by:(both note) (refused ~name:"__hook_direct" "failed")));
  check (list string) "a deferred call always reaches everyone" everyone
    (observed (fun note ->
       deliver ~already_observed_by:(both note)
         (Tool_result.make_deferred ~tool_name:"__hook_direct"
            ~start_time:(Tool_timing.start ()) ())));
  check (list string) "an old identity cannot skip a new registration" [ "source" ]
    (observed (fun note ->
       let id = D.register_identified_observer (source ignore) in
       D.clear_hooks ();
       D.register_dispatch_observer (source note);
       deliver ~already_observed_by:id done_))
;;

let test_span_wrapper () =
  let stages =
    with_log (fun note ->
      D.set_span_wrapper (fun ?force_new_trace_id:_ ?surface:_ ~tool_name body ->
        note ("span " ^ tool_name);
        body (fun () -> None));
      ignore (call (answer "wrapped"));
      D.clear_hooks ();
      check json "a call needs no wrapper" (`String "bare") (Tool_result.data (call (answer "bare"))))
  in
  check (list string) "the installed wrapper surrounds one call" [ "span __one_call" ] stages
;;

let () =
  run "Tool_dispatch"
    [ ( "registry"
      , [ test_case "publication replaces one complete route" `Quick test_publication
        ; test_case "concurrent publications are all kept" `Quick test_concurrent_publication
        ] )
    ; ( "one call"
      , [ test_case "order" `Quick test_order
        ; test_case "first refusal wins" `Quick test_first_refusal_wins
        ; test_case "an exception is a failure" `Quick test_exception_is_a_failure
        ; test_case "direct success per registration" `Quick
            test_direct_completion_is_per_registration
        ; test_case "span wrapper" `Quick test_span_wrapper
        ] )
    ]
;;
