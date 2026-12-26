(** The runs a patch cable starts from inside a Keeper's tool call.

    A cable's event is routed inside the act that caused it. When that act is a
    tool call, the deliberation or the walk it starts is still the server's:
    the call ends first, the Keeper's run goes on, and the started run asks its
    own model. Here an agent whose run keeps a journal, as a Keeper's turn
    does, starts a second run from its tool. It starts it the way a cable does,
    with the [fork] of the ground that {!Masc.Patchbay_fusion_host} and
    {!Masc.Patchbay_walk_host} take from the server. *)

open Masc

let model_id = "cable-run-fixture"

let reply message finish_reason =
  Yojson.Safe.to_string
    (`Assoc
      [ ("id", `String "reply")
      ; ("model", `String model_id)
      ; ( "choices"
        , `List
            [ `Assoc
                [ ("index", `Int 0)
                ; ("message", `Assoc (("role", `String "assistant") :: message))
                ; ("finish_reason", `String finish_reason)
                ]
            ] )
      ; ( "usage"
        , `Assoc
            [ ("prompt_tokens", `Int 1)
            ; ("completion_tokens", `Int 1)
            ; ("total_tokens", `Int 2)
            ] )
      ])

let text_reply text = reply [ ("content", `String text) ] "stop"

let tool_reply tool =
  reply
    [ ("content", `Null)
    ; ( "tool_calls"
      , `List
          [ `Assoc
              [ ("id", `String "call-1")
              ; ("type", `String "function")
              ; ( "function"
                , `Assoc [ ("name", `String tool); ("arguments", `String "{}") ]
                )
              ]
          ] )
    ]
    "tool_calls"

let install_catalog ~sw =
  let previous = Llm_provider.Catalog_snapshot.current () in
  Eio.Switch.on_release sw (fun () ->
      Llm_provider.Catalog_snapshot.publish previous);
  let source =
    Printf.sprintf
      "[[models]]\n\
       model_id = %S\n\
       provider_name = \"fixture\"\n\
       base = \"openai_chat\"\n\
       max_context_tokens = 8192\n\
       max_output_tokens = 128\n\
       supports_native_streaming = false\n"
      model_id
  in
  match
    Llm_provider.Model_catalog.of_toml_string ~source:"cable-run-test" source
  with
  | Ok catalog ->
      Llm_provider.Catalog_snapshot.publish
        (Masc_test_deps.admit_catalogs ~models:(Some catalog))
  | Error detail -> Alcotest.fail detail

let agent ~(server : Exact_output_fixture.test_server) ~name ~tools =
  let provider_cfg =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.OpenAI_compat ~provider_id:"fixture"
      ~model_id ~base_url:server.base_url ~request_path:"/v1/chat/completions"
      ()
  in
  Runtime_agent.default_config
    ~media_store:(Agent_core.History.Memory_store.create ())
    ~name ~provider_cfg ~system_prompt:"Answer the request." ~tools

(* The text a run ended with. *)
let run ~sw ~net config goal =
  Runtime_agent.run ~sw ~net ~config
    ~execution_capture:(Runtime_agent.execution_capture config)
    goal
  |> Result.map (fun (result : Runtime_agent.run_result) ->
         Llm_provider.Types.text_of_content result.response.content)
  |> Result.map_error (fun failure ->
         Agent_core.Error.to_string (Runtime_agent.run_failure_error failure))

(* The model of the started run answers only once the Keeper's run is over, so
   the started run is open while the tool call, and then the Keeper's whole
   run, come to their end. *)
let test_the_started_run_is_the_server's ~fork_of () =
  let root = Filename.temp_dir "patchbay-run-from-a-tool-call-" "" in
  Eio_main.run @@ fun env ->
  let previous = Eio_context.snapshot_state () in
  Fun.protect
    ~finally:(fun () ->
      Eio_context.restore_state previous;
      Time_compat.clear_clock ();
      Eio.Path.rmtree ~missing_ok:true Eio.Path.(env#fs / root))
  @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Masc_test_deps.init_eio_clock ~sw env;
  Eio_context.set_net env#net;
  install_catalog ~sw;
  let in_time work =
    Eio.Time.with_timeout_exn env#clock
      Exact_output_fixture.fixture_wait_seconds work
  in
  let keeper_ended, keeper_has_ended = Eio.Promise.create () in
  let started_model =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      ~on_request_before_reply:(fun () -> Eio.Promise.await keeper_ended)
      (Exact_output_fixture.Reply (text_reply "take the second one"))
  in
  let keeper_model =
    Exact_output_fixture.start_server ~sw ~net:env#net ~clock:env#clock
      (Exact_output_fixture.Replies
         [ tool_reply "hand_in"; text_reply "it is handed in" ])
  in
  let answer, answered = Eio.Promise.create () in
  let started_run () =
    Eio.Switch.run @@ fun sw ->
    run ~sw ~net:env#net
      (agent ~server:started_model ~name:"panel" ~tools:[])
      "Which one do we take?"
  in
  let config = Workspace_utils.default_config root in
  let hand_in =
    Agent_core.Tool.create ~name:"hand_in" ~description:"Hands in the work"
      ~parameters:[] (fun _ ->
        (match fork_of config with
        | Ok fork ->
            fork (fun () -> Eio.Promise.resolve answered (started_run ()))
        | Error detail -> Eio.Promise.resolve answered (Error detail));
        Ok
          { Agent_core.Types.content = "handed in"
          ; content_blocks = None
          ; _meta = None
          })
  in
  let runtime =
    match
      Agent_core.Agent.create_execution_runtime ~sw ~domain_mgr:env#domain_mgr
        ~domain_count:1
    with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
  in
  let dir = Eio.Path.(env#fs / Filename.concat root "journal") in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
  let keeper =
    { (agent ~server:keeper_model ~name:"keeper" ~tools:[ hand_in ]) with
      Runtime_agent.execution_store =
        Some (Agent_core.Agent.execution_store ~runtime ~dir ())
    }
  in
  Alcotest.(check (result string string))
    "the Keeper's run goes on after its tool call" (Ok "it is handed in")
    (in_time (fun () -> run ~sw ~net:env#net keeper "Hand in the work."));
  Eio.Promise.resolve keeper_has_ended ();
  Alcotest.(check (result string string))
    "the run that call started has its model's answer"
    (Ok "take the second one")
    (in_time (fun () -> Eio.Promise.await answer))

let fork_of_a_deliberation config =
  Result.map
    (fun (ground : Patchbay_fusion_host.ground) -> ground.fork)
    (Patchbay_fusion_host.live_ground ~config)

let fork_of_a_walk config =
  Result.map
    (fun (ground : Patchbay_walk_host.ground) -> ground.fork)
    (Patchbay_walk_host.live_ground ~config)

let () =
  Alcotest.run "Patchbay_run_from_a_tool_call"
    [ ( "started inside a Keeper's tool call"
      , [ Alcotest.test_case "a deliberation" `Quick
            (test_the_started_run_is_the_server's
               ~fork_of:fork_of_a_deliberation)
        ; Alcotest.test_case "a walk" `Quick
            (test_the_started_run_is_the_server's ~fork_of:fork_of_a_walk)
        ] )
    ]
