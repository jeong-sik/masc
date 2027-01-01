open Alcotest
open Masc
open Test_schedule_tool_wiring_fixture

(* [required] is absent when nothing is mandatory and a list otherwise, so
   read both shapes into the one fact the callers below want. *)
let required_names (schema : Yojson.Safe.t) =
  let open Yojson.Safe.Util in
  match schema |> member "required" with
  | `Null -> []
  | value -> value |> to_list |> List.map to_string
;;

let test_flat_tool_surface () =
  let names =
    Tool_schemas_schedule.definitions
    |> List.map (fun (definition : Tool_schemas_schedule.definition) ->
      let schema : Masc_domain.tool_schema = definition.schema in
      schema.name)
  in
  check (list string) "schedule tools"
    [ "masc_schedule_create"
    ; "masc_schedule_update"
    ; "masc_schedule_list"
    ; "masc_schedule_get"
    ; "masc_schedule_cancel"
    ; "masc_schedule_note_add"
    ; "masc_schedule_notes_list"
    ; "masc_schedule_lane_act_create"
    ; "masc_schedule_lane_act_update"
    ]
    names;
  check (list string) "public schedule surface" names
    Tool_catalog_surfaces.public_schedule_surface_tools;
  let keeper_schedule_tools =
    Keeper_tool_descriptor.model_visible_descriptors ()
    |> List.concat_map Keeper_tool_descriptor.keeper_model_names
    |> List.filter (String.starts_with ~prefix:"masc_schedule_")
  in
  check (list string) "descriptor-projected keeper schedule surface" names
    keeper_schedule_tools;
  let inventory_names =
    Tool_misc_introspection.inventory (Tool_dispatch.Snapshot.current ())
    |> List.map (fun (entry : Tool_misc_introspection.entry) -> entry.name)
  in
  List.iter
    (fun name ->
       check bool ("registered tool name: " ^ name) true (Config.is_raw_tool_name name);
       check bool ("listed in the tool inventory: " ^ name) true (List.mem name inventory_names);
       check bool ("tag registered: " ^ name) true
         (Tool_dispatch.lookup_tag name = Some Tool_dispatch.Mod_schedule))
    names;
  let create_schema : Masc_domain.tool_schema =
    (schedule_definition Tool_schemas_schedule.Create_request).schema
  in
  let open Yojson.Safe.Util in
  check bool "create schema is closed" false
    (create_schema.input_schema |> member "additionalProperties" |> to_bool);
  (* Assert the fact -- which fields the schema makes mandatory -- rather than
     the JSON shape it uses to say it. The pre-TOML builder always emitted
     [required] and defaulted it to [[]]; the TOML builder omits the key when
     nothing is required. Both are legal JSON Schema, so this test should not
     be the thing that decides between them.

     The schema once said nothing was mandatory while the runtime rejected a
     call missing keeper_name or message, so a caller reading the declaration
     and sending [{}] was following it and still refused. Then one tool took
     either a Keeper wake or a Lane action as two [oneOf] alternatives, and
     callers filled the fields of the kind they did not want. Each kind now
     has its own tools, so a schema states its mandatory fields as plain
     [required] and offers no field of the other kind. *)
  let offers schema name =
    match member "properties" schema with
    | `Assoc properties -> List.mem_assoc name properties
    | _ -> false
  in
  let has_alternatives schema =
    match member "oneOf" schema with
    | `Null -> false
    | _ -> true
  in
  let lane_fields = [ "installation_id"; "action" ] in
  let wake_fields = [ "keeper_name"; "message"; "title"; "urgency"; "delivery" ] in
  let check_shape label (schema : Masc_domain.tool_schema) ~required ~absent =
    check (list string) (label ^ " requires its own fields") required
      (required_names schema.input_schema);
    check bool (label ^ " states no alternatives") false (has_alternatives schema.input_schema);
    check (list string) (label ^ " offers no field of the other kind") []
      (List.filter (offers schema.input_schema) absent)
  in
  check_shape "create" create_schema ~required:[ "keeper_name"; "message" ] ~absent:lane_fields;
  (* The migration accepts an omitted recurrence after loading the schedule so
     it can keep the stored one. *)
  check_shape "update"
    (schedule_definition Tool_schemas_schedule.Update_request).schema
    ~required:[ "schedule_id"; "keeper_name"; "message" ]
    ~absent:lane_fields;
  check_shape "lane act create"
    (schedule_definition Tool_schemas_schedule.Create_lane_act_request).schema
    ~required:[ "installation_id"; "action" ]
    ~absent:wake_fields;
  check_shape "lane act update"
    (schedule_definition Tool_schemas_schedule.Update_lane_act_request).schema
    ~required:[ "schedule_id"; "installation_id"; "action" ]
    ~absent:wake_fields;
  let get_schema : Masc_domain.tool_schema =
    (schedule_definition Tool_schemas_schedule.Get_request).schema
  in
  check (list string) "get requires the durable schedule pointer"
    [ "schedule_id" ]
    (required_names get_schema.input_schema);
  let list_schema : Masc_domain.tool_schema =
    (schedule_definition Tool_schemas_schedule.List_requests).schema
  in
  (* 521 of the listing calls in September sent no arguments and read every
     row. Whose rows is now a choice the call has to make. *)
  check (list string) "list requires the owner selector"
    [ "owner" ]
    (required_names list_schema.input_schema)
;;

let test_reconcile_duplicate () =
  with_config @@ fun config ->
  let schedule_id = "lost-reply" in
  let send ?caller message =
    dispatch_exn ?caller config Tool_schemas_schedule.Create_request
      (create_args ~schedule_id ~message ())
  in
  let original = send "first" in
  check bool "the first creation committed" true (Tool_result.is_success original);
  let open Yojson.Safe.Util in
  let observed = Tool_result.data original |> member "schedule_instance_id" |> to_string in
  let retry ?caller message =
    let result = send ?caller message in
    check_refusal "a second creation" Schedule_contract_values.Refusal_schedule_already_exists result;
    Tool_result.data result
  in
  let same = retry "first" in
  check string "the earlier registration can be reconciled" observed
    (same |> member "existing" |> member "schedule_instance_id" |> to_string);
  let different = retry "revised" in
  check string "the new draft did not replace the earlier instance" observed
    (different |> member "existing_instance_id" |> to_string);
  check bool "a different draft cannot recover message contents" true (member "existing" different = `Null);
  List.iter (fun caller ->
      let other = retry ~caller "first" in
      check bool "neither another name nor a different actor kind receives the prior row" true
        (member "existing" other = `Null && member "existing_instance_id" other = `Null))
    [ Tool_schedule.Named_caller "other"; Tool_schedule.Operator_caller "scheduler-agent" ];
  check string "only one registration" observed (stored_schedule config schedule_id).schedule_instance_id
;;

let test_create_list_get_cancel () =
  with_config
  @@ fun config ->
  let create =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (create_args ~schedule_id:"sched-tools" ())
  in
  check bool "create succeeds" true (Tool_result.is_success create);
  let open Yojson.Safe.Util in
  check string "created status" "scheduled"
    (Tool_result.data create |> member "status" |> to_string);
  check string "created payload support" "supported"
    (Tool_result.data create |> member "payload_support" |> to_string);
  check string "no continuation stamps an explicit no-delivery policy" "none"
    (Tool_result.data create
     |> member "payload"
     |> member "body"
     |> member "result_delivery"
     |> member "policy"
     |> to_string);
  let list_result =
    dispatch_exn config Tool_schemas_schedule.List_requests
      (`Assoc [ "owner", `String "all"; "limit", `Int 10 ])
  in
  check bool "list succeeds" true (Tool_result.is_success list_result);
  check int "one schedule listed" 1
    (Tool_result.data list_result |> member "schedules" |> to_list |> List.length);
  let get_result =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String "sched-tools" ])
  in
  check bool "get succeeds" true (Tool_result.is_success get_result);
  check string "get id" "sched-tools"
    (Tool_result.data get_result |> member "schedule_id" |> to_string);
  let cancel_result =
    dispatch_exn config Tool_schemas_schedule.Cancel_request
      (`Assoc
        [ "schedule_id", `String "sched-tools"
        ; "reason", `String "superseded"
        ])
  in
  check bool "cancel succeeds" true (Tool_result.is_success cancel_result);
  check string "cancelled status" "cancelled"
    (Tool_result.data cancel_result
     |> member "schedule"
     |> member "status"
     |> to_string)
;;

(* The checkpoint encoder rejects an object that binds the same key twice,
   and it runs after the tool has already succeeded: a duplicate key in a
   schedule result failed the whole turn at
   [Checkpoint v11 message[_].content[_].json], which is how one keeper
   lost 12 consecutive turns on 2026-08-29 ("recurrence" was emitted by
   [schedule_request_to_yojson] and appended a second time by
   [schedule_request_json]). This asserts the same rule the encoder applies,
   on every schedule result shape, so the next appended field that shadows a
   base one fails here instead of on a live keeper. *)
let check_no_duplicate_keys label json =
  match Agent_core.Execution_json.validate ~context:label json with
  | Ok () -> ()
  | Error error ->
    fail (Agent_core.Execution_json.validation_error_to_string error)
;;

let test_results_survive_the_checkpoint_encoder () =
  with_config
  @@ fun config ->
  let create =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (create_args ~schedule_id:"sched-canonical" ())
  in
  check_no_duplicate_keys "create result" (Tool_result.data create);
  let update =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (create_args ~schedule_id:"sched-canonical" ~recurrence_kind:"one_shot"
         ~message:"updated" ())
  in
  check_no_duplicate_keys "update result" (Tool_result.data update);
  let list_result =
    dispatch_exn config Tool_schemas_schedule.List_requests
      (`Assoc [ "owner", `String "all"; "limit", `Int 10 ])
  in
  check_no_duplicate_keys "list result" (Tool_result.data list_result);
  let get_result =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String "sched-canonical" ])
  in
  check_no_duplicate_keys "get result" (Tool_result.data get_result);
  let cancel_result =
    dispatch_exn config Tool_schemas_schedule.Cancel_request
      (`Assoc
        [ "schedule_id", `String "sched-canonical"
        ; "reason", `String "superseded"
        ])
  in
  check_no_duplicate_keys "cancel result" (Tool_result.data cancel_result)
;;

let test_creation_boundary_owns_result_delivery_destination () =
  with_config
  @@ fun config ->
  let channel =
    match Keeper_continuation_channel.dashboard ~thread_id:"dashboard-thread-42" with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  (* A caller used to be able to send a result_delivery of its own inside the
     payload envelope, and the boundary overwrote it. The envelope is gone, so
     there is no argument that names a destination -- the route below comes
     from the creating turn's continuation and nowhere else. *)
  let result =
    dispatch_exn
      ~continuation_channel:channel
      config
      Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-owned-result-destination"
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "return the result to the invoking thread"
        ])
  in
  check bool "routed schedule creation succeeds" true
    (Tool_result.is_success result);
  let open Yojson.Safe.Util in
  let stored_delivery =
    Tool_result.data result
    |> member "payload"
    |> member "body"
    |> member "result_delivery"
  in
  check string "creation boundary selects reply-to-origin" "reply_to_origin"
    (stored_delivery |> member "policy" |> to_string);
  check bool "exact invoking route is persisted" true
    (Yojson.Safe.equal
       (stored_delivery |> member "channel")
       (Keeper_continuation_channel.to_yojson channel));
  let stored_body_fields =
    Tool_result.data result
    |> member "payload"
    |> member "body"
    |> to_assoc
  in
  check int "forged duplicate delivery fields are replaced once" 1
    (List.fold_left
       (fun count (name, _) ->
          if String.equal name "result_delivery" then count + 1 else count)
       0
       stored_body_fields);
  let request =
    match
      Schedule_store.get_schedule
        config
        ~schedule_id:"sched-owned-result-destination"
    with
    | Some request -> request
    | None -> fail "routed schedule was not persisted"
  in
  (match Schedule_payload_projection.result_delivery request with
   | Ok (Some persisted) ->
     check bool "typed projection preserves exact route" true
       (Keeper_continuation_channel.same_route channel persisted)
   | Ok None -> fail "routed schedule lost its result destination"
   | Error detail -> fail detail)
;;

let test_create_accepts_explicit_iso8601_offset () =
  with_config
  @@ fun config ->
  let create ~schedule_id ~due_at_iso =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String schedule_id
        ; "due_at_iso", `String due_at_iso
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "run at nine in Korea"
        ])
  in
  let result =
    create
      ~schedule_id:"sched-kst-offset"
      ~due_at_iso:"2099-08-02T09:00:00+09:00"
  in
  check bool "explicit ISO-8601 offset accepted" true (Tool_result.is_success result);
  let open Yojson.Safe.Util in
  check string "offset normalized to UTC" "2099-08-02T00:00:00Z"
    (Tool_result.data result |> member "due_at_iso" |> to_string);
  let west =
    create
      ~schedule_id:"sched-west-offset"
      ~due_at_iso:"2099-01-02T00:30:00-03:30"
  in
  check bool "negative ISO-8601 offset accepted" true (Tool_result.is_success west);
  check string "negative offset normalized to UTC" "2099-01-02T04:00:00Z"
    (Tool_result.data west |> member "due_at_iso" |> to_string);
  let fractional =
    create
      ~schedule_id:"sched-fractional-offset"
      ~due_at_iso:"2099-01-02T09:00:00.123456789+09:00"
  in
  check bool "fractional RFC 3339 accepted" true (Tool_result.is_success fractional);
  check string "fraction normalized to whole-second UTC" "2099-01-02T00:00:00Z"
    (Tool_result.data fractional |> member "due_at_iso" |> to_string);
  let near_boundary =
    create
      ~schedule_id:"sched-fraction-boundary"
      ~due_at_iso:"2099-01-02T09:00:00.999999999999+09:00"
  in
  check bool "near-boundary fraction accepted" true
    (Tool_result.is_success near_boundary);
  check string "fraction truncates before float conversion" "2099-01-02T00:00:00Z"
    (Tool_result.data near_boundary |> member "due_at_iso" |> to_string);
  let non_rfc3339 =
    create
      ~schedule_id:"sched-non-rfc3339-offset"
      ~due_at_iso:"2099-01-02T09:00:00+0900"
  in
  check bool "offset without colon rejected" false (Tool_result.is_success non_rfc3339);
  let invalid =
    create
      ~schedule_id:"sched-invalid-date"
      ~due_at_iso:"2099-02-29T09:00:00+09:00"
  in
  check bool "invalid civil date rejected" false (Tool_result.is_success invalid);
  check bool "invalid date error is explicit" true
    (String_util.contains_substring
       (Tool_result.message invalid)
       "due_at_iso must be")
;;

let test_removed_convenience_input_does_not_synthesize_payload () =
  with_config
  @@ fun config ->
  let result =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-removed-convenience"
        ; "due_at_unix", `Float future_due_at
        ; "board_content", `String "must not become a scheduled product effect"
        ])
  in
  check bool "removed convenience input rejected" false (Tool_result.is_success result);
  check bool "the refusal names the missing field" true
    (String_util.contains_substring
       (Tool_result.message result)
       "keeper_name is required");
  check int "removed convenience input is not persisted" 0
    (List.length (Schedule_store.read_state config).schedules)
;;

let test_unregistered_wake_target_rejected () =
  with_config
  @@ fun config ->
  let ghost_args allow =
    `Assoc
      ([ "schedule_id", `String "sched-ghost-target"
       ; "due_at_unix", `Float future_due_at
       ; "keeper_name", `String "ghost-keeper"
       ; "message", `String "wake for a keeper that does not exist"
       ]
       @ if allow then [ "allow_unregistered_keeper", `Bool true ] else [])
  in
  let rejected = dispatch_exn config Tool_schemas_schedule.Create_request (ghost_args false) in
  check bool "unregistered wake target rejected" false (Tool_result.is_success rejected);
  check bool "rejection names the missing keeper metadata" true
    (String_util.contains_substring
       (Tool_result.message rejected)
       "has no durable metadata");
  check int "rejected schedule is not persisted" 0
    (List.length (Schedule_store.read_state config).schedules);
  let allowed = dispatch_exn config Tool_schemas_schedule.Create_request (ghost_args true) in
  check bool "explicit opt-in schedules the unregistered target" true
    (Tool_result.is_success allowed);
  check int "opted-in schedule persisted" 1
    (List.length (Schedule_store.read_state config).schedules)
;;

(* The creation tool no longer takes a kind -- the runtime stamps the one that
   exists -- so an unsupported kind cannot arrive through it. The validator
   still takes raw JSON and is still what a second producer would go through,
   so its rejection is checked where it lives rather than through a caller
   that can no longer express the input. *)
let test_unknown_payload_kind_is_rejected_by_the_validator () =
  let rejection =
    Schedule_payload_projection.validate_request_payload_for_creation_detailed
      ~payload:
        (`Assoc [ "kind", `String "unknown.payload"; "body", `Assoc [] ])
  in
  match rejection with
  | Ok () -> fail "unsupported kind was accepted"
  | Error rejection ->
    check bool "typed error names unsupported kind" true
      (String_util.contains_substring
         (Schedule_payload_projection.creation_rejection_message rejection)
         "unsupported schedule payload kind: unknown.payload")
;;

(* The body used to take anything: an unknown key was persisted at creation
   and then dropped by the consumer, which is how a live schedule ended up
   carrying a channel_id no dispatch ever saw (#25689). The body is now built
   by the runtime from declared arguments, so the same key arrives as an
   undeclared argument and the tool's closed declaration is what refuses it.

   Checked through [Tool_input_validation] rather than [Tool_schedule.dispatch]
   because that is where the refusal happens on every path a caller can reach:
   the MCP server runs it as a pre-hook, and the Keeper descriptor and plan
   paths call it directly. [Tool_schedule.dispatch] is below that line -- the
   test helper calls it with no validation in front, which no caller does. *)
let test_unknown_field_is_rejected_before_persistence () =
  let create_schema : Masc_domain.tool_schema =
    (schedule_definition Tool_schemas_schedule.Create_request).schema
  in
  let validated =
    Tool_input_validation.validate_args
      ~schema:create_schema.input_schema
      ~name:"masc_schedule_create"
      ~args:
        (`Assoc
          [ "schedule_id", `String "sched-unknown-body-field"
          ; "due_at_unix", `Float future_due_at
          ; "keeper_name", `String "alpha"
          ; "message", `String "wake up"
          ; "channel_id", `String "C123"
          ])
      ()
  in
  match validated with
  | Ok _ -> fail "an undeclared field was accepted"
  | Error rejection ->
    check bool "the error names the field" true
      (String_util.contains_substring (Tool_result.message rejection) "channel_id")
;;

(* An empty call was schema-valid while the runtime refused it, and callers
   sent one: 17 of the recorded masc_schedule_create calls carried no
   arguments at all. Now the same boundary that runs before dispatch says
   which two are missing. *)
let test_empty_call_is_rejected_by_name () =
  let create_schema : Masc_domain.tool_schema =
    (schedule_definition Tool_schemas_schedule.Create_request).schema
  in
  match
    Tool_input_validation.validate_args
      ~schema:create_schema.input_schema
      ~name:"masc_schedule_create"
      ~args:(`Assoc [])
      ()
  with
  | Ok _ -> fail "an empty call was accepted"
  | Error rejection ->
    let message = Tool_result.message rejection in
    check bool "the error names keeper_name" true
      (String_util.contains_substring message "keeper_name");
    check bool "the error names message" true
      (String_util.contains_substring message "message")
;;

let test_known_fields_still_create () =
  with_config
  @@ fun config ->
  let result =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-known-body-fields"
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "alpha"
        ; "message", `String "wake up"
        ; "title", `String "a title"
        ; "urgency", `String "normal"
        ; "allow_unregistered_keeper", `Bool true
        ])
  in
  check bool "every declared field is accepted" true
    (Tool_result.is_success result)
;;

let test_keeper_wake_schema_validation () =
  with_config
  @@ fun config ->
  let valid =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-wake"
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "run maintenance"
        ; "urgency", `String "normal"
        ])
  in
  check bool "valid wake accepted" true (Tool_result.is_success valid);
  let invalid =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-wake-invalid"
        ; "due_at_unix", `Float future_due_at
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "run maintenance"
        ; "urgency", `String "urgent-ish"
        ])
  in
  check bool "invalid urgency rejected" false (Tool_result.is_success invalid);
  check bool "invalid urgency visible" true
    (String_util.contains_substring
       (Tool_result.message invalid)
       "unknown urgency: urgent-ish")
;;

(* A Lane action is scheduled through its own tool, which takes its
   installation and action and no field of a Keeper wake (RFC operator-quiz
   §4.7). *)
let test_lane_act_schedule_is_created_from_its_own_fields () =
  with_config
  @@ fun config ->
  let create schedule_id fields =
    dispatch_exn config Tool_schemas_schedule.Create_lane_act_request
      (`Assoc ([ "schedule_id", `String schedule_id; "due_at_unix", `Float future_due_at ] @ fields))
  in
  let compose = `Assoc [ "kind", `String "compose" ] in
  let created =
    create "sched-lane" [ "installation_id", `String "operator-quiz"; "action", compose ]
  in
  check bool "a Lane action is created" true (Tool_result.is_success created);
  (match
     List.find_opt
       (fun (request : Schedule_domain.schedule_request) ->
          String.equal request.schedule_id "sched-lane")
       (Schedule_store.read_state config).schedules
   with
   | Some request ->
     check bool "its payload is masc.lane_act with exactly its fields" true
       (Yojson.Safe.equal
          (Schedule_domain.payload_to_yojson request.payload)
          (`Assoc
             [ "kind", `String Schedule_supported_kinds.lane_act
             ; "body", `Assoc [ "installation_id", `String "operator-quiz"; "action", compose ] ]))
   | None -> fail "the Lane action schedule was not stored");
  let refused label fields =
    check bool label false (Tool_result.is_success (create ("sched-" ^ label) fields))
  in
  refused "no-fields" [];
  refused "action-not-an-object"
    [ "installation_id", `String "operator-quiz"; "action", `String "compose" ];
  refused "blank-installation" [ "installation_id", `String " "; "action", compose ];
  (* The boundary every MCP and Keeper call crosses first reads each tool's
     own fields from its schema. *)
  let admitted action name fields =
    let schema : Masc_domain.tool_schema = (schedule_definition action).schema in
    Result.is_ok
      (Tool_input_validation.validate_args ~schema:schema.input_schema ~name
         ~args:(`Assoc ([ "due_at_unix", `Float future_due_at ] @ fields)) ())
  in
  let lane = admitted Tool_schemas_schedule.Create_lane_act_request "masc_schedule_lane_act_create" in
  let wake = admitted Tool_schemas_schedule.Create_request "masc_schedule_create" in
  let lane_fields = [ "installation_id", `String "operator-quiz"; "action", compose ] in
  let wake_fields = [ "keeper_name", `String "schedule-keeper"; "message", `String "run" ] in
  check bool "the Lane action schema admits a Lane action" true (lane lane_fields);
  check bool "the Lane action schema refuses a Keeper wake's fields" false
    (lane (lane_fields @ wake_fields));
  check bool "the Lane action schema refuses a wake title" false
    (lane (lane_fields @ [ "title", `String "t" ]));
  check bool "the wake schema admits a Keeper wake" true (wake wake_fields);
  (* The placeholders callers sent while one tool offered both sets. *)
  check bool "the wake schema refuses an installation_id" false
    (wake (wake_fields @ [ "installation_id", `String "x" ]));
  check bool "the wake schema refuses an action" false
    (wake (wake_fields @ [ "action", `Assoc [ "kind", `String "noop" ] ]));
  check bool "the wake schema refuses a Lane action alone" false (wake lane_fields)
;;

let test_schedule_store_error_is_explicit () =
  with_config
  @@ fun config ->
  Workspace_core.write_text
    config
    (Filename.concat (Workspace_utils.masc_dir config) "schedules.json")
    "{not-json";
  let result =
    dispatch_exn config Tool_schemas_schedule.List_requests
      (`Assoc [ "owner", `String "all" ])
  in
  check bool "list fails" false (Tool_result.is_success result);
  check bool "store failure visible" true
    (String_util.contains_substring
       (Tool_result.message result)
       "schedule store read failed")
;;

let test_keeper_wake_target_validation_is_inside_creation_fence () =
  with_config
  @@ fun config ->
  let fence_active = ref false in
  let validation_saw_fence = ref false in
  let registered_target_check =
    Atomic.get Workspace_hooks.schedule_wake_target_registered_fn
  in
  Atomic.set Workspace_hooks.schedule_wake_target_registered_fn
    (fun config keeper_name ->
       if !fence_active then validation_saw_fence := true;
       registered_target_check config keeper_name);
  let admit_keeper_wake_creation config ~keeper_name create =
    Keeper_schedule_creation_admission.run config ~keeper_name (fun () ->
      fence_active := true;
      Fun.protect ~finally:(fun () -> fence_active := false) create)
  in
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Named_caller "scheduler-agent"
    ; stamp_keeper_wake_result_delivery =
        (fun ~payload ->
           Schedule_payload_projection.set_keeper_wake_result_delivery
             ~payload
             ~channel:None)
    ; admit_keeper_wake_creation
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.schedule_wake_target_registered_fn
        registered_target_check)
    (fun () ->
       let result =
         match
           Tool_schedule.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
             ctx
             ~name:(schedule_tool_name Tool_schemas_schedule.Create_request)
             ~args:(create_args ~schedule_id:"sched-fenced-validation" ())
         with
         | Some result -> result
         | None -> fail "schedule dispatch returned None"
       in
       check bool "fenced schedule creation succeeds" true
         (Tool_result.is_success result);
       check bool "target validation ran inside creation fence" true
         !validation_saw_fence)
;;

let test_keeper_wake_creation_respects_shutdown_fence () =
  with_config
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace.base_path in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let result =
         dispatch_exn config Tool_schemas_schedule.Create_request
           (create_args
              ~schedule_id:"sched-shutdown-fenced"
              ~allow_unregistered_keeper:true
              ())
       in
       check bool "shutdown-fenced schedule creation fails" false
         (Tool_result.is_success result);
       check string "shutdown fence failure is explicit"
         (Printf.sprintf
            "schedule creation rejected by Keeper shutdown fence keeper=%s operation=%s"
            keeper_name
            (Keeper_shutdown_types.Operation_id.to_string operation_id))
         (Tool_result.message result);
       check int "shutdown-fenced schedule is not persisted" 0
         (List.length (Schedule_store.read_state config).schedules))
;;

let test_tool_response_carries_structured_recurrence () =
  with_config
  @@ fun config ->
  (* The dashboard projection and the tool response describe the same
     `schedule_request`. Sending only `recurrence_kind` here made the client
     rebuild the structure from flattened strings, with an unknown-shape
     fallback at the end of that chain. The full request is
     masc_schedule_get's; a listing row carries the summary sentence. *)
  let recurrence = Schedule_domain.Interval { interval_sec = 60 } in
  let _request =
    create_service_exn
      config
      ~schedule_id:"sched-structured-recurrence"
      ~due_at:200.0
      ~payload:(keeper_wake_payload "every minute")
      ~recurrence
      ()
  in
  let got =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String "sched-structured-recurrence" ])
  in
  let open Yojson.Safe.Util in
  let entry = Tool_result.data got in
  check bool "recurrence is present" true (entry |> member "recurrence" <> `Null);
  check string "recurrence matches the domain serialiser"
    (Yojson.Safe.to_string (Schedule_domain.recurrence_to_yojson recurrence))
    (Yojson.Safe.to_string (entry |> member "recurrence"));
  let listed =
    dispatch_exn config Tool_schemas_schedule.List_requests
      (`Assoc [ "owner", `String "all" ])
  in
  let row =
    match Tool_result.data listed |> member "schedules" |> to_list with
    | [ row ] -> row
    | rows -> failf "expected one listed row, got %d" (List.length rows)
  in
  check string "listing row carries the recurrence summary"
    (Schedule_domain.recurrence_summary recurrence)
    (row |> member "recurrence_summary" |> to_string)
;;

(* Jazz-developer created a wake at 03:37:42Z due at 03:36:00Z. It was stored
   as scheduled, the next refresh marked it due, and it fired at 03:37:54Z --
   a delay measurement that measured nothing, and nothing said so. *)
let test_published_create_with_missing_acknowledgement () =
  with_config @@ fun config ->
  let schedule_id = "published-without-ack" in
  let admit_keeper_wake_creation _ ~keeper_name:_ create =
    match create () with
    | Error _ as error -> error
    | Ok _ -> Error (Schedule_service.Store_error
        (Schedule_store.Persistence_failed "confirmation unavailable"))
  in
  let ctx = { (schedule_ctx config) with admit_keeper_wake_creation } in
  let result = Tool_schedule.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ctx ~name:(schedule_tool_name Tool_schemas_schedule.Create_request)
      ~args:(create_args ~schedule_id ()) in
  check bool "the caller may not assume non-execution" true
    (match result with
     | Some (Tool_result.Failed { effect_disposition = Tool_result.Effect_outcome_unknown; _ }) -> true
     | _ -> false);
  match Schedule_store.read_state_result config with
  | Ok { schedules = [request]; _ } ->
    check string "the lost acknowledgement followed a real write" schedule_id
      request.Schedule_domain.schedule_id
  | Ok _ | Error _ -> fail "expected exactly one durable schedule"
;;

let test_create_refuses_a_due_time_behind_the_clock () =
  with_config
  @@ fun config ->
  let refused =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        [ "schedule_id", `String "sched-already-past"
        ; "due_at_iso", `String "2026-09-15T03:36:00Z"
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "measure the wake delay"
        ])
  in
  check_refusal "a past due time"
    Schedule_contract_values.Refusal_due_already_past refused;
  check bool "service refused before storage" true
    (match refused with
     | Tool_result.Failed { effect_disposition = Tool_result.Proven_pre_effect; _ } -> true
     | _ -> false);
  let open Yojson.Safe.Util in
  check string "the refusal echoes the due time it read" "2026-09-15T03:36:00Z"
    (Tool_result.data refused |> member "due_at_iso" |> to_string);
  check bool "the refusal says what now was" true
    (Tool_result.data refused |> member "now_iso" <> `Null);
  check int "nothing is stored" 0
    (List.length (Schedule_store.read_state config).schedules)
;;

(* The comparison is with the current whole second, because an RFC 3339 due
   time arrives cut to whole seconds: "now" written as an ISO time is the
   current second, and it must not be refused for the fraction it lost. *)
let test_the_current_second_is_not_past () =
  with_config
  @@ fun config ->
  let create ~schedule_id ~due_at =
    Schedule_service.create config ~runner_tick_sec ~now:1_000.9 ~schedule_id
      ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent")
      ~due_at ~payload:(keeper_wake_payload "now") ~source:Schedule_domain.Operator_request ()
  in
  (match create ~schedule_id:"sched-this-second" ~due_at:1_000.0 with
   | Ok request ->
     check string "the current second is accepted" "scheduled"
       (Schedule_domain.schedule_status_to_string request.Schedule_domain.status)
   | Error err -> fail (Schedule_service.service_error_to_string err));
  match create ~schedule_id:"sched-last-second" ~due_at:999.0 with
  | Ok _ -> fail "the previous second was accepted"
  | Error (Schedule_service.Due_already_past { due_at; now }) ->
    check (float 0.0) "the refused due time" 999.0 due_at;
    check (float 0.0) "now is the whole second compared" 1_000.0 now
  | Error err -> fail (Schedule_service.service_error_to_string err)
;;

(* A call gives one due input, or none when a calendar recurrence derives
   it. Two inputs are refused with the names the call gave, and an input of
   the wrong JSON type is refused rather than read as absent. *)
let test_a_call_gives_exactly_one_due_input () =
  with_config
  @@ fun config ->
  let create extra =
    dispatch_exn config Tool_schemas_schedule.Create_request (wake_args ~extra ())
  in
  let conflict =
    create [ "due_at_unix", `Float future_due_at; "due_at_iso", `String "2100-01-01T00:00:00Z" ]
  in
  check_refusal "unix and iso together"
    Schedule_contract_values.Refusal_due_inputs_conflict conflict;
  let open Yojson.Safe.Util in
  check (list string) "the refusal names what the call gave"
    [ "due_at_unix"; "due_at_iso" ]
    (Tool_result.data conflict |> member "given" |> to_list |> List.map to_string);
  check_refusal "a delay with an absolute time"
    Schedule_contract_values.Refusal_due_inputs_conflict
    (create [ "due_in_sec", `Int 60; "due_at_unix", `Float future_due_at ]);
  check_refusal "no due input on a one-shot"
    Schedule_contract_values.Refusal_due_input_missing
    (create []);
  check_refusal "a zero delay"
    Schedule_contract_values.Refusal_argument_out_of_range
    (create [ "due_in_sec", `Int 0 ]);
  let wrong_type = create [ "due_in_sec", `String "60"; "due_at_unix", `Float future_due_at ] in
  check bool "a mistyped delay is refused, not skipped" false
    (Tool_result.is_success wrong_type);
  check bool "the refusal names the type" true
    (String_util.contains_substring (Tool_result.message wrong_type) "due_in_sec must be an integer");
  check int "no refused call is stored" 0
    (List.length (Schedule_store.read_state config).schedules)
;;

(* The schedule runner looks once per tick, so an interval shorter than the
   ticks of one run would fire less often than the stored interval says
   (#38176). A Keeper wake runs in one tick. A Lane act takes two: it is handed
   over in one and accepted in the next. The tool refuses a shorter interval as
   a typed out-of-range argument that says the smallest interval it takes, the
   tick, and what the call gave; the smallest one is created. The tick is the
   one the production runner sleeps on, read from the same value the tool
   reads. *)
let check_pre_effect label result =
  check bool (label ^ " stops before storage") true
    (match result with
     | Tool_result.Failed { effect_disposition = Tool_result.Proven_pre_effect; _ } -> true
     | Tool_result.Failed _ | Tool_result.Completed _ | Tool_result.Deferred _ -> false)
;;

let check_smallest_interval action ~ticks_per_run args =
  with_config
  @@ fun config ->
  let runner_tick_sec = Env_config_runtime_services.ScheduleRunner.interval_sec_live () in
  let minimum = int_of_float (Float.ceil (runner_tick_sec *. float_of_int ticks_per_run)) in
  let create interval_sec =
    dispatch_exn config action
      (args
         [ "due_at_unix", `Float future_due_at
         ; "recurrence_kind", `String "interval"
         ; "recurrence_interval_sec", `Int interval_sec
         ])
  in
  let below = minimum - 1 in
  let refused = create below in
  check_pre_effect "interval too short" refused;
  check_refusal "interval below the smallest one"
    Schedule_contract_values.Refusal_argument_out_of_range refused;
  let open Yojson.Safe.Util in
  let data = Tool_result.data refused in
  check string "names the field" "recurrence_interval_sec"
    (data |> member "field" |> to_string);
  check int "says the smallest interval taken" minimum (data |> member "minimum" |> to_int);
  check (float 0.0) "says the runner tick" runner_tick_sec
    (data |> member "runner_tick_sec" |> to_number);
  check int "says what the call gave" below (data |> member "given" |> to_int);
  check int "the refused call is not stored" 0
    (List.length (Schedule_store.read_state config).schedules);
  let created = create minimum in
  check bool "the smallest interval is created" true (Tool_result.is_success created);
  check int "the created schedule is stored" 1
    (List.length (Schedule_store.read_state config).schedules)
;;

let test_create_refuses_an_interval_below_the_runner_tick () =
  check_smallest_interval Tool_schemas_schedule.Create_request ~ticks_per_run:1
    (fun extra -> wake_args ~extra ())
;;

let test_create_refuses_a_lane_act_interval_below_two_runner_ticks () =
  check_smallest_interval Tool_schemas_schedule.Create_lane_act_request ~ticks_per_run:2
    (fun extra ->
       `Assoc
         ([ "installation_id", `String "operator-quiz"
          ; "action", `Assoc [ "kind", `String "compose" ]
          ]
          @ extra))
;;

let test_create_and_update_refuse_expiry_before_reachable_due () =
  with_config
  @@ fun config ->
  let tick = Env_config_runtime_services.ScheduleRunner.interval_sec_live () in
  let create_with expires_at =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (wake_args
         ~extra:
           [ "due_at_unix", `Float future_due_at
           ; "expires_at_unix", `Float expires_at
           ]
         ())
  in
  let check_expiry_refusal label result =
    check_pre_effect label result;
    check_refusal label Schedule_contract_values.Refusal_argument_out_of_range result;
    let open Yojson.Safe.Util in
    let data = Tool_result.data result in
    check string (label ^ ": field") "expires_at_unix" (data |> member "field" |> to_string);
    check (float 0.0) (label ^ ": runner_tick_sec") tick
      (data |> member "runner_tick_sec" |> to_number)
  in
  check_expiry_refusal "create with expires_at before due_at"
    (create_with (future_due_at -. 60.0));
  check_expiry_refusal "create with expires_at equal to due_at"
    (create_with future_due_at);
  check_expiry_refusal "create with expires_at at due_at + tick"
    (create_with (future_due_at +. tick));
  check int "refused creates stored nothing" 0
    (List.length (Schedule_store.read_state config).schedules);
  let valid = create_with (future_due_at +. tick +. 1.0) in
  check bool "create with expires_at past due_at + tick succeeds" true
    (Tool_result.is_success valid);
  let open Yojson.Safe.Util in
  let schedule_id = Tool_result.data valid |> member "schedule_id" |> to_string in
  let updated_bad =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (wake_args
         ~extra:
           [ "schedule_id", `String schedule_id
           ; "due_at_unix", `Float future_due_at
           ; "expires_at_unix", `Float (future_due_at +. tick)
           ]
         ())
  in
  check_expiry_refusal "update with expires_at at due_at + tick" updated_bad;
  let updated_good =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (wake_args
         ~extra:
           [ "schedule_id", `String schedule_id
           ; "due_at_unix", `Float future_due_at
           ; "expires_at_unix", `Float (future_due_at +. tick +. 5.0)
           ]
         ())
  in
  check bool "update with expires_at past due_at + tick succeeds" true
    (Tool_result.is_success updated_good)
;;

(* A Keeper has the current time on its turn's first request only. A delay
   counts from the server's dispatch clock, so it needs none. *)
let test_due_in_sec_counts_from_the_dispatch_clock () =
  with_config
  @@ fun config ->
  let delay = 90 in
  let before = Unix.gettimeofday () in
  let created =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (wake_args ~extra:[ "due_in_sec", `Int delay ] ())
  in
  let after = Unix.gettimeofday () in
  check bool "a delay creates" true (Tool_result.is_success created);
  let open Yojson.Safe.Util in
  let due_at = Tool_result.data created |> member "due_at" |> to_number in
  let clock_resolution = 1.0 in
  check bool "due is the delay after the dispatch clock" true
    (due_at >= before +. Float.of_int delay -. clock_resolution
     && due_at <= after +. Float.of_int delay +. clock_resolution)
;;

(* requested_at_unix is a replay field a caller may set, so no due time
   counts from it: a daily schedule with no due time takes its first due
   after the dispatch clock whatever requested_at_unix says. *)
let test_a_calendar_first_due_counts_from_dispatch_not_requested_at () =
  with_config
  @@ fun config ->
  let before = Unix.gettimeofday () in
  let created =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (wake_args
         ~extra:
           [ "requested_at_unix", `Float 100.0
           ; "recurrence_kind", `String "daily"
           ; "recurrence_hour", `Int 9
           ; "recurrence_minute", `Int 0
           ; "recurrence_timezone", `String "UTC"
           ]
         ())
  in
  check bool "a daily schedule with an old requested_at creates" true
    (Tool_result.is_success created);
  let open Yojson.Safe.Util in
  check bool "its first due is after the dispatch clock" true
    (Tool_result.data created |> member "due_at" |> to_number >= before);
  check (float 0.0) "requested_at is recorded as given" 100.0
    (Tool_result.data created |> member "requested_at" |> to_number)
;;

(* The arguments that decide which rows a call makes or reads are refused
   when they arrive as another JSON type. Read as absent, a string expiry
   would store a row that never expires and a numeric status would list
   every status. *)
let test_a_mistyped_deciding_argument_is_refused () =
  with_config
  @@ fun config ->
  let expiry =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (wake_args
         ~extra:[ "due_in_sec", `Int 60; "expires_at_unix", `String "tomorrow" ]
         ())
  in
  check bool "a string expiry is refused" false (Tool_result.is_success expiry);
  check bool "the refusal names the expiry type" true
    (String_util.contains_substring
       (Tool_result.message expiry)
       "expires_at_unix must be a number");
  check int "nothing is stored" 0
    (List.length (Schedule_store.read_state config).schedules);
  let status =
    dispatch_exn config Tool_schemas_schedule.List_requests
      (`Assoc [ "owner", `String "all"; "status", `Int 1 ])
  in
  check bool "a numeric status is refused" false (Tool_result.is_success status);
  check bool "the refusal names the status type" true
    (String_util.contains_substring (Tool_result.message status) "status must be a string")
;;

(* The schema advertises the same bounds the handler enforces. The TOML
   cannot read an OCaml constant, so the two are compared here. *)
let test_declared_bounds_match_the_handler () =
  let property action name =
    let schema : Masc_domain.tool_schema = (schedule_definition action).schema in
    let open Yojson.Safe.Util in
    schema.input_schema |> member "properties" |> member name
  in
  let bound json key =
    let open Yojson.Safe.Util in
    json |> member key |> to_int_option
  in
  List.iter
    (fun action ->
       let limit = property action "limit" in
       check (option int) "limit minimum" (Some Tool_schedule.min_list_limit)
         (bound limit "minimum");
       check (option int) "limit maximum" (Some Tool_schedule.max_list_limit)
         (bound limit "maximum"))
    [ Tool_schemas_schedule.List_requests; Tool_schemas_schedule.List_notes ];
  List.iter
    (fun action ->
       check (option int) "due_in_sec minimum" (Some Tool_schedule.min_due_in_sec)
         (bound (property action "due_in_sec") "minimum"))
    [ Tool_schemas_schedule.Create_request
    ; Tool_schemas_schedule.Update_request
    ; Tool_schemas_schedule.Create_lane_act_request
    ; Tool_schemas_schedule.Update_lane_act_request
    ]
;;

let test_create_and_update_reject_out_of_range_unix_timestamps () =
  with_config
  @@ fun config ->
  let open Yojson.Safe.Util in
  let create_with args_extra =
    dispatch_exn config Tool_schemas_schedule.Create_request
      (`Assoc
        ([ "keeper_name", `String "schedule-keeper"
         ; "message", `String "unix bounds check"
         ]
         @ args_extra))
  in
  let check_listed_count label expected =
    let list_result =
      dispatch_exn config Tool_schemas_schedule.List_requests
        (`Assoc [ "owner", `String "all"; "limit", `Int 10 ])
    in
    check bool (label ^ ": list succeeds") true (Tool_result.is_success list_result);
    check int (label ^ ": listed count") expected
      (Tool_result.data list_result |> member "schedules" |> to_list |> List.length)
  in
  let ms_due =
    create_with
      [ "schedule_id", `String "sched-ms-due"
      ; "due_at_unix", `Float 1_763_452_800_000.0
      ]
  in
  check bool "create rejects millisecond due_at_unix" false (Tool_result.is_success ms_due);
  check bool "millisecond refusal hints seconds vs milliseconds" true
    (String_util.contains_substring (Tool_result.message ms_due) "milliseconds");
  check_listed_count "after ms due refusal" 0;
  let ns_due =
    create_with
      [ "schedule_id", `String "sched-ns-due"
      ; "due_at_unix", `Float 1_763_452_800_000_000_000.0
      ]
  in
  check bool "create rejects nanosecond due_at_unix" false (Tool_result.is_success ns_due);
  check bool "nanosecond refusal hints nanoseconds" true
    (String_util.contains_substring (Tool_result.message ns_due) "nanoseconds");
  check_listed_count "after ns due refusal" 0;
  let neg_due =
    create_with
      [ "schedule_id", `String "sched-neg-due"
      ; "due_at_unix", `Float (-1.0)
      ]
  in
  check bool "create rejects negative due_at_unix" false (Tool_result.is_success neg_due);
  let extreme_neg_due =
    create_with
      [ "schedule_id", `String "sched-extreme-neg-due"
      ; "due_at_unix", `Float (-1e20)
      ]
  in
  check bool "create rejects extreme negative due_at_unix without EOVERFLOW" false
    (Tool_result.is_success extreme_neg_due);
  let ms_expires =
    create_with
      [ "schedule_id", `String "sched-ms-expires"
      ; "due_at_unix", `Float future_due_at
      ; "expires_at_unix", `Float 1_763_452_800_000.0
      ]
  in
  check bool "create rejects millisecond expires_at_unix" false
    (Tool_result.is_success ms_expires);
  check_listed_count "after ms expires refusal" 0;
  let valid_create =
    create_with
      [ "schedule_id", `String "sched-bounds-valid"
      ; "due_at_unix", `Float future_due_at
      ]
  in
  check bool "valid create succeeds" true (Tool_result.is_success valid_create);
  let update_ms_due =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (`Assoc
        [ "schedule_id", `String "sched-bounds-valid"
        ; "due_at_unix", `Float 1_763_452_800_000.0
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "bad update due"
        ])
  in
  check bool "update rejects millisecond due_at_unix" false
    (Tool_result.is_success update_ms_due);
  let update_ns_expires =
    dispatch_exn config Tool_schemas_schedule.Update_request
      (`Assoc
        [ "schedule_id", `String "sched-bounds-valid"
        ; "due_at_unix", `Float (future_due_at +. 60.0)
        ; "expires_at_unix", `Float 1_763_452_800_000_000_000.0
        ; "keeper_name", `String "schedule-keeper"
        ; "message", `String "bad update expires"
        ])
  in
  check bool "update rejects nanosecond expires_at_unix" false
    (Tool_result.is_success update_ns_expires);
  let get_result =
    dispatch_exn config Tool_schemas_schedule.Get_request
      (`Assoc [ "schedule_id", `String "sched-bounds-valid" ])
  in
  check bool "get succeeds after rejected updates" true (Tool_result.is_success get_result);
  check (float 0.0) "valid due_at preserved" future_due_at
    (Tool_result.data get_result |> member "due_at" |> to_float);
  check_listed_count "valid schedule intact" 1
;;

let test_create_request_validates_unix_seconds_bounds () =
  let make ~requested_at ~due_at ?expires_at () =
    Schedule_domain.create_request
      ~schedule_id:"sched-boundary"
      ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent")
      ~requested_at
      ~due_at
      ?expires_at
      ~payload:(keeper_wake_payload "boundary wake")
      ~source:Schedule_domain.Operator_request
      ()
  in
  let boundary_request =
    match
      make ~requested_at:0.0 ~due_at:Schedule_domain.max_unix_seconds
        ~expires_at:Schedule_domain.max_unix_seconds ()
    with
    | Ok req -> req
    | Error msg -> fail ("boundary create_request failed: " ^ msg)
  in
  check string "max_unix_seconds formats cleanly as 9999-12-31T23:59:59Z"
    "9999-12-31T23:59:59Z"
    (Masc_domain.iso8601_of_unix_seconds Schedule_domain.max_unix_seconds);
  let boundary_json = Schedule_domain.schedule_request_to_yojson boundary_request in
  (match Schedule_domain.schedule_request_of_yojson boundary_json with
   | Ok decoded ->
     check (float 0.0) "boundary requested_at decoded" 0.0 decoded.requested_at;
     check (float 0.0) "boundary due_at decoded"
       Schedule_domain.max_unix_seconds decoded.due_at
   | Error msg -> fail ("boundary schedule_request_of_yojson failed: " ^ msg));
  List.iter
    (fun (label, attempt) ->
       match attempt with
       | Ok _ -> fail (label ^ ": expected rejection")
       | Error _ -> ())
    [ "millisecond due_at", make ~requested_at:0.0 ~due_at:1_763_452_800_000.0 ()
    ; "nanosecond due_at", make ~requested_at:0.0 ~due_at:1_763_452_800_000_000_000.0 ()
    ; "negative requested_at", make ~requested_at:(-1.0) ~due_at:future_due_at ()
    ; ( "millisecond expires_at"
      , make ~requested_at:0.0 ~due_at:future_due_at ~expires_at:1_763_452_800_000.0 () )
    ; "nan due_at", make ~requested_at:0.0 ~due_at:Float.nan ()
    ; "infinite due_at", make ~requested_at:0.0 ~due_at:Float.infinity ()
    ]
;;

let suites =
  [ ( "create"
    , [ test_case "create and update reject out-of-range unix timestamps" `Quick
            test_create_and_update_reject_out_of_range_unix_timestamps
      ; test_case "create_request validates unix seconds bounds" `Quick
            test_create_request_validates_unix_seconds_bounds
      ; test_case "flat tool surface" `Quick test_flat_tool_surface
      ; test_case "create list get cancel" `Quick test_create_list_get_cancel
      ; test_case "results survive the checkpoint encoder" `Quick
            test_results_survive_the_checkpoint_encoder
      ; test_case "creation boundary owns result delivery destination" `Quick
            test_creation_boundary_owns_result_delivery_destination
      ; test_case "create accepts explicit ISO-8601 offset" `Quick
            test_create_accepts_explicit_iso8601_offset
      ; test_case "removed convenience input does not synthesize payload" `Quick
            test_removed_convenience_input_does_not_synthesize_payload
      ; test_case "unregistered wake target rejected" `Quick
            test_unregistered_wake_target_rejected
      ; test_case "unknown payload kind rejected by the validator" `Quick
            test_unknown_payload_kind_is_rejected_by_the_validator
      ; test_case "unknown field rejected before persistence" `Quick
            test_unknown_field_is_rejected_before_persistence
      ; test_case "empty call rejected by name" `Quick
            test_empty_call_is_rejected_by_name
      ; test_case "every declared field still creates" `Quick
            test_known_fields_still_create
      ; test_case "keeper wake schema validation" `Quick
            test_keeper_wake_schema_validation
      ; test_case "lane act schedule is created from its own fields" `Quick
            test_lane_act_schedule_is_created_from_its_own_fields
      ; test_case "schedule store error is explicit" `Quick
            test_schedule_store_error_is_explicit
      ; test_case "Keeper wake target validation is fenced" `Quick
            test_keeper_wake_target_validation_is_inside_creation_fence
      ; test_case "Keeper wake creation respects shutdown fence" `Quick
            test_keeper_wake_creation_respects_shutdown_fence
      ; test_case "duplicate registration is visible only to its creator with read access" `Quick
          test_reconcile_duplicate
      ; test_case "tool response carries structured recurrence" `Quick
            test_tool_response_carries_structured_recurrence
      ; test_case "lost confirmation after schedule publication" `Quick
            test_published_create_with_missing_acknowledgement
      ; test_case "create refuses a due time behind the clock" `Quick
            test_create_refuses_a_due_time_behind_the_clock
      ; test_case "the current second is not past" `Quick
            test_the_current_second_is_not_past
      ; test_case "a call gives exactly one due input" `Quick
            test_a_call_gives_exactly_one_due_input
      ; test_case "create refuses an interval below the runner tick" `Quick
            test_create_refuses_an_interval_below_the_runner_tick
      ; test_case "create refuses a Lane act interval below two runner ticks" `Quick
            test_create_refuses_a_lane_act_interval_below_two_runner_ticks
      ; test_case "create and update refuse expiry before reachable due" `Quick
            test_create_and_update_refuse_expiry_before_reachable_due
      ; test_case "due_in_sec counts from the dispatch clock" `Quick
            test_due_in_sec_counts_from_the_dispatch_clock
      ; test_case "a calendar first due counts from dispatch, not requested_at" `Quick
            test_a_calendar_first_due_counts_from_dispatch_not_requested_at
      ; test_case "a mistyped deciding argument is refused" `Quick
            test_a_mistyped_deciding_argument_is_refused
      ; test_case "declared bounds match the handler" `Quick
            test_declared_bounds_match_the_handler
      ] )
  ]
