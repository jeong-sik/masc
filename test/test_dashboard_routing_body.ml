(** The routing body parser's wire contract: which lanes accept a
    runtime_ids array. A named conversation lane's array body reached the
    route handler dead until 2026-09-12 -- the parser folded named lanes
    into the single-runtime_id branch, so an operator rewriting a failover
    ladder over the API got "runtime_ids required" for a body the handler
    was built to accept (live incident: the ladder had to be edited by
    hand). These cases pin the parser to the handler's shape.

    The named-lane cases need a declared lane because the parser validates
    the lane id against the loaded runtime registry before the body shape
    is even read; the fixture below declares the same lane the body
    names. *)

module Routes = Server_routes_http_routes_dashboard

let parse = Routes.For_testing.parse_runtime_route_body

let rec rm_rf path =
  if Sys.file_exists path
  then (
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path)
;;

let with_temp_dir prefix f =
  let dir = Filename.temp_file prefix "" in
  Sys.remove dir;
  Unix.mkdir dir 0o755;
  Fun.protect ~finally:(fun () -> rm_rf dir) (fun () -> f dir)
;;

let write_file path content =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () -> output_string oc content)
;;

let with_declared_lane f =
  let catalog = Filename.temp_file "routing-body-models" ".toml" in
  let previous_catalog = Llm_provider.Catalog_snapshot.current () in
  let runtime_snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      (Llm_provider.Catalog_snapshot.publish previous_catalog);
      Runtime.For_testing.restore runtime_snapshot;
      rm_rf catalog)
    (fun () ->
      write_file catalog
        {|[[models]]
model_id = "qwen"
provider_name = "runpod_mtp"
base = "openai_chat"
max_context_tokens = 128000
supports_tools = true
|}
      ;
      (match Llm_provider.Model_catalog.load_file catalog with
       | Error detail -> Alcotest.failf "catalog fixture: %s" detail
       | Ok loaded ->
         (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (loaded)) ~providers:(None))));
      with_temp_dir "routing-body-runtime" @@ fun dir ->
      let path = Filename.concat dir "runtime.toml" in
      write_file path
        {|[providers.runpod_mtp]
display-name = "RunPod"
protocol = "openai-compatible-http"
endpoint = "https://runpod.example/v1"

[runtime]
default = "runpod_mtp.qwen"

[runtime.orders."runpod_mtp.qwen"]
steps = [{ service = "runpod_mtp", model = "qwen" }]

[runtime.services.runpod_mtp.models.qwen]
max-context = 128000
tools-support = false
|}
      ;
      (match Runtime.init_default ~config_path:path with
       | Ok () -> ()
       | Error detail -> Alcotest.failf "runtime init failed: %s" detail);
      f ())
;;

let check_case name body lane field ids =
  with_declared_lane (fun () ->
      match parse body with
      | Error detail -> Alcotest.failf "%s: expected Ok, got %s" name detail
      | Ok (got_lane, got_field, got_ids) ->
        Alcotest.(check string) (name ^ " lane") lane got_lane;
        Alcotest.(check string) (name ^ " field") field got_field;
        Alcotest.(check (list string)) (name ^ " ids") ids got_ids)
;;

(* A refusal is judged by its sentence: the handler answers every parse
   refusal with 400 and this text, and the text is what the operator reads. *)
let expect_error name ~message body =
  with_declared_lane (fun () ->
      match parse body with
      | Ok (lane, field, _) -> Alcotest.failf "%s: expected a refusal, got %s/%s" name lane field
      | Error refusal -> Alcotest.(check string) name message refusal)
;;

let () =
  Alcotest.run "dashboard_routing_body"
    [ ( "parse"
      , [ Alcotest.test_case "named lane accepts a runtime_ids array" `Quick
            (fun () ->
              check_case "named"
                {|{"lane":"runpod_mtp.qwen","runtime_ids":["runpod_mtp.qwen","openai.gpt"]}|}
                "runpod_mtp.qwen" "runtime_ids"
                [ "runpod_mtp.qwen"; "openai.gpt" ])
        ; Alcotest.test_case "named lane accepts a revision-bound full order" `Quick
            (fun () ->
              let body = Printf.sprintf
                {|{"lane":"runpod_mtp.qwen","action":"set","runtime_ids":["openai.gpt"],"expected_source_revision":"%s"}|}
                (String.make 64 'a') in
              check_case "revision-bound set" body "runpod_mtp.qwen"
                "runtime_ids_if_revision" [ "openai.gpt" ];
              expect_error "malformed revision"
                ~message:"expected_source_revision must be lowercase SHA-256 hex"
                {|{"lane":"runpod_mtp.qwen","action":"set","runtime_ids":["openai.gpt"],"expected_source_revision":"bad"}|})
        ; Alcotest.test_case "API concurrency is positive and revision-bound" `Quick
            (fun () ->
              let revision = String.make 64 'a' in
              let body value = Printf.sprintf
                {|{"action":"api_concurrency","runtime_id":"runpod_mtp.qwen","max_concurrent":%d,"expected_source_revision":"%s"}|}
                value revision in
              check_case "limit" (body 4) "runpod_mtp.qwen" "api_concurrency" ["4"];
              expect_error "zero" ~message:"max_concurrent must be a positive integer" (body 0);
              expect_error "missing revision" ~message:"expected_source_revision required"
                {|{"action":"api_concurrency","runtime_id":"runpod_mtp.qwen","max_concurrent":4}|})
        ; Alcotest.test_case "spare names one lane or null" `Quick
            (fun () ->
              check_case "spare" {|{"action":"spare","lane":"runpod_mtp.qwen"}|}
                "[runtime].spare" "spare" [ "runpod_mtp.qwen" ];
              check_case "spare removed" {|{"action":"spare","lane":null}|}
                "[runtime].spare" "spare" [];
              expect_error "spare without a lane" ~message:"lane required"
                {|{"action":"spare"}|};
              expect_error "spare lane list" ~message:"lane must be a string"
                {|{"action":"spare","lane":["runpod_mtp.qwen"]}|})
        ; Alcotest.test_case "named lane without runtime_ids is an error" `Quick
            (fun () ->
              with_declared_lane (fun () ->
                  match parse {|{"lane":"runpod_mtp.qwen"}|} with
                  | Ok _ -> Alcotest.fail "expected the array field to be required"
                  | Error detail ->
                    Alcotest.(check bool) "names the required field"
                      (String.length detail > 0)
                      true))
        ; Alcotest.test_case "default keeps the single runtime_id field" `Quick
            (fun () ->
              check_case "default"
                {|{"lane":"default","runtime_id":"runpod_mtp.qwen"}|}
                "default" "runtime_id" [ "runpod_mtp.qwen" ])
        ; Alcotest.test_case "exact lane accepts a runtime_ids array" `Quick
            (fun () ->
              check_case "exact"
                {|{"lane":"exact/verifier_exact","runtime_ids":["runpod_mtp.qwen"]}|}
                "exact/verifier_exact" "runtime_ids"
                [ "runpod_mtp.qwen" ])
        ; Alcotest.test_case "create takes a name nothing resolves yet" `Quick
            (fun () ->
              check_case "create"
                {|{"lane":"coding","action":"create","runtime_ids":["runpod_mtp.qwen"]}|}
                "coding" "create" [ "runpod_mtp.qwen" ])
        ; Alcotest.test_case "set refuses a name nothing resolves" `Quick
            (fun () ->
              expect_error "set-new-name"
                ~message:
                  "unknown runtime routing lane: coding (not a declared lane or a \
                   configured runtime)"
                {|{"lane":"coding","runtime_ids":["runpod_mtp.qwen"]}|})
        ; Alcotest.test_case "create refuses a route keyword as a lane name" `Quick
            (fun () ->
              expect_error "create-default"
                ~message:{|"default" names another route, not a lane|}
                {|{"lane":"default","action":"create","runtime_ids":["runpod_mtp.qwen"]}|})
        ; Alcotest.test_case "create refuses an exact/ name" `Quick
            (fun () ->
              expect_error "create-exact-unknown"
                ~message:{|"exact/coding" names another route, not a lane|}
                {|{"lane":"exact/coding","action":"create","runtime_ids":["runpod_mtp.qwen"]}|};
              expect_error "create-exact-known"
                ~message:{|"exact/board_attention_exact" names another route, not a lane|}
                {|{"lane":"exact/board_attention_exact","action":"create","runtime_ids":["runpod_mtp.qwen"]}|};
              expect_error "create-exact-bare"
                ~message:{|"exact/" names another route, not a lane|}
                {|{"lane":"exact/","action":"create","runtime_ids":["runpod_mtp.qwen"]}|})
        ; Alcotest.test_case "rename refuses an exact/ name to take" `Quick
            (fun () ->
              expect_error "rename-to-exact"
                ~message:{|"exact/coding" names another route, not a lane|}
                {|{"lane":"runpod_mtp.qwen","action":"rename","to":"exact/coding"}|};
              expect_error "rename-to-exact-known"
                ~message:{|"exact/board_attention_exact" names another route, not a lane|}
                {|{"lane":"runpod_mtp.qwen","action":"rename","to":"exact/board_attention_exact"}|})
        ; Alcotest.test_case "remove names a declared lane and carries no ids" `Quick
            (fun () ->
              check_case "remove"
                {|{"lane":"runpod_mtp.qwen","action":"remove"}|}
                "runpod_mtp.qwen" "remove" [])
        ; Alcotest.test_case "an unknown action is refused" `Quick
            (fun () ->
              expect_error "unknown-action"
                ~message:
                  "unknown lane action: renombrar (expected set, create, remove, \
                   rename, append, drop, move or replace)"
                {|{"lane":"runpod_mtp.qwen","action":"renombrar","runtime_ids":[]}|})
        ; Alcotest.test_case "append adds one slot to an exact lane" `Quick
            (fun () ->
              check_case "append"
                {|{"lane":"exact/board_attention_exact","action":"append","runtime_id":"runpod_mtp.qwen"}|}
                "exact/board_attention_exact" "append" [ "runpod_mtp.qwen" ])
        ; Alcotest.test_case "rename names the lane and what it becomes" `Quick
            (fun () ->
              check_case "rename"
                {|{"lane":"runpod_mtp.qwen","action":"rename","to":"primary"}|}
                "runpod_mtp.qwen" "rename" [ "primary" ])
        ; Alcotest.test_case "rename needs a name to take" `Quick
            (fun () ->
              expect_error "rename-no-to"
                ~message:"to required"
                {|{"lane":"runpod_mtp.qwen","action":"rename"}|})
        ; Alcotest.test_case "rename refuses another route at either end" `Quick
            (fun () ->
              expect_error "rename-from-default"
                ~message:{|"default" names another route, not a lane|}
                {|{"lane":"default","action":"rename","to":"primary"}|};
              expect_error "rename-to-default"
                ~message:{|"default" names another route, not a lane|}
                {|{"lane":"runpod_mtp.qwen","action":"rename","to":"default"}|})
        ; Alcotest.test_case "drop names one slot of an exact lane" `Quick
            (fun () ->
              check_case "drop"
                {|{"lane":"exact/board_attention_exact","action":"drop","runtime_id":"runpod_mtp.qwen"}|}
                "exact/board_attention_exact" "drop" [ "runpod_mtp.qwen" ])
        ; Alcotest.test_case "move carries the slot and a direction" `Quick
            (fun () ->
              check_case "move-up"
                {|{"lane":"exact/board_attention_exact","action":"move","runtime_id":"runpod_mtp.qwen","direction":"up"}|}
                "exact/board_attention_exact" "move" [ "runpod_mtp.qwen"; "up" ];
              check_case "move-down"
                {|{"lane":"exact/board_attention_exact","action":"move","runtime_id":"runpod_mtp.qwen","direction":"down"}|}
                "exact/board_attention_exact" "move" [ "runpod_mtp.qwen"; "down" ])
        ; Alcotest.test_case "move refuses a direction it cannot read" `Quick
            (fun () ->
              expect_error "move-sideways"
                ~message:"unknown direction: sideways (expected up, down or first)"
                {|{"lane":"exact/board_attention_exact","action":"move","runtime_id":"runpod_mtp.qwen","direction":"sideways"}|};
              expect_error "move-no-direction"
                ~message:"direction required"
                {|{"lane":"exact/board_attention_exact","action":"move","runtime_id":"runpod_mtp.qwen"}|})
        ; Alcotest.test_case "drop and move refuse a conversation lane" `Quick
            (fun () ->
              expect_error "drop-named"
                ~message:
                  {|"runpod_mtp.qwen" is not an exact-output lane; drop acts on a slot of exact/<name>|}
                {|{"lane":"runpod_mtp.qwen","action":"drop","runtime_id":"openai.gpt"}|};
              expect_error "move-named"
                ~message:
                  {|"runpod_mtp.qwen" is not an exact-output lane; move acts on a slot of exact/<name>|}
                {|{"lane":"runpod_mtp.qwen","action":"move","runtime_id":"openai.gpt","direction":"up"}|})
        ; Alcotest.test_case "append refuses a conversation lane" `Quick
            (fun () ->
              expect_error "append-named"
                ~message:
                  {|"runpod_mtp.qwen" is not an exact-output lane; append adds a slot to exact/<name>|}
                {|{"lane":"runpod_mtp.qwen","action":"append","runtime_id":"openai.gpt"}|})
        ; Alcotest.test_case "an exact lane the server does not run is refused" `Quick
            (fun () ->
              List.iter
                (fun body ->
                  expect_error "exact-unknown"
                    ~message:
                      "unknown exact-output lane: verifer_exact (expected one of \
                       librarian_exact, hitl_auto_judge, board_attention_exact, \
                       verifier_exact, candle_appraiser, librarian_memory, \
                       workspace_memory_curator)"
                    body)
                [ {|{"lane":"exact/verifer_exact","runtime_ids":["runpod_mtp.qwen"]}|}
                ; {|{"lane":"exact/verifer_exact","action":"append","runtime_id":"runpod_mtp.qwen"}|}
                ])
        ; Alcotest.test_case "append needs the slot it adds" `Quick
            (fun () ->
              expect_error "append-no-id" ~message:"runtime_id required"
                {|{"lane":"exact/board_attention_exact","action":"append"}|})
        ] )
    ]
