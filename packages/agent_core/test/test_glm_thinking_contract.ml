open Llm_provider

let with_catalog f =
  let previous = Llm_provider.Catalog_snapshot.current () in
  let restore () =
    Llm_provider.Catalog_snapshot.publish previous
  in
  let path =
    match List.find_opt Sys.file_exists [ "models.toml"; "../models.toml" ] with
    | Some path -> path
    | None -> Alcotest.fail "repository models.toml is required"
  in
  match Model_catalog.load_file path with
  | Error message -> Alcotest.fail message
  | Ok catalog ->
    (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some (catalog))));
    Fun.protect f ~finally:restore
;;

let config ?enable_thinking ?preserve_thinking ?reasoning_effort provider_id model_id =
  let base_url =
    match provider_id with
    | "glm-coding" -> "https://api.z.ai/api/coding/paas/v4"
    | _ -> "https://api.z.ai/api/paas/v4"
  in
  Provider_config.make ~kind:Glm ~provider_id ~model_id ~base_url
    ~request_path:"/chat/completions" ~max_tokens:128
    ~response_format:Types.JsonMode ?enable_thinking ?preserve_thinking
    ?reasoning_effort ()
;;

let body config =
  Backend_glm.build_request ~config ~messages:[ Types.user_msg "Return JSON." ] ()
  |> Yojson.Safe.from_string
;;

let field key = Yojson.Safe.Util.member key

let test_hybrid provider model () =
  with_catalog (fun () ->
    let disabled = config ~enable_thinking:false provider model in
    let caps = Input_budget.capabilities_of_config disabled in
    Alcotest.(check bool) "exact binding declares toggle" true
      (caps.thinking_control_format = Capabilities.Thinking_object_only);
    Alcotest.(check bool) "explicit disable admitted" true
      (Option.is_none (Complete_common.thinking_control_request_rejection ~caps disabled));
    let wire = body disabled in
    Alcotest.(check string) "one independent toggle object"
      {|{"type":"disabled"}|} (Yojson.Safe.to_string (field "thinking" wire));
    Alcotest.(check bool) "no guessed enable_thinking field" true
      (field "enable_thinking" wire = `Null);
    Alcotest.(check string) "JSON mode preserved" "json_object"
      (field "response_format" wire |> field "type" |> Yojson.Safe.Util.to_string);
    let enabled = config ~enable_thinking:true ~preserve_thinking:true provider model in
    let on = body enabled |> field "thinking" in
    Alcotest.(check string) "enable reaches request" "enabled"
      (field "type" on |> Yojson.Safe.Util.to_string);
    Alcotest.(check bool) "history preservation remains independent" false
      (field "clear_thinking" on |> Yojson.Safe.Util.to_bool);
    let reset = config ~enable_thinking:true ~preserve_thinking:false provider model in
    Alcotest.(check bool) "explicit history clear still travels" true
      (body reset |> field "thinking" |> field "clear_thinking" |> Yojson.Safe.Util.to_bool);
    (* A row that declares no preserve_thinking sends no
       clear_thinking member, so the endpoint's own default applies. *)
    Alcotest.(check string) "undeclared row sends no thinking object"
      "null"
      (body (config provider model) |> field "thinking" |> Yojson.Safe.to_string))
;;

let test_no_toggle provider model () =
  with_catalog (fun () ->
    let disabled = config ~enable_thinking:false ~preserve_thinking:true provider model in
    let caps = Input_budget.capabilities_of_config disabled in
    Alcotest.(check bool) "no disable capability fabricated" true
      (caps.thinking_control_format = Capabilities.No_thinking_control);
    Alcotest.(check bool) "preserve does not authorize disable" true
      (Complete_common.thinking_control_request_rejection ~caps disabled
       = Some Complete_common.Disable_not_encodable);
    Alcotest.(check bool) "low-level builder cannot invent disabled wire" true
      (body disabled |> field "thinking" = `Null);
    let enabled = config ~enable_thinking:true ~preserve_thinking:true provider model in
    Alcotest.(check bool) "inherent reasoning still admitted" true
      (Option.is_none (Complete_common.thinking_control_request_rejection ~caps enabled));
    let on = body enabled |> field "thinking" in
    Alcotest.(check string) "preserved inherent reasoning remains expressible" "enabled"
      (field "type" on |> Yojson.Safe.Util.to_string);
    Alcotest.(check bool) "reasoning history retained" false
      (field "clear_thinking" on |> Yojson.Safe.Util.to_bool))
;;

(* A model that cannot be told not to think, only how deep. *)
let test_forced_with_depth provider model () =
  with_catalog (fun () ->
    let depths = Reasoning_effort.[ Low; High; Max ] in
    let asked ?reasoning_effort () =
      config ~enable_thinking:true ~preserve_thinking:true ?reasoning_effort provider model
    in
    let check_wire label ~effort config =
      Alcotest.(check (result unit string)) (label ^ " is admitted") (Ok ())
        (Complete_common.request_admission config);
      let wire = body config in
      Alcotest.(check string) (label ^ " on the wire") effort
        (Yojson.Safe.to_string (field "reasoning_effort" wire));
      Alcotest.(check string) (label ^ " leaves the thinking object as it was")
        {|{"type":"enabled","clear_thinking":false}|}
        (Yojson.Safe.to_string (field "thinking" wire))
    in
    List.iter (fun depth ->
      let name = Reasoning_effort.to_string depth in
      check_wire name ~effort:(Printf.sprintf "%S" name) (asked ~reasoning_effort:depth ()))
      depths;
    check_wire "an unstated depth" ~effort:"null" (asked ());
    Alcotest.(check bool) "a depth the model does not list is refused" true
      (Result.is_error
         (Complete_common.request_admission
            (asked ~reasoning_effort:Reasoning_effort.Medium ())));
    let disabled = config ~enable_thinking:false provider model in
    let caps = Input_budget.capabilities_of_config disabled in
    Alcotest.(check bool) "no depth stands for not thinking" true
      (Complete_common.thinking_control_request_rejection ~caps disabled
       = Some (Complete_common.Disable_outside_effort_ladder { accepted = Some depths })))
;;

(* No GLM catalog row declares [supports_reasoning = false] any more. The
   OpenAI-compatible path is driven by a catalog row that does (a bare
   [ollama_cloud]-based row), and the GLM kind by the GLM base profile with
   reasoning switched off. The GLM half pins that the clear-thinking wire adds
   no thinking object when no control is set; [supports_reasoning] does not
   change that path. *)
let test_nonreasoning_default_omits_thinking () =
  with_catalog (fun () ->
    let catalog_model_id = "devstral-2:123b" in
    let catalog_row =
      match Capabilities.for_model_id catalog_model_id with
      | Some capabilities -> capabilities
      | None -> Alcotest.failf "missing bare catalog row for %s" catalog_model_id
    in
    List.iter (fun (kind, model_id, capabilities) ->
      let config = Provider_config.make ~kind ~model_id
          ~base_url:"https://api.z.ai/api/paas/v4" ~max_tokens:128
          ~model_capabilities_override:capabilities () in
      let caps = Input_budget.capabilities_of_config config in
      Alcotest.(check bool) "capabilities declare no reasoning" false caps.supports_reasoning;
      let serialized = Result.bind (Complete_common.validate_all config) (fun () ->
        Complete_common.serialize_http_request ~stream:false ~config
          ~messages:[Types.user_msg "Return text."] ~tools:[]) in
      let wire = match serialized with
        | Ok artifact -> Yojson.Safe.from_string artifact.body
        | Error (Http_error.AcceptRejected {reason}) -> Alcotest.fail reason
        | Error _ -> Alcotest.fail "non-reasoning request serialization failed" in
      Alcotest.(check bool) "absent controls do not invent a thinking object" true
        (field "thinking" wire = `Null))
      [ Provider_config.OpenAI_compat, catalog_model_id, catalog_row
      ; Provider_config.Glm
      , "glm-5.4"
      , { Capabilities.glm_capabilities with supports_reasoning = false }
      ])
;;

(* The OpenAI-compatible preflight reads the same request-control artifact as
   the serializer. A row without a toggle wire claims no encoding for an
   explicit enable, so admission follows [supports_reasoning]: inherent
   reasoning is admitted. A row that thinks at its own depth when none is stated
   satisfies the enable by that default. *)
let test_openai_compat_explicit_enable model control () =
  with_catalog (fun () ->
    let config =
      Provider_config.make ~kind:OpenAI_compat ~provider_id:"glm" ~model_id:model
        ~base_url:"https://api.z.ai/api/paas/v4" ~request_path:"/chat/completions"
        ~max_tokens:128 ~enable_thinking:true ()
    in
    let caps = Input_budget.capabilities_of_config config in
    Alcotest.(check bool) "the row's thinking control" true
      (caps.thinking_control_format = control);
    Alcotest.(check bool) "an explicit enable without a depth is admitted" true
      (Option.is_none (Complete_common.thinking_control_request_rejection ~caps config)))
;;

(* Where the effort is the only switch, a request that turns thinking off is
   never written: admission refuses it first. *)
let test_native_binding model control () =
  with_catalog (fun () ->
    let disabled =
      Provider_config.make ~kind:Glm ~model_id:model
        ~base_url:"https://api.z.ai/api/paas/v4" ~enable_thinking:false ()
    in
    let caps = Input_budget.capabilities_of_config disabled in
    Alcotest.(check bool) "anonymous native binding uses exact declaration" true
      (caps.thinking_control_format = control);
    let can_disable = control = Capabilities.Thinking_object_only in
    Alcotest.(check bool) "anonymous native disable admission" can_disable
      (Option.is_none (Complete_common.thinking_control_request_rejection ~caps disabled));
    if control <> Capabilities.Reasoning_effort_default_on
    then (
      let expected = if can_disable then `Assoc [ "type", `String "disabled" ] else `Null in
      Alcotest.(check string) "prefix resemblance cannot grant a wire toggle"
        (Yojson.Safe.to_string expected)
        (body disabled |> field "thinking" |> Yojson.Safe.to_string)))
;;

let () =
  let bindings models test =
    List.concat_map (fun provider ->
      List.map (fun model -> Alcotest.test_case (provider ^ "." ^ model) `Quick
        (test provider model)) models) [ "glm"; "glm-coding" ]
  in
  Alcotest.run "GLM exact thinking contract"
    [ "documented hybrid", bindings [ "glm-5.2"; "glm-5.1"; "glm-5" ] test_hybrid
    ; "forced with a depth",
      bindings [ "glm-5.4"; "glm-5.3"; "glm-5.3-flash" ] test_forced_with_depth
    ; "undeclared", bindings [ "unlisted-glm-model" ] test_no_toggle
    ; "openai-compatible explicit enable", List.map (fun (model, control) ->
        Alcotest.test_case model `Quick (test_openai_compat_explicit_enable model control))
        [ "glm-5.3-flash", Capabilities.Reasoning_effort_default_on
        ; "unlisted-glm-model", Capabilities.No_thinking_control
        ]
    ; "non-reasoning defaults",
      [ Alcotest.test_case "devstral-2:123b and GLM base" `Quick
          test_nonreasoning_default_omits_thinking ]
    ; "anonymous native", List.map (fun (model, control) ->
        Alcotest.test_case model `Quick (test_native_binding model control))
        [ "glm-5.1", Capabilities.Thinking_object_only
        ; "glm-5.3", Capabilities.Reasoning_effort_default_on
        ; "glm-5.3-flash", Capabilities.Reasoning_effort_default_on
        ; "glm-5.4", Capabilities.Reasoning_effort_default_on
        ; "glm-5.1-unlisted", Capabilities.No_thinking_control
        ; "unlisted-glm-model", Capabilities.No_thinking_control
        ]
    ]
;;
