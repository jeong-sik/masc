module Identity = Runtime_response_identity

let checked = ref 0
let check message predicate = incr checked; if not predicate then failwith message

let () =
  let original = match Identity.make ~execution_id:"run-original" ~actor:"worker"
    ~runtime_id:"runtime-a" ~response_id:"response-original" ~provider_id:"provider-a"
    ~model_id:"model-a" ~tool_use_id:"tool-original" ~provider_turn:1 ~source_tool_use_ordinal:1 with
    | Ok value -> value | Error detail -> failwith detail in
  let json = Identity.to_yojson original in
  check "wire roundtrip" (match Identity.of_yojson json with
    | Ok value -> Identity.to_yojson value = json | Error _ -> false);
  check "empty model refused" (match Identity.make ~execution_id:"run" ~actor:"worker"
    ~runtime_id:"runtime" ~response_id:"response" ~provider_id:"provider" ~model_id:""
    ~tool_use_id:"tool" ~provider_turn:1 ~source_tool_use_ordinal:0 with Error _ -> true | Ok _ -> false);
  check "negative ordinal refused" (match Identity.make ~execution_id:"run" ~actor:"worker"
    ~runtime_id:"runtime" ~response_id:"response" ~provider_id:"provider" ~model_id:"model"
    ~tool_use_id:"tool" ~provider_turn:(-1) ~source_tool_use_ordinal:0 with Error _ -> true | Ok _ -> false);
  check "negative original source ordinal refused" (match Identity.make ~execution_id:"run" ~actor:"worker"
    ~runtime_id:"runtime" ~response_id:"response" ~provider_id:"provider" ~model_id:"model"
    ~tool_use_id:"tool" ~provider_turn:1 ~source_tool_use_ordinal:(-1) with Error _ -> true | Ok _ -> false);
  check "original source ordinal survives readback" (match Identity.of_yojson json with
    | Ok value -> value.source_tool_use_ordinal=1 | Error _ -> false);
  check "absent original ordinal is not invented" (match json with
    | `Assoc fields -> (match Identity.of_yojson (`Assoc (List.remove_assoc "source_tool_use_ordinal" fields)) with
        | Error _ -> true | Ok _ -> false)
    | _ -> false);
  check "duplicate field refused" (match json with
    | `Assoc fields -> (match Identity.of_yojson (`Assoc (("model_id", `String "forged") :: fields)) with
        | Error _ -> true | Ok _ -> false)
    | _ -> false);
  Printf.printf "runtime response identity: %d actual-source checks passed\n" !checked
