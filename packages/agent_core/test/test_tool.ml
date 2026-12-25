(** Tests for tool.ml -- handler execution, context passing, schema generation *)

open Alcotest
open Agent_core

let test_simple_handler_ok () =
  let tool =
    Tool.create
      ~name:"echo"
      ~description:"Echo input"
      ~parameters:
        [ { Types.name = "msg"
          ; description = "Message"
          ; param_type = Types.String
          ; required = true
          }
        ]
      (fun input ->
         let open Yojson.Safe.Util in
         Ok { Types.content = input |> member "msg" |> to_string; content_blocks = None; _meta = None })
  in
  let actual = Tool.execute tool (`Assoc [ "msg", `String "hello" ]) in
  match actual with
  | Ok { content; _ } -> check string "returns Ok" "hello" content
  | Error _ -> fail "expected Ok"
;;

let test_simple_handler_error () =
  let tool =
    Tool.create ~name:"fail" ~description:"Always fails" ~parameters:[] (fun _input ->
      Error
        { Types.message = "intentional error"; recoverable = true; error_class = None })
  in
  let actual = Tool.execute tool `Null in
  match actual with
  | Error { message; _ } -> check string "returns Error" "intentional error" message
  | Ok _ -> fail "expected Error"
;;

let test_context_handler_receives_context () =
  let tool =
    Tool.of_schema
      (Types.tool_schema_of_params
         ~name:"stateful"
         ~description:"Read from context"
         ~parameters:[]
         ())
      (Tool.requiring_context (fun ctx _input ->
         match Context.get ctx "key" with
         | Some (`String v) -> Ok { Types.content = v; content_blocks = None; _meta = None }
         | _ ->
           Error
             { Types.message = "key not found"; recoverable = true; error_class = None }))
  in
  let ctx = Context.create_sync () in
  Context.set ctx "key" (`String "ctx_value");
  let actual = Tool.execute ~context:ctx tool `Null in
  match actual with
  | Ok { content; _ } -> check string "reads context" "ctx_value" content
  | Error _ -> fail "expected Ok"
;;

let test_context_handler_writes_context () =
  let tool =
    Tool.of_schema
      (Types.tool_schema_of_params
         ~name:"writer"
         ~description:"Write to context"
         ~parameters:[]
         ())
      (Tool.requiring_context (fun ctx _input ->
         Context.set ctx "written" (`Int 42);
         Ok { Types.content = "done"; content_blocks = None; _meta = None }))
  in
  let ctx = Context.create_sync () in
  let _result = Tool.execute ~context:ctx tool `Null in
  check bool "context was written" true (Context.get ctx "written" = Some (`Int 42))
;;

let test_context_handler_requires_context () =
  let tool =
    Tool.of_schema
      (Types.tool_schema_of_params
         ~name:"noctx"
         ~description:"No explicit context"
         ~parameters:[]
         ())
      (Tool.requiring_context (fun _ctx _input ->
         Ok { Types.content = "works"; content_blocks = None; _meta = None }))
  in
  let actual = Tool.execute tool `Null in
  match actual with
  | Error { message; recoverable; error_class } ->
    check string "error message" "context-aware tool requires explicit context" message;
    check bool "not recoverable" false recoverable;
    check
      bool
      "deterministic"
      true
      (match error_class with
       | Some Types.Deterministic -> true
       | _ -> false)
  | Ok _ -> fail "expected missing-context error"
;;

let missing_invocation_error () =
  Error
    { Types.message = "execution environment requires exact invocation"
    ; recoverable = false
    ; error_class = Some Types.Deterministic
    }
;;

let test_execution_env_handler_receives_context_and_invocation () =
  let tool =
    Tool.of_schema
      (Types.tool_schema_of_params
         ~name:"execution_env"
         ~description:"Read context and invocation"
         ~parameters:[]
         ())
      (fun execution_env _input ->
         match
           ( Tool.Execution_env.context execution_env
           , Tool.Execution_env.invocation execution_env )
         with
         | Some context, Some invocation ->
           let context_value =
             match Context.get context "key" with
             | Some (`String value) -> value
             | _ -> "missing"
           in
           Ok
             { Types.content =
                 Printf.sprintf
                   "%s:%s:%d:%d"
                   context_value
                   (Tool_contract.Invocation.tool_use_id invocation)
                   (Tool_contract.Invocation.turn invocation)
                   (Tool_contract.Invocation.planned_index invocation)
             ; content_blocks = None; _meta = None
             }
         | _, None -> missing_invocation_error ()
         | None, Some _ ->
           Error
             { Types.message = "execution environment requires context"
             ; recoverable = false
             ; error_class = Some Types.Deterministic
             })
  in
  let context = Context.create_sync () in
  Context.set context "key" (`String "ctx");
  let invocation =
    Tool_contract.Invocation.create
      ~tool_use_id:"provider-call-17"
      ~turn:4
      ~schedule:
        { planned_index = 2
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Tool_contract.Serial
        }
      ~completion:Tool_contract.Continue_after_success
  in
  match Tool.execute ~context ~invocation tool `Null with
  | Ok { content; _ } ->
    check string "orthogonal execution resources" "ctx:provider-call-17:4:2" content
  | Error _ -> fail "expected execution-environment tool to run"
;;

let test_execution_env_handler_observes_missing_invocation () =
  let tool =
    Tool.of_schema
      (Types.tool_schema_of_params
         ~name:"execution_env"
         ~description:"Read invocation"
         ~parameters:[]
         ())
      (fun execution_env _input ->
         match Tool.Execution_env.invocation execution_env with
         | Some _ -> Ok { Types.content = "unexpected"; content_blocks = None; _meta = None }
         | None -> missing_invocation_error ())
  in
  match Tool.execute tool `Null with
  | Error { message; recoverable; error_class } ->
    check string "error message" "execution environment requires exact invocation" message;
    check bool "not recoverable" false recoverable;
    check
      bool
      "deterministic"
      true
      (match error_class with
       | Some Types.Deterministic -> true
       | _ -> false)
  | Ok _ -> fail "expected missing-invocation error"
;;

let test_schema_to_json_structure () =
  let tool =
    Tool.create
      ~strict:true
      ~name:"calc"
      ~description:"Calculate"
      ~parameters:
        [ { Types.name = "expr"
          ; description = "Expression"
          ; param_type = Types.String
          ; required = true
          }
        ; { Types.name = "precision"
          ; description = "Decimal places"
          ; param_type = Types.Integer
          ; required = false
          }
        ]
      (fun _input -> Ok { Types.content = ""; content_blocks = None; _meta = None })
  in
  let json = Tool.schema_to_json tool in
  let open Yojson.Safe.Util in
  check string "name" "calc" (json |> member "name" |> to_string);
  check string "description" "Calculate" (json |> member "description" |> to_string);
  check bool "strict" true (json |> member "strict" |> to_bool);
  let schema = json |> member "input_schema" in
  check string "schema type" "object" (schema |> member "type" |> to_string);
  let props = schema |> member "properties" in
  let expr_prop = props |> member "expr" in
  check string "expr type" "string" (expr_prop |> member "type" |> to_string);
  let prec_prop = props |> member "precision" in
  check string "precision type" "integer" (prec_prop |> member "type" |> to_string);
  let required = schema |> member "required" |> to_list |> List.map to_string in
  check (list string) "required" [ "expr" ] required
;;

let test_schema_param_types () =
  let params =
    [ { Types.name = "s"; description = ""; param_type = Types.String; required = false }
    ; { Types.name = "i"; description = ""; param_type = Types.Integer; required = false }
    ; { Types.name = "n"; description = ""; param_type = Types.Number; required = false }
    ; { Types.name = "b"; description = ""; param_type = Types.Boolean; required = false }
    ; { Types.name = "a"; description = ""; param_type = Types.Array; required = false }
    ; { Types.name = "o"; description = ""; param_type = Types.Object; required = false }
    ]
  in
  let tool =
    Tool.create ~name:"types" ~description:"" ~parameters:params (fun _input ->
      Ok { Types.content = ""; content_blocks = None; _meta = None })
  in
  let json = Tool.schema_to_json tool in
  let open Yojson.Safe.Util in
  let props = json |> member "input_schema" |> member "properties" in
  check string "string" "string" (props |> member "s" |> member "type" |> to_string);
  check string "integer" "integer" (props |> member "i" |> member "type" |> to_string);
  check string "number" "number" (props |> member "n" |> member "type" |> to_string);
  check string "boolean" "boolean" (props |> member "b" |> member "type" |> to_string);
  check string "array" "array" (props |> member "a" |> member "type" |> to_string);
  check string "object" "object" (props |> member "o" |> member "type" |> to_string)
;;

let test_descriptor_preserved_and_not_in_schema () =
  let tool =
    Tool.create
      ~descriptor:(Tool.ordinary_descriptor Concurrent)
      ~name:"shell_exec"
      ~description:"Run a command"
      ~parameters:
        [ { Types.name = "command"
          ; description = "Command"
          ; param_type = Types.String
          ; required = true
          }
        ]
      (fun _ -> Ok { Types.content = "ok"; content_blocks = None; _meta = None })
  in
  let descriptor = Tool.descriptor tool in
  check bool "descriptor present" true (Option.is_some descriptor);
  let descriptor_json = Tool.descriptor_to_yojson descriptor in
  let json = Tool.schema_to_json tool in
  let open Yojson.Safe.Util in
  check bool "descriptor not in wire schema" true (json |> member "descriptor" = `Null);
  check
    string
    "descriptor json has execution_mode"
    "concurrent"
    (descriptor_json |> member "execution_mode" |> to_string);
  check
    string
    "descriptor json has completion"
    "continue_after_success"
    (descriptor_json |> member "completion" |> member "kind" |> to_string);
  check int "two structural fields" 2 (descriptor_json |> to_assoc |> List.length)
;;

let test_descriptor_to_yojson_none () =
  let json = Tool.descriptor_to_yojson None in
  check string "null" (Yojson.Safe.to_string `Null) (Yojson.Safe.to_string json)
;;

let test_execution_mode_yojson_roundtrip () =
  let variants = [ Tool_contract.Concurrent; Tool_contract.Serial ] in
  List.iter
    (fun value ->
       let json = Tool_contract.execution_mode_to_yojson value in
       match Tool_contract.execution_mode_of_yojson json with
       | Ok decoded ->
         check
           string
           "execution mode roundtrip"
           (Tool_contract.show_execution_mode value)
           (Tool_contract.show_execution_mode decoded)
       | Error msg -> fail ("execution_mode roundtrip: " ^ msg))
    variants
;;

let test_missing_descriptor_defaults_to_serial () =
  let tool =
    Tool.create ~name:"plain" ~description:"" ~parameters:[] (fun _ ->
      Ok { Types.content = "ok"; content_blocks = None; _meta = None })
  in
  check
    string
    "serial"
    (Tool_contract.show_execution_mode Tool_contract.Serial)
    (Tool_contract.show_execution_mode (Tool.execution_mode tool ~input:`Null));
  check
    string
    "continue"
    (Tool_contract.show_completion Tool_contract.Continue_after_success)
    (Tool_contract.show_completion (Tool.completion tool))
;;

let concurrent_when_read_path input =
  match input with
  | `Assoc fields ->
    (match List.assoc_opt "mode" fields with
     | Some (`String "read") -> true
     | _ -> false)
  | _ -> false
;;

let test_concurrent_when_admits_only_proven_read_only () =
  let tool =
    Tool.create
      ~descriptor:(Tool.ordinary_descriptor_concurrent_when concurrent_when_read_path)
      ~name:"scoped"
      ~description:""
      ~parameters:[]
      (fun _ -> Ok { Types.content = "ok"; content_blocks = None; _meta = None })
  in
  let mode input = Tool_contract.show_execution_mode (Tool.execution_mode tool ~input) in
  check
    string
    "proven read-only input is concurrent"
    (Tool_contract.show_execution_mode Tool_contract.Concurrent)
    (mode (`Assoc [ "mode", `String "read" ]));
  check
    string
    "effectful input is serial"
    (Tool_contract.show_execution_mode Tool_contract.Serial)
    (mode (`Assoc [ "mode", `String "write" ]));
  check
    string
    "input the predicate cannot classify is serial"
    (Tool_contract.show_execution_mode Tool_contract.Serial)
    (mode (`Assoc [ "unrelated", `String "x" ]));
  check
    string
    "absent input is serial"
    (Tool_contract.show_execution_mode Tool_contract.Serial)
    (mode `Null);
  check
    bool
    "the predicate that admits concurrency also certifies the read"
    true
    (Tool.call_effect tool (`Assoc [ "mode", `String "read" ]) = Tool.Read_only);
  check
    bool
    "an input it does not prove read-only may have effects"
    true
    (Tool.call_effect tool (`Assoc [ "mode", `String "write" ]) = Tool.Effect_possible)
;;

let test_concurrent_when_reports_its_shape_not_a_mode () =
  let descriptor =
    Some (Tool.ordinary_descriptor_concurrent_when concurrent_when_read_path)
  in
  match Tool.descriptor_to_yojson descriptor with
  | `Assoc fields ->
    check
      string
      "declared shape, not a resolved mode"
      "concurrent_when_read_only"
      (match List.assoc_opt "execution_mode" fields with
       | Some (`String value) -> value
       | _ -> "<missing>")
  | _ -> fail "descriptor_to_yojson: expected an object"
;;

let test_terminal_descriptor_is_serial_and_terminal () =
  let tool =
    Tool.create
      ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
      ~name:"finish"
      ~description:""
      ~parameters:[]
      (fun _ -> Ok { Types.content = "done"; content_blocks = None; _meta = None })
  in
  check
    string
    "terminal is serial"
    (Tool_contract.show_execution_mode Tool_contract.Serial)
    (Tool_contract.show_execution_mode (Tool.execution_mode tool ~input:`Null));
  check
    string
    "terminal completion"
    (Tool_contract.show_completion
       (Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown))
    (Tool_contract.show_completion (Tool.completion tool))
;;

let test_completion_codec_is_current_only () =
  let require_rejected label json =
    match Tool_contract.completion_of_yojson json with
    | Error _ -> ()
    | Ok _ -> Alcotest.fail (label ^ " unexpectedly decoded")
  in
  require_rejected "legacy completion string" (`String "terminal_after_success");
  require_rejected
    "terminal completion without effect disposition"
    (`Assoc [ "kind", `String "terminal_after_success" ]);
  require_rejected
    "duplicate effect disposition"
    (`Assoc
        [ "kind", `String "terminal_after_success"
        ; "failure_effect", `String "proven_pre_effect"
        ; "failure_effect", `String "proven_post_effect"
        ]);
  match
    Tool_contract.completion_of_yojson
      (`Assoc
          [ "kind", `String "terminal_after_success"
          ; "failure_effect", `String "effect_outcome_unknown"
          ])
  with
  | Ok (Tool_contract.Terminal_after_success Tool_contract.Effect_outcome_unknown) -> ()
  | Ok _ | Error _ -> Alcotest.fail "current terminal completion did not round-trip"
;;

let test_wire_schema_cache_returns_same_value () =
  let schema =
    Types.tool_schema_of_params
      ~name:"cached_calc"
      ~description:"Calculate"
      ~parameters:
        [ { Types.name = "expr"
          ; description = "Expression"
          ; param_type = Types.String
          ; required = true
          }
        ]
      ()
  in
  let first = Tool.wire_json_of_schema schema in
  let second = Tool.wire_json_of_schema schema in
  check bool "same schema serializes identically" true (first = second);
  check bool "second call is a cache hit" true (first == second)
;;

let test_wire_schema_cache_keyed_on_identity_not_name () =
  (* Two physically distinct schemas that share a name must not collide in
     the cache; each serializes its own body. *)
  let named description =
    Types.tool_schema_of_params
      ~name:"cache_boundary"
      ~description
      ~parameters:
        [ { Types.name = "input"
          ; description = "Input"
          ; param_type = Types.String
          ; required = true
          }
        ]
      ()
  in
  let first_schema = named "first body" in
  let second_schema = named "second body" in
  check bool "schemas are physically distinct" true (first_schema != second_schema);
  let first = Tool.wire_json_of_schema first_schema in
  let second = Tool.wire_json_of_schema second_schema in
  check bool "distinct schemas do not share a cache entry" true (first != second);
  let open Yojson.Safe.Util in
  check
    string
    "first body survives its own lookup"
    "first body"
    (first |> member "description" |> to_string);
  check
    string
    "second body survives its own lookup"
    "second body"
    (second |> member "description" |> to_string)
;;

let test_wire_schema_cache_shared_with_tool_schema_to_json () =
  let schema =
    Types.tool_schema_of_params ~name:"shared_cache" ~description:"" ~parameters:[] ()
  in
  let tool = Tool.of_schema schema (fun _execution_env _input ->
    Ok { Types.content = ""; content_blocks = None; _meta = None })
  in
  let via_schema = Tool.wire_json_of_schema schema in
  let via_tool = Tool.schema_to_json tool in
  check bool "tool and schema entry points share the memo" true (via_schema == via_tool);
  check
    int
    "byte measurement sees the same cached tree"
    (String.length (Yojson.Safe.to_string via_schema))
    (Tool.wire_bytes_of_schema schema)
;;

let test_wire_schema_byte_count_preserves_shared_json () =
  let schema description =
    Types.tool_schema_of_params
      ~name:"byte_count_identity"
      ~description
      ~parameters:[]
      ()
  in
  let first_schema = schema "측정 \"값\"\n" in
  let second_schema = schema "short" in
  let first_count = Tool.wire_bytes_of_schema first_schema in
  let first_json = Tool.wire_json_of_schema first_schema in
  let second_count = Tool.wire_bytes_of_schema second_schema in
  let second_json = Tool.wire_json_of_schema second_schema in
  check int "byte-first measurement includes UTF-8 and escaping"
    (String.length (Yojson.Safe.to_string first_json)) first_count;
  check int "same name retains its distinct wire length"
    (String.length (Yojson.Safe.to_string second_json)) second_count;
  check bool "fixture exercises different byte lengths" true
    (first_count <> second_count);
  check int "another schema does not replace the measured length"
    first_count (Tool.wire_bytes_of_schema first_schema);
  check bool "publishing the length preserves the cached JSON identity" true
    (first_json == Tool.wire_json_of_schema first_schema)
;;

let test_wire_schema_byte_count_across_domains () =
  let schema =
    Types.tool_schema_of_params
      ~name:"domain_byte_count"
      ~description:"동시 측정"
      ~parameters:[]
      ()
  in
  let json = Tool.wire_json_of_schema schema in
  let expected = String.length (Yojson.Safe.to_string json) in
  let other = Domain.spawn (fun () ->
    Tool.wire_bytes_of_schema schema, Tool.wire_json_of_schema schema)
  in
  let local_count = Tool.wire_bytes_of_schema schema in
  let other_count, other_json = Domain.join other in
  check int "local measurement" expected local_count;
  check int "other domain measurement" expected other_count;
  check bool "both domains retain the original JSON" true (json == other_json);
  check int "published measurement remains exact"
    expected (Tool.wire_bytes_of_schema schema)
;;

(* A turn builds an attached service's tools again from the catalog it read. *)
let test_equal_schemas_share_one_wire_form () =
  let schema ?(description = "Search") properties =
    match
      Types.tool_schema_of_input_schema
        ~name:"shared_schema"
        ~description
        ~input_schema:
          (`Assoc
             [ "type", `String "object"
             ; ( "properties"
               , `Assoc
                   (List.map
                      (fun name -> name, `Assoc [ "type", `String "string" ])
                      properties) )
             ])
        ()
    with
    | Ok schema -> Tool.shared_schema schema
    | Error detail -> Alcotest.fail detail
  in
  let first = schema [ "query"; "limit" ] in
  let json = Tool.wire_json_of_schema first in
  let again = schema [ "query"; "limit" ] in
  check bool "the same definition is the same schema" true (first == again);
  check bool "and keeps its wire form" true (json == Tool.wire_json_of_schema again);
  List.iter
    (fun (label, other) ->
       check bool label false (first == other);
       check bool (label ^ " in its wire form") false
         (String.equal
            (Yojson.Safe.to_string json)
            (Yojson.Safe.to_string (Tool.wire_json_of_schema other))))
    [ "another description is another schema", schema ~description:"Find" [ "query"; "limit" ]
    ; "another field order is another schema", schema [ "limit"; "query" ]
    ];
  let shared_elsewhere = Domain.join (Domain.spawn (fun () -> schema [ "query"; "limit" ])) in
  check bool "another domain gets the same schema" true (first == shared_elsewhere)
;;

let () =
  run
    "Tool"
    [ ( "simple_handler"
      , [ test_case "ok result" `Quick test_simple_handler_ok
        ; test_case "error result" `Quick test_simple_handler_error
        ] )
    ; ( "context_handler"
      , [ test_case "receives context" `Quick test_context_handler_receives_context
        ; test_case "writes context" `Quick test_context_handler_writes_context
        ; test_case "requires context" `Quick test_context_handler_requires_context
        ] )
    ; ( "execution_env_handler"
      , [ test_case
            "receives context and exact invocation"
            `Quick
            test_execution_env_handler_receives_context_and_invocation
        ; test_case
            "observes missing invocation"
            `Quick
            test_execution_env_handler_observes_missing_invocation
        ] )
    ; ( "schema"
      , [ test_case "json structure" `Quick test_schema_to_json_structure
        ; test_case "param types" `Quick test_schema_param_types
        ; test_case
            "descriptor preserved"
            `Quick
            test_descriptor_preserved_and_not_in_schema
        ] )
    ; ( "yojson_roundtrip"
      , [ test_case "execution_mode" `Quick test_execution_mode_yojson_roundtrip
        ; test_case "descriptor None" `Quick test_descriptor_to_yojson_none
        ; test_case
            "concurrent_when admits only proven read-only input"
            `Quick
            test_concurrent_when_admits_only_proven_read_only
        ; test_case
            "concurrent_when reports its declared shape"
            `Quick
            test_concurrent_when_reports_its_shape_not_a_mode
        ; test_case
            "missing descriptor is serial"
            `Quick
            test_missing_descriptor_defaults_to_serial
        ; test_case
            "terminal descriptor is serial and terminal"
            `Quick
            test_terminal_descriptor_is_serial_and_terminal
        ; test_case
            "completion codec is current-only"
            `Quick
            test_completion_codec_is_current_only
        ] )
    ; ( "wire_schema_cache"
      , [ test_case
            "same schema returns the same value"
            `Quick
            test_wire_schema_cache_returns_same_value
        ; test_case
            "cache is keyed on schema identity, not name"
            `Quick
            test_wire_schema_cache_keyed_on_identity_not_name
        ; test_case
            "tool and schema entry points share the memo"
            `Quick
            test_wire_schema_cache_shared_with_tool_schema_to_json
        ; test_case
            "byte-first measurement preserves JSON identity and exact length"
            `Quick
            test_wire_schema_byte_count_preserves_shared_json
        ; test_case
            "byte measurements agree across domains"
            `Quick
            test_wire_schema_byte_count_across_domains
        ; test_case
            "equal schemas share one wire form"
            `Quick
            test_equal_schemas_share_one_wire_form
        ] )
    ; ( "with_defaults"
      , [ test_case "injects missing args" `Quick (fun () ->
            let tool =
              Tool.create
                ~name:"greet"
                ~description:"Greet"
                ~parameters:
                  [ { Types.name = "name"
                    ; description = "Name"
                    ; param_type = Types.String
                    ; required = true
                    }
                  ]
                (fun input ->
                   let open Yojson.Safe.Util in
                   Ok
                     { Types.content = input |> member "name" |> to_string; content_blocks = None; _meta = None })
            in
            let wrapped = Tool.with_defaults [ "name", `String "default_user" ] tool in
            match Tool.execute wrapped (`Assoc []) with
            | Ok { content; _ } ->
              check string "default injected" "default_user" content
            | Error _ -> fail "expected Ok")
        ; test_case "preserves explicit args" `Quick (fun () ->
            let tool =
              Tool.create ~name:"greet" ~description:"Greet" ~parameters:[] (fun input ->
                let open Yojson.Safe.Util in
                Ok { Types.content = input |> member "name" |> to_string; content_blocks = None; _meta = None })
            in
            let wrapped = Tool.with_defaults [ "name", `String "default_user" ] tool in
            match Tool.execute wrapped (`Assoc [ "name", `String "alice" ]) with
            | Ok { content; _ } ->
              check string "explicit preserved" "alice" content
            | Error _ -> fail "expected Ok")
        ; test_case "works with context handler" `Quick (fun () ->
            let tool =
              Tool.of_schema
                (Types.tool_schema_of_params
                   ~name:"ctx_greet"
                   ~description:"Greet with context"
                   ~parameters:[]
                   ())
                (Tool.requiring_context (fun _ctx input ->
                   let open Yojson.Safe.Util in
                   Ok
                     { Types.content = input |> member "agent" |> to_string
                     ; content_blocks = None; _meta = None
                     }))
            in
            let wrapped = Tool.with_defaults [ "agent", `String "worker-1" ] tool in
            let ctx = Context.create_sync () in
            match Tool.execute ~context:ctx wrapped (`Assoc []) with
            | Ok { content; _ } ->
              check string "default in ctx handler" "worker-1" content
            | Error _ -> fail "expected Ok")
        ; test_case "works with execution environment handler" `Quick (fun () ->
            let tool =
              Tool.of_schema
                (Types.tool_schema_of_params
                   ~name:"execution_env_greet"
                   ~description:"Greet from execution environment"
                   ~parameters:[]
                   ())
                (fun execution_env input ->
                   let open Yojson.Safe.Util in
                   match Tool.Execution_env.invocation execution_env with
                   | Some invocation ->
                     Ok
                       { Types.content =
                           Tool_contract.Invocation.tool_use_id invocation
                           ^ ":"
                           ^ (input |> member "name" |> to_string)
                       ; content_blocks = None; _meta = None
                       }
                   | None -> missing_invocation_error ())
            in
            let wrapped = Tool.with_defaults [ "name", `String "default" ] tool in
            let invocation =
              Tool_contract.Invocation.create
                ~tool_use_id:"call-1"
                ~turn:3
                ~schedule:
                  { planned_index = 1
                  ; batch_index = 0
                  ; batch_size = 1
                  ; execution_mode = Tool_contract.Serial
                  }
                ~completion:Tool_contract.Continue_after_success
            in
            match Tool.execute ~invocation wrapped (`Assoc []) with
            | Ok { content; _ } ->
              check string "invocation and default preserved" "call-1:default" content
            | Error _ -> fail "expected Ok")
        ] )
    ]
;;
