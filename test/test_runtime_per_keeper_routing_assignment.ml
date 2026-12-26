open Alcotest
open Masc
open Test_runtime_per_keeper_routing_fixture

module J = Yojson.Safe.Util
module KMC = Keeper_meta_contract

(* Adopt an empty temp workspace, so its config root holds no keeper
   declaration; the previous workspace comes back on exit. *)
let with_empty_workspace f =
  with_temp_dir "runtime-per-keeper-routing-config" @@ fun root ->
  Masc_test_deps.with_workspace root f
;;

let runtime_config_openai_default =
  {|
[runtime]
default = "gpt"
|}
  ^ order_tables
  ^ account_tables
  ^ model_tables
;;

let runtime_config_messages_http =
  {|
[runtime]
default = "main"

[runtime.assignments]
nu = "main"

[runtime.orders.main]
steps = [{ service = "kimi", model = "kimi-for-coding" }]

[providers.kimi]
display-name = "Kimi Code Plan"
protocol = "messages-http"
endpoint = "https://example.invalid/kimi"

[providers.kimi.credentials]
type = "inline"
value = "test-kimi-key"

[runtime.services.kimi.models.kimi-for-coding]
max-context = 256000
tools-support = true
streaming = true
|}
;;

let test_messages_http_runtime_loads_and_assignment_resolves () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot)
    (fun () ->
       with_model_catalog_content runtime_route_model_catalog @@ fun () ->
       with_temp_dir "runtime-messages-http" @@ fun dir ->
       let path = Filename.concat dir "runtime.toml" in
       write_file path runtime_config_messages_http;
       match Runtime.init_default ~config_path:path with
       | Error msg ->
         Alcotest.failf "messages-http runtime init_default failed: %s" msg
       | Ok () ->
         Alcotest.(check (option string))
           "nu assignment resolves to kimi.kimi-for-coding"
           (Some "kimi.kimi-for-coding")
           (Option.map entry_runtime (KMC.runtime_route_of_keeper_name "nu"));
         Alcotest.(check bool)
           "messages-http runtime is materialized"
           true
           (List.mem "kimi.kimi-for-coding" (Runtime.get_runtime_ids ())))
;;

(* ---- the per-keeper selection actually reaches the dispatcher ---- *)

let test_assignment_drives_the_route () =
  with_runtime_initialized (fun () ->
    (* [routingtest] is assigned the order [gpt] in [[runtime.assignments]]. *)
    Alcotest.(check (option string))
      "assigned keeper dispatches to its runtime.toml assignment, not the global default"
      (Some "gpt")
      (KMC.runtime_route_of_keeper_name "routingtest"))
;;

(* What masc_keeper_up and the assignment tool do: one commit inside the
   transaction of the Keeper. *)
let assign path ~keeper_name ~runtime_id =
  match
    Runtime_config_file.with_keeper_assignment_transaction ~runtime_config_path:path ~keeper_name
      (fun transaction -> Runtime_keeper_assignment.commit_keeper_assignment transaction ~runtime_id)
  with
  | Ok locked -> locked.Runtime_config_file.value
  | Error detail -> Error detail
;;

let test_runtime_assignment_writer_updates_runtime_toml () =
  with_runtime_file (fun path ->
    (match assign path ~keeper_name:"routingtest" ~runtime_id:(Some "main") with
     | Ok (_ : Runtime_config_projection.keeper_assignment_write) -> ()
     | Error msg -> Alcotest.failf "the assignment failed: %s" msg);
    let config =
      match Runtime_toml.parse_file path with
      | Ok config -> config
      | Error _ -> Alcotest.fail "assignment write produced invalid runtime.toml"
    in
    Alcotest.(check (option string))
      "runtime.toml stores the new assignment"
      (Some "main")
      (List.assoc_opt "routingtest" config.keeper_assignments);
    Alcotest.(check (option string))
      "runtime.toml preserves the other keeper's assignment"
      (Some "gpt")
      (List.assoc_opt "budgettest" config.keeper_assignments);
    Alcotest.(check (option string))
      "in-process assignment cache refreshed"
      (Some "main")
      (Runtime.runtime_id_for_keeper "routingtest");
    Alcotest.(check (option string))
      "the Keeper's route follows the updated assignment"
      (Some "main")
      (KMC.runtime_route_of_keeper_name "routingtest"))
;;

(* masc_keeper_up hands back the order that the file has for the Keeper, and a
   space at the end of its name is part of the name. *)
let test_a_keeper_goes_by_the_name_that_the_file_gives_an_order () =
  let night = "night " in
  let order = Printf.sprintf "\n[runtime.orders.%S]\n" night in
  let step = {|steps = [{ service = "openai", model = "gpt" }]|} in
  with_runtime_text (runtime_config ^ order ^ step ^ "\n")
  @@ fun path ->
  let put () =
    match assign path ~keeper_name:"routingtest" ~runtime_id:(Some night) with
    | Ok (Runtime_config_projection.Assignment_committed _) -> "written"
    | Ok (Runtime_config_projection.Assignment_unchanged _) -> "unchanged"
    | Error detail -> Alcotest.failf "the order of the file was refused: %s" detail
  in
  Alcotest.(check string) "the Keeper is put on it" "written" (put ());
  Alcotest.(check string) "and stays there" "unchanged" (put ());
  Alcotest.(check (option string))
    "a turn goes by it"
    (Some night)
    (KMC.runtime_route_of_keeper_name "routingtest")
;;

(* The inventory reports two kind fields per provider: [runtime_kind] is the
   transport as classified, [kind] is the operator-facing bucket. A
   non-loopback HTTP endpoint is "http" / "cloud". The mapping used to reach
   "cloud" through a wildcard over the serialized name, so this pair was the
   wildcard's only live input and nothing asserted it. *)
let test_runtime_inventory_reports_transport_kind () =
  with_runtime_initialized (fun () ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let field runtime_id key =
      providers
      |> List.find (fun p ->
           String.equal runtime_id (p |> J.member "runtime_id" |> J.to_string))
      |> J.member key
      |> J.to_string
    in
    List.iter
      (fun runtime_id ->
         Alcotest.(check string)
           (Printf.sprintf "%s runtime_kind" runtime_id)
           "http"
           (field runtime_id "runtime_kind");
         Alcotest.(check string)
           (Printf.sprintf "%s dashboard kind" runtime_id)
           "cloud"
           (field runtime_id "kind"))
      [ "runpod_mtp.qwen"; "openai.gpt" ])
;;

(* /api/v1/providers is a member read, so a provider row says which kind of
   credential it has and never where it lives: the variable name and the key
   file path are on the admin route only. *)
let test_runtime_inventory_hides_where_credentials_live () =
  let env_key = "MASC_TEST_INVENTORY_HIDDEN_ENV_5E1C" in
  Masc_test_deps.with_process_env env_key (Some "fixture-inventory-key") @@ fun () ->
  with_temp_dir "runtime-inventory-hidden-key" @@ fun key_dir ->
  let key_file = Filename.concat (Unix.realpath key_dir) "inventory-hidden.key" in
  write_file key_file "fixture-file-key";
  Unix.chmod key_file 0o600;
  with_runtime_file (fun path ->
    (match
       Runtime_config_commit.save_config_text ~runtime_config_path:path
         (runtime_config
          ^ Printf.sprintf
              {|

[providers.openai.credentials]
type = "env"
key = %S

[providers.runpod_mtp.credentials]
type = "file"
path = %S
|}
              env_key key_file)
     with
     | Ok _ -> ()
     | Error msg -> Alcotest.failf "credential fixture reload failed: %s" msg);
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let providers = json |> J.member "providers" |> J.to_list in
    let auth_kind runtime_id =
      providers
      |> List.find (fun p ->
           String.equal runtime_id (p |> J.member "runtime_id" |> J.to_string))
      |> J.member "auth_kind"
      |> J.to_string
    in
    Alcotest.(check string) "an env credential is named by kind" "env"
      (auth_kind "openai.gpt");
    Alcotest.(check string) "a file credential is named by kind" "file"
      (auth_kind "runpod_mtp.qwen");
    let text = Yojson.Safe.to_string json in
    Alcotest.(check bool) "the variable name stays off the member read" false
      (string_contains text env_key);
    Alcotest.(check bool) "the key file path stays off the member read" false
      (string_contains text key_file))
;;

(* What a step asks of its model is part of the id of the runtime it calls,
   so the order that asks for a temperature has a runtime of its own. *)
let test_runtime_inventory_surfaces_assignment_status () =
  with_runtime_text
    (runtime_config
     ^ {|
[runtime.orders.warm]
steps = [{ service = "runpod_mtp", model = "qwen", temperature = 0.65 }]
|})
    (fun _path ->
    let json = Server_dashboard_http_runtime_info.runtime_inventory_json () in
    let assignment_status = J.member "assignment_status" json in
    let providers = json |> J.member "providers" |> J.to_list in
    let provider_by_runtime_id runtime_id =
      List.find
        (fun provider ->
           String.equal
             runtime_id
             (provider |> J.member "runtime_id" |> J.to_string))
        providers
    in
    let warm = provider_by_runtime_id (entry_runtime "warm") in
    let gpt = provider_by_runtime_id "openai.gpt" in
    Alcotest.(check string)
      "schema"
      "masc.runtime_assignment_status.v1"
      (assignment_status |> J.member "schema" |> J.to_string);
    Alcotest.(check string)
      "status"
      "degraded"
      (assignment_status |> J.member "status" |> J.to_string);
    Alcotest.(check int)
      "assignment count"
      2
      (assignment_status |> J.member "assignment_count" |> J.to_int);
    Alcotest.(check int)
      "assigned runtime count"
      1
      (assignment_status |> J.member "assigned_runtime_count" |> J.to_int);
    Alcotest.(check int)
      "default assignment count"
      0
      (assignment_status |> J.member "default_assignment_count" |> J.to_int);
    Alcotest.(check bool)
      "operator action required"
      true
      (assignment_status |> J.member "operator_action_required" |> J.to_bool);
    Alcotest.(check bool)
      "single runtime warning"
      true
      (string_contains
         (Yojson.Safe.to_string assignment_status)
         "single_runtime_assignment_pin");
    Alcotest.(check (float 0.0001))
      "model temperature override"
      0.65
      (warm |> J.member "temperature" |> J.to_float);
    Alcotest.(check bool)
      "absent model temperature is null"
      true
      (match gpt |> J.member "temperature" with
       | `Null -> true
       | _ -> false))
;;

let test_codex_runtime_inventory_is_unverified_until_measured () =
  with_codex_runtime_initialized (fun () ->
    let entry =
      Server_dashboard_http_runtime_info.runtime_inventory_json ()
      |> J.member "providers"
      |> J.to_list
      |> List.find (fun entry ->
        String.equal
          "codex.codex"
          (entry |> J.member "runtime_id" |> J.to_string))
    in
    Alcotest.(check string)
      "status"
      "configured_unverified"
      (entry |> J.member "status" |> J.to_string);
    Alcotest.(check bool)
      "not available without runtime evidence"
      false
      (entry |> J.member "available" |> J.to_bool);
    let verification = entry |> J.member "verification" in
    Alcotest.(check bool)
      "not measured"
      false
      (verification |> J.member "measured" |> J.to_bool);
    Alcotest.(check string)
      "reason"
      "no_successful_runtime_observation"
      (verification |> J.member "reason" |> J.to_string))
;;

(* The inventory decides "official client" from the runtime's checkpoint
   owner, so an Agent_core runtime is the other side of the Codex case above:
   configured, available, and with nothing to verify. *)
let test_agent_core_runtime_inventory_is_configured () =
  with_runtime_initialized (fun () ->
    let entry =
      Server_dashboard_http_runtime_info.runtime_inventory_json ()
      |> J.member "providers"
      |> J.to_list
      |> List.find (fun entry ->
        String.equal
          "openai.gpt"
          (entry |> J.member "runtime_id" |> J.to_string))
    in
    Alcotest.(check string)
      "status"
      "configured"
      (entry |> J.member "status" |> J.to_string);
    Alcotest.(check bool)
      "available"
      true
      (entry |> J.member "available" |> J.to_bool);
    Alcotest.(check bool)
      "nothing to verify"
      true
      (match entry |> J.member "verification" with
       | `Null -> true
       | _ -> false))
;;

(* [openai.gpt] is a runtime of this file: the step of [gpt] makes it. *)
let test_a_keeper_is_put_on_an_order_only () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    List.iter
      (fun name ->
         match assign path ~keeper_name:"routingtest" ~runtime_id:(Some name) with
         | Ok (_ : Runtime_config_projection.keeper_assignment_write) ->
           Alcotest.failf "%s was taken for an order" name
         | Error msg ->
           Alcotest.(check string)
             (name ^ " is refused with the orders there are")
             (Printf.sprintf "no order is called %S; the orders are main, gpt, small" name)
             msg)
      [ "missing.runtime"; "openai.gpt" ];
    Alcotest.(check string)
      "runtime.toml unchanged after the refusals"
      before
      (Fs_compat.load_file path);
    Alcotest.(check (option string))
      "in-process assignment cache unchanged"
      (Some "gpt")
      (Runtime.runtime_id_for_keeper "routingtest"))
;;

let test_runtime_assignment_writer_clears_assignment () =
  with_runtime_file (fun path ->
    (match assign path ~keeper_name:"routingtest" ~runtime_id:None with
     | Ok (_ : Runtime_config_projection.keeper_assignment_write) -> ()
     | Error msg -> Alcotest.failf "the assignment was not cleared: %s" msg);
    Alcotest.(check bool)
      "runtime.toml assignment removed"
      false
      (string_contains (Fs_compat.load_file path) "routingtest");
    Alcotest.(check (option string))
      "in-process assignment cache cleared"
      None
      (Runtime.runtime_id_for_keeper "routingtest"))
;;

(* The MCP tool checks the value with the owner-scoped resolver, then writes
   through the same transaction and commit as masc_keeper_up, reading the
   previous entry inside it. *)
module Assign = Keeper_runtime_assign

let assignments_line path keeper =
  Fs_compat.load_file path
  |> String.split_on_char '\n'
  |> List.find_opt (fun line -> String.starts_with ~prefix:(keeper ^ " = ") line)
;;

let outcome_name = function
  | Assign.Committed _ -> "committed"
  | Assign.Unchanged _ -> "unchanged"
  | Assign.Unknown_runtime _ -> "unknown_runtime"
  | Assign.Not_read _ -> "not_read"
  | Assign.Write_failed _ -> "write_failed"
;;

let unexpected label outcome = Alcotest.failf "%s: got %s" label (outcome_name outcome)

let test_assign_tool_moves_one_keeper_and_keeps_the_others () =
  with_runtime_file (fun path ->
    (match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:"main" with
     | Assign.Committed { previous; runtime_id; warnings = _ } ->
       Alcotest.(check (option string)) "previous read in the transaction" (Some "gpt") previous;
       Alcotest.(check string) "order written" "main" runtime_id
     | other -> unexpected "expected the assignment to commit" other);
    Alcotest.(check (option string))
      "the keeper's line moved"
      (Some {|routingtest = "main"|})
      (assignments_line path "routingtest");
    Alcotest.(check (option string))
      "another keeper's line stays"
      (Some {|budgettest = "gpt"|})
      (assignments_line path "budgettest");
    Alcotest.(check (option string))
      "in-process assignment cache follows"
      (Some "main")
      (Runtime.runtime_id_for_keeper "routingtest"))
;;

let test_assign_tool_gives_a_keeper_its_first_entry () =
  with_runtime_file (fun path ->
    match Assign.assign ~runtime_config_path:path ~keeper_name:"newkeeper" ~runtime_id:"gpt" with
    | Assign.Committed { previous; _ } ->
      Alcotest.(check (option string)) "no entry before" None previous;
      Alcotest.(check (option string))
        "entry written"
        (Some {|newkeeper = "gpt"|})
        (assignments_line path "newkeeper")
    | other -> unexpected "expected the first entry to commit" other)
;;

let test_assign_tool_leaves_the_same_runtime_unwritten () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:"gpt" with
     | Assign.Unchanged { runtime_id; warnings = _ } ->
       Alcotest.(check string) "the order it already had" "gpt" runtime_id
     | other -> unexpected "expected no change" other);
    Alcotest.(check string) "runtime.toml untouched" before (Fs_compat.load_file path))
;;

let test_assign_tool_refuses_what_is_no_order_with_the_choices () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    List.iter
      (fun name ->
         match Assign.assign ~runtime_config_path:path ~keeper_name:"routingtest" ~runtime_id:name with
         | Assign.Unknown_runtime { previous; runtime_id; choices } ->
           Alcotest.(check (option string)) "the entry it keeps" (Some "gpt") previous;
           Alcotest.(check string) "the name asked for" name runtime_id;
           Alcotest.(check (list string)) "the orders are the choices" [ "gpt"; "main"; "small" ] choices
         | other -> unexpected "expected unknown_runtime" other)
      [ "missing.runtime"; "openai.gpt" ];
    Alcotest.(check string) "runtime.toml untouched" before (Fs_compat.load_file path))
;;

(* The tool leaves one runtime_config_write row for every answer it gives,
   the refusals too. *)
let test_assign_tool_answers_and_leaves_one_audit_row_per_answer () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Fun.protect ~finally:Fs_compat.clear_fs @@ fun () ->
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore runtime_snapshot) @@ fun () ->
  with_model_catalog_content runtime_route_model_catalog @@ fun () ->
  with_temp_dir "runtime-assign-audit" @@ fun root ->
  Masc_test_deps.with_workspace root @@ fun () ->
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path:root in
  Fs_compat.mkdir_p (Filename.dirname path);
  write_file path runtime_config;
  (match Runtime.init_default ~config_path:path with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "runtime init_default failed: %s" msg);
  let config = Workspace.default_config root in
  let keeper =
    match Keeper_id.Keeper_name.of_string "routingtest" with
    | Ok name -> name
    | Error msg -> Alcotest.failf "keeper name: %s" msg
  in
  let call runtime_id =
    Keeper_runtime_assign.handle
      ~judged_keeper:(Some keeper)
      ~config
      ~agent_name:"operator-mcp"
      (`Assoc [ "name", `String "routingtest"; "runtime_id", `String runtime_id ])
  in
  let answer result =
    let data = Tool_result.data result in
    ( Tool_result.is_success result
    , J.(data |> member "applied" |> to_bool_option)
    , J.(data |> member "previous" |> to_string_option) )
  in
  let committed = answer (call "main") in
  let unchanged = answer (call "main") in
  let unknown = answer (call "missing.runtime") in
  let shape = Alcotest.(triple bool (option bool) (option string)) in
  Alcotest.check shape "commit" (true, Some true, Some "gpt") committed;
  Alcotest.check shape "same again" (true, Some false, Some "main") unchanged;
  Alcotest.check shape "unknown id" (false, None, Some "main") unknown;
  let outcomes =
    Masc_test_deps.Audit_rows.read config
    |> List.filter (fun (entry : Masc_test_deps.Audit_rows.row) ->
      Masc_test_deps.Audit_rows.has_action Audit_log.RuntimeConfigWrite entry
      && String.equal entry.agent_id "operator-mcp")
    |> List.map (fun (entry : Masc_test_deps.Audit_rows.row) ->
      J.(entry.details |> member "outcome" |> to_string))
    |> List.sort String.compare
  in
  Alcotest.(check (list string))
    "one row per answer"
    [ "committed"; "unchanged"; "unknown_runtime" ]
    outcomes
;;

(* #46981 -- [runtime] written as an inline table, the way an operator may
   write it by hand. A closed table takes no header, so its orders and the
   models of its services are written in it as well. *)
let inline_runtime_table =
  "runtime = { default = \"main\", orders = { main = { steps = [{ service = \"runpod_mtp\", \
   model = \"qwen\" }] }, gpt = { steps = [{ service = \"openai\", model = \"gpt\" }] } }, \
   services = { runpod_mtp = { models = { qwen = { max-context = 128000, tools-support = \
   true } } }, openai = { models = { gpt = { max-context = 64000, tools-support = true } } } \
   } }\n"
;;

(* What a strict TOML 1.0 reader makes of the file, which is the reader the
   issue's offline collector was. *)
let check_no_table_is_defined_twice label path =
  match Toml_table_redefinition.violations (read_file path) with
  | Ok [] -> ()
  | Ok (_ :: _ as found) ->
    Alcotest.failf "%s: %s" label
      (String.concat "; " (List.map Toml_table_redefinition.to_string found))
  | Error unreadable ->
    Alcotest.failf "%s: %s" label (Toml_table_redefinition.unreadable_to_string unreadable)
;;

let test_an_assignment_under_an_inline_runtime_table_is_edited_in_place () =
  with_runtime_text
    (inline_runtime_table ^ account_tables)
    (fun path ->
       (match assign path ~keeper_name:"routingtest" ~runtime_id:(Some "gpt") with
        | Ok (Assignment_committed _) -> ()
        | Ok (Assignment_unchanged _) -> Alcotest.fail "the assignment must commit"
        | Error detail -> Alcotest.fail detail);
       Alcotest.(check (option string)) "the running process reads the new assignment"
         (Some "gpt") (Runtime.runtime_id_for_keeper "routingtest");
       check_no_table_is_defined_twice "the file a strict reader gets" path)
;;

(* A removal that lets go of nothing when an endpoint leaves the registry. *)
let no_release (_ : Exec_ssh_endpoint.t) ~remaining:(_ : Exec_ssh_endpoint.t list) = Ok ()

let test_an_assignment_held_in_an_inline_table_can_be_removed () =
  List.iter (fun remove ->
    with_runtime_text
      ("\n[runtime]\ndefault = \"main\"\nassignments = { routingtest = \"gpt\", budgettest = \"gpt\" }\n"
       ^ order_tables ^ account_tables ^ model_tables)
      (fun path ->
         Alcotest.(check (option string)) "the loader reads the inline assignment"
           (Some "gpt") (Runtime.runtime_id_for_keeper "routingtest");
         (match remove path with
          | Ok (Runtime_config_projection.Assignment_committed _) -> ()
          | Ok (Runtime_config_projection.Assignment_unchanged _) -> Alcotest.fail "the removal must commit"
          | Error detail -> Alcotest.fail detail);
         Alcotest.(check (option string)) "the running process drops the route"
           None (Runtime.runtime_id_for_keeper "routingtest");
         Alcotest.(check (option string)) "the neighbour's route is preserved"
           (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest");
         check_no_table_is_defined_twice "the file a strict reader gets" path))
    [ assign ~keeper_name:"routingtest" ~runtime_id:None
    ; (fun path ->
         match Runtime_config_file.with_keeper_assignment_transaction ~runtime_config_path:path
           ~keeper_name:"routingtest"
           (Runtime_keeper_assignment.commit_keeper_removal ~own_endpoint:None ~release_endpoint:no_release) with
         | Error detail -> Error detail
         | Ok receipt ->
           Result.map
             (fun (removal : Runtime_config_projection.keeper_removal) -> removal.assignment_write)
             receipt.value)
    ]
;;

(* The save judges what it adds. A file that already carries the header an
   older build appended keeps accepting edits under that header, and dotted
   keys for [runtime] leave [runtime.assignments] free to be opened. *)
let test_a_save_is_not_refused_for_what_the_file_already_has () =
  let assign path =
    match assign path ~keeper_name:"budgettest" ~runtime_id:(Some "gpt") with
    | Ok (_ : Runtime_config_projection.keeper_assignment_write) -> ()
    | Error detail -> Alcotest.failf "the assignment must be saved: %s" detail
  in
  with_runtime_text
    (inline_runtime_table ^ "\n[runtime.assignments]\nroutingtest = \"gpt\"\n" ^ account_tables)
    (fun path ->
       assign path;
       Alcotest.(check (option string)) "an edit under the header the file already has"
         (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest"));
  with_runtime_text
    ("runtime.default = \"main\"\n" ^ order_tables ^ account_tables ^ model_tables)
    (fun path ->
       assign path;
       Alcotest.(check (option string)) "a sub-table of a table dotted keys define"
         (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest");
       check_no_table_is_defined_twice "the file a strict reader gets" path)
;;

let test_runtime_and_egress_change_share_the_published_revision () =
  with_runtime_file (fun path ->
    let written = match Runtime_config_file.with_keeper_assignment_transaction ~runtime_config_path:path
      ~keeper_name:"routingtest" (fun transaction ->
        Runtime_keeper_assignment.commit_keeper_assignment ~egress_allow:["example.com"] transaction
          ~runtime_id:(Some "main")) with
      | Ok {value=Ok (Runtime_config_projection.Assignment_committed write); _} -> write.revision
      | Ok {value=Ok (Runtime_config_projection.Assignment_unchanged _); _} -> fail "changed settings were reported unchanged"
      | Ok {value=Error error; _} | Error error -> fail error in
    check (option string) "egress write did not undo runtime assignment"
      (Some "main") (Runtime.runtime_id_for_keeper "routingtest");
    let loaded = match Runtime_toml.parse_string (Fs_compat.load_file path) with
      | Ok config -> config | Error _ -> fail "combined write produced invalid runtime configuration" in
    let allow = Option.map Egress_allowlist.allow_strings
      (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"routingtest") in
    check (option (list string)) "runtime and egress both survived" (Some ["example.com"]) allow;
    let observed = match Runtime_keeper_assignment.observe_keeper_assignment ~runtime_config_path:path
      ~keeper_name:"routingtest" () with
      | Ok observation -> observation.value | Error error -> fail error in
    check string "returned revision is the final file revision"
      (Yojson.Safe.to_string (Runtime_config_projection.keeper_assignment_revision_to_yojson written))
      (Yojson.Safe.to_string (Runtime_config_projection.keeper_assignment_revision_to_yojson observed)))
;;

let test_deleted_keeper_loses_assignment_and_egress_together () =
  with_runtime_file (fun path ->
    let source = Fs_compat.load_file path
      |> fun text -> Runtime_config_text.update_egress_allow_text text ~keeper_name:"routingtest" ~allow:["api.github.com"]
      |> Result.get_ok
      |> fun text -> Runtime_config_text.update_egress_allow_text text ~keeper_name:"other" ~allow:["example.com"]
      |> Result.get_ok in
    write_file path source;
    (match Runtime_config_file.with_keeper_assignment_transaction ~runtime_config_path:path
       ~keeper_name:"routingtest"
       (Runtime_keeper_assignment.commit_keeper_removal ~own_endpoint:None ~release_endpoint:no_release) with
     | Ok { value = Ok _; _ } -> ()
     | Ok { value = Error detail; _ } | Error detail -> fail detail);
    check (option string) "deleted Keeper is no longer assigned in the running process"
      None (Runtime.runtime_id_for_keeper "routingtest");
    let loaded = match Runtime_toml.parse_string (Fs_compat.load_file path) with
      | Ok config -> config | Error _ -> fail "cleanup wrote invalid runtime configuration" in
    check bool "deleted Keeper egress override is absent" true
      (Option.is_none (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"routingtest"));
    check bool "other Keeper egress override survives" true
      (Option.is_some (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"other")))
;;

(* A Keeper's removal also takes the SSH endpoint its declaration named, in
   the commit that removes its assignment, when the registry says the account
   is that Keeper's alone. Which endpoint that is, and that no other Keeper's
   declaration names it, is the caller's knowledge; the registry decides the
   rest. An endpoint that stays never fails the removal. *)
let ssh_endpoint_table ?(private_home = true) ?(host = "solo.example") ?(user = "k-routingtest") name =
  Printf.sprintf
    "\n[exec.ssh.endpoints.%s]\nhost = %S\nuser = %S\nport = 22268\nremote_root = \"/masc-work\"\nprivate_home = %b\n"
    name host user private_home
;;

let remove_routingtest ?(release_endpoint = no_release) path ~own_endpoint =
  match Runtime_config_file.with_keeper_assignment_transaction ~runtime_config_path:path
    ~keeper_name:"routingtest"
    (Runtime_keeper_assignment.commit_keeper_removal ~own_endpoint ~release_endpoint) with
  | Ok { value = Ok removal; _ } -> removal
  | Ok { value = Error detail; _ } | Error detail -> fail detail
;;

let declared_ssh_endpoint_names path =
  match Runtime_toml.parse_string (read_file path) with
  | Ok config ->
    config.exec_ssh_endpoints
    |> List.map (fun (endpoint : Exec_ssh_endpoint.t) -> endpoint.name)
    |> List.sort String.compare
  | Error _ -> fail "the removal wrote a runtime configuration that does not parse"
;;

let endpoint_removal : Runtime_config_projection.keeper_endpoint_removal Alcotest.testable =
  Alcotest.testable
    (fun ppf removal ->
       Format.pp_print_string ppf (Runtime_keeper_assignment.keeper_endpoint_removal_to_string removal))
    ( = )
;;

let test_deleted_keeper_private_endpoint_goes_with_its_assignment () =
  with_runtime_text
    (runtime_config
     ^ ssh_endpoint_table "solo-routingtest"
     ^ ssh_endpoint_table ~host:"other.example" ~user:"k-other" "solo-other")
    (fun path ->
       write_file path
         (Runtime_config_text.update_egress_allow_text (read_file path)
            ~keeper_name:"routingtest" ~allow:[ "api.github.com" ]
          |> Result.get_ok);
       let removal = remove_routingtest path ~own_endpoint:(Some "solo-routingtest") in
       check endpoint_removal "the private endpoint goes"
         (Runtime_config_projection.Keeper_endpoint_removed "solo-routingtest") removal.endpoint_removal;
       (match removal.assignment_write with
        | Runtime_config_projection.Assignment_committed _ -> ()
        | Runtime_config_projection.Assignment_unchanged _ -> fail "the removal must commit");
       check (list string) "only the removed Keeper's endpoint left the registry"
         [ "solo-other" ] (declared_ssh_endpoint_names path);
       check (option string) "the assignment went in the same commit"
         None (Runtime.runtime_id_for_keeper "routingtest");
       check (option string) "the neighbour's route is preserved"
         (Some "gpt") (Runtime.runtime_id_for_keeper "budgettest");
       (match Runtime_toml.parse_string (read_file path) with
        | Ok loaded ->
          check bool "the egress override went in the same commit" true
            (Option.is_none
               (Egress_allowlist.for_keeper loaded.egress_allowlists ~keeper_name:"routingtest"))
        | Error _ -> fail "the removal wrote a runtime configuration that does not parse");
       check_no_table_is_defined_twice "the file a strict reader gets" path;
       (* A repeated removal finds nothing left and changes nothing. *)
       let before_repeat = read_file path in
       let repeat = remove_routingtest path ~own_endpoint:(Some "solo-routingtest") in
       check endpoint_removal "a repeat finds the endpoint gone"
         (Runtime_config_projection.Keeper_endpoint_undeclared "solo-routingtest") repeat.endpoint_removal;
       (match repeat.assignment_write with
        | Runtime_config_projection.Assignment_unchanged _ -> ()
        | Runtime_config_projection.Assignment_committed _ -> fail "a repeat must not commit");
       check string "a repeat leaves the file as it is" before_repeat (read_file path))
;;

(* With no runtime.toml there is no registry to declare the endpoint. *)
let test_deleted_keeper_endpoint_without_a_runtime_config () =
  with_temp_dir "runtime-per-keeper-routing-absent" @@ fun dir ->
  let removal =
    remove_routingtest (Filename.concat dir "runtime.toml")
      ~own_endpoint:(Some "solo-routingtest")
  in
  check endpoint_removal "no registry declares it"
    (Runtime_config_projection.Keeper_endpoint_undeclared "solo-routingtest") removal.endpoint_removal
;;

(* The endpoint went though the Keeper had no assignment or egress override
   left to remove: the registry edit alone is a commit. *)
let test_deleted_keeper_private_endpoint_goes_without_an_assignment () =
  with_runtime_text
    (runtime_config ^ ssh_endpoint_table ~user:"k-unassigned" "solo-unassigned")
    (fun path ->
       match Runtime_config_file.with_keeper_assignment_transaction ~runtime_config_path:path
         ~keeper_name:"unassigned"
         (Runtime_keeper_assignment.commit_keeper_removal ~own_endpoint:(Some "solo-unassigned")
            ~release_endpoint:no_release) with
       | Ok { value = Ok removal; _ } ->
         check endpoint_removal "the private endpoint goes"
           (Runtime_config_projection.Keeper_endpoint_removed "solo-unassigned") removal.endpoint_removal;
         (match removal.assignment_write with
          | Runtime_config_projection.Assignment_committed _ -> ()
          | Runtime_config_projection.Assignment_unchanged _ -> fail "the registry edit must commit");
         check (list string) "the registry is empty" [] (declared_ssh_endpoint_names path);
         check (option string) "the neighbour's route is preserved"
           (Some "gpt") (Runtime.runtime_id_for_keeper "routingtest")
       | Ok { value = Error detail; _ } | Error detail -> fail detail)
;;

(* The caller lets go of what only the leaving entry used, and is asked
   before the commit, while the entry is still in the file. A release that
   fails keeps the entry and does not hold the rest of the removal back. *)
let test_deleted_keeper_endpoint_is_released_before_it_leaves () =
  with_runtime_text
    (runtime_config
     ^ ssh_endpoint_table "solo-routingtest"
     ^ ssh_endpoint_table ~host:"other.example" ~user:"k-other" "solo-other")
    (fun path ->
       let kept =
         remove_routingtest path ~own_endpoint:(Some "solo-routingtest")
           ~release_endpoint:(fun _ ~remaining:_ -> Error "the key is still there")
       in
       check endpoint_removal "a release that fails keeps the entry"
         (Runtime_config_projection.Keeper_endpoint_not_released
            { endpoint = "solo-routingtest"; detail = "the key is still there" })
         kept.endpoint_removal;
       check (list string) "the entry is still declared"
         [ "solo-other"; "solo-routingtest" ] (declared_ssh_endpoint_names path);
       check (option string) "and the assignment still goes"
         None (Runtime.runtime_id_for_keeper "routingtest");
       let asked = ref [] in
       let removal =
         remove_routingtest path ~own_endpoint:(Some "solo-routingtest")
           ~release_endpoint:(fun (endpoint : Exec_ssh_endpoint.t) ~remaining ->
             asked :=
               ( endpoint.name
               , List.map (fun (other : Exec_ssh_endpoint.t) -> other.name) remaining
               , declared_ssh_endpoint_names path )
               :: !asked;
             Ok ())
       in
       check endpoint_removal "a removal that can release takes the entry"
         (Runtime_config_projection.Keeper_endpoint_removed "solo-routingtest") removal.endpoint_removal;
       check
         (list (triple string (list string) (list string)))
         "asked once, with the entries that stay, while the entry is still declared"
         [ "solo-routingtest", [ "solo-other" ], [ "solo-other"; "solo-routingtest" ] ]
         !asked;
       check (list string) "then the entry is gone" [ "solo-other" ]
         (declared_ssh_endpoint_names path))
;;

let test_deleted_keeper_endpoint_stays_unless_the_registry_says_it_was_its_alone () =
  let kept reason = Runtime_config_projection.Keeper_endpoint_kept { endpoint = "solo-routingtest"; reason } in
  List.iter
    (fun (label, tables, own_endpoint, expected, names) ->
       with_runtime_text (runtime_config ^ String.concat "" tables) (fun path ->
         let released = ref 0 in
         let release_endpoint endpoint ~remaining =
           incr released;
           no_release endpoint ~remaining
         in
         let removal = remove_routingtest ~release_endpoint path ~own_endpoint in
         check endpoint_removal label expected removal.endpoint_removal;
         check int (label ^ ": nothing is released for an entry that stays") 0 !released;
         check (list string) (label ^ ": the registry is as it was")
           names (declared_ssh_endpoint_names path);
         check (option string) (label ^ ": the assignment still goes")
           None (Runtime.runtime_id_for_keeper "routingtest")))
    [ ( "a shared account"
      , [ ssh_endpoint_table ~private_home:false "solo-routingtest" ]
      , Some "solo-routingtest"
      , kept Runtime_config_text.Endpoint_account_shared
      , [ "solo-routingtest" ] )
    ; ( "a second name for the account"
      , [ ssh_endpoint_table "solo-routingtest"
        ; ssh_endpoint_table ~private_home:false ~host:"SOLO.EXAMPLE" "solo-alias"
        ]
      , Some "solo-routingtest"
      , kept (Runtime_config_text.Endpoint_account_named_again "solo-alias")
      , [ "solo-alias"; "solo-routingtest" ] )
    ; ( "a name the registry does not declare"
      , [ ssh_endpoint_table ~user:"k-other" "solo-other" ]
      , Some "solo-routingtest"
      , Runtime_config_projection.Keeper_endpoint_undeclared "solo-routingtest"
      , [ "solo-other" ] )
    ; ( "an endpoint written inline in its parent"
      , [ "\n[exec.ssh.endpoints]\nsolo-routingtest = { host = \"solo.example\", user = \"k-routingtest\", port = 22268, remote_root = \"/masc-work\", private_home = true }\n"
        ]
      , Some "solo-routingtest"
      , kept Runtime_config_text.Endpoint_without_table_header
      , [ "solo-routingtest" ] )
    ; ( "no endpoint named"
      , [ ssh_endpoint_table "solo-routingtest" ]
      , None
      , Runtime_config_projection.Keeper_endpoint_not_named
      , [ "solo-routingtest" ] )
    ]
;;

let test_missing_runtime_config_is_typed_without_fabricated_revision () =
  with_temp_dir "runtime-assignment-missing" @@ fun dir ->
  let path = Filename.concat dir "runtime.toml" in
  match
    Runtime_keeper_assignment.observe_keeper_assignment ~runtime_config_path:path
      ~keeper_name:"routingtest" ()
  with
  | Error detail -> Alcotest.failf "missing observation failed: %s" detail
  | Ok receipt ->
    (match receipt.Runtime_config_file.value with
     | Runtime_config_projection.Runtime_config_missing ->
       Alcotest.(check bool) "runtime.toml remains absent" false (Sys.file_exists path)
     | Runtime_config_projection.Runtime_config_present _ ->
       Alcotest.fail "missing runtime config received a fabricated source revision")
;;

let test_runtime_config_text_loads_runtime_toml () =
  with_runtime_file (fun path ->
    match Runtime_config_file.load_config_observation ~runtime_config_path:path () with
    | Error msg -> Alcotest.failf "load_config_observation failed: %s" msg
    | Ok observation ->
      Alcotest.(check string) "loaded path" path observation.path;
      Alcotest.(check string)
        "loaded source text"
        runtime_config
        observation.source_text)
;;

let test_runtime_config_text_save_reloads_runtime_cache () =
  with_runtime_file (fun path ->
    let receipt =
      match
        Runtime_config_commit.save_config_text
          ~runtime_config_path:path
          runtime_config_openai_default
      with
      | Ok receipt -> receipt
      | Error msg -> Alcotest.failf "save_config_text failed: %s" msg
    in
    Alcotest.(check string) "receipt path" path receipt.observation.path;
    Alcotest.(check string)
      "receipt exact source"
      runtime_config_openai_default
      receipt.observation.source_text;
    (match receipt.durability with
     | Runtime_config_projection.Durable -> ()
     | Durability_unconfirmed _ ->
       Alcotest.fail "ordinary save unexpectedly reported uncertain durability");
    let loaded_observation =
      match Runtime_config_file.load_config_observation ~runtime_config_path:path () with
      | Ok observation -> observation
      | Error msg -> Alcotest.failf "load_config_observation failed: %s" msg
    in
    Alcotest.(check string)
      "receipt revision equals reloaded revision"
      (Runtime_config_projection.config_source_revision_to_string receipt.observation.source_revision)
      (Runtime_config_projection.config_source_revision_to_string loaded_observation.source_revision);
    Alcotest.(check string)
      "runtime.toml raw source saved exactly"
      runtime_config_openai_default
      (Fs_compat.load_file path);
    Alcotest.(check string)
      "runtime cache reloaded"
      "openai.gpt"
      (Runtime.get_default_runtime_id ()))
;;

let test_runtime_config_text_save_rejects_invalid_without_write () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    (match
       Runtime_config_commit.save_config_text
         ~runtime_config_path:path
         "[runtime]\ndefault = \"missing.runtime\"\n"
     with
     | Ok _receipt -> Alcotest.fail "expected invalid raw runtime.toml to fail"
     | Error msg ->
       Alcotest.(check bool)
         "error mentions unresolved default"
         true
         (string_contains msg "missing.runtime"));
    Alcotest.(check string)
      "runtime.toml unchanged after raw validation failure"
      before
      (Fs_compat.load_file path);
    Alcotest.(check string)
      "runtime cache unchanged"
      "runpod_mtp.qwen"
      (Runtime.get_default_runtime_id ()))
;;

(* A save must not put a broken [fusion] on disk: a bad table refuses every
   Fusion run until the file is fixed by hand. The same text with a valid
   quorum saves, so the rejection is the fusion check and not something else in
   the fixture. *)
let fusion_section ~min_answered =
  Printf.sprintf
    {|
[fusion]
enabled = true

[fusion.presets.pair]
panel = ["gpt", "main"]
judge = "gpt"
panel_system_prompt = "Answer."
judge_system_prompt = "Judge."
min_answered = %d
|}
    min_answered
;;

let test_runtime_config_text_save_rejects_invalid_fusion_without_write () =
  with_runtime_file (fun path ->
    let before = Fs_compat.load_file path in
    let broken = runtime_config_openai_default ^ fusion_section ~min_answered:3 in
    (match Runtime_config_commit.validate_config_text ~runtime_config_path:path broken with
     | Ok () -> Alcotest.fail "preview must refuse a quorum above the panel seat count"
     | Error msg ->
       Alcotest.(check bool) "preview names min_answered" true
         (string_contains msg "min_answered"));
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path broken with
     | Ok _receipt -> Alcotest.fail "save must refuse a quorum above the panel seat count"
     | Error msg ->
       Alcotest.(check bool) "save names the preset" true (string_contains msg "pair"));
    Alcotest.(check string)
      "runtime.toml unchanged after fusion validation failure"
      before
      (Fs_compat.load_file path);
    match
      Runtime_config_commit.save_config_text
        ~runtime_config_path:path
        (runtime_config_openai_default ^ fusion_section ~min_answered:2)
    with
    | Ok _receipt -> ()
    | Error msg -> Alcotest.failf "a valid fusion section must save: %s" msg)
;;

(* A broken [fusion] can already be on disk: boot tolerates it and a hand edit
   can write it. A save that leaves [fusion] as the file has it is not judged on
   it, so an unrelated write such as a keeper purge still goes through. A save
   that changes the table is judged, even from broken to still broken. *)
let test_runtime_config_text_save_judges_fusion_only_when_changed () =
  with_runtime_file (fun path ->
    let broken = fusion_section ~min_answered:3 in
    write_file path (runtime_config ^ broken);
    (match Runtime.init_default ~config_path:path with
     | Ok () -> ()
     | Error msg -> Alcotest.failf "boot must not refuse a broken [fusion]: %s" msg);
    (match Runtime_config_commit.save_config_text ~runtime_config_path:path (runtime_config_openai_default ^ broken) with
     | Ok _receipt -> ()
     | Error msg -> Alcotest.failf "a save that keeps [fusion] as it is must pass: %s" msg);
    Alcotest.(check string) "the unrelated change is on disk" "openai.gpt"
      (Runtime.get_default_runtime_id ());
    let still_broken = runtime_config_openai_default ^ fusion_section ~min_answered:4 in
    (match Runtime_config_commit.validate_config_text ~runtime_config_path:path still_broken with
     | Ok () -> Alcotest.fail "preview must judge a [fusion] the save changes"
     | Error msg ->
       Alcotest.(check bool) "preview names min_answered" true (string_contains msg "min_answered"));
    match Runtime_config_commit.save_config_text ~runtime_config_path:path still_broken with
    | Ok _receipt -> Alcotest.fail "a save that changes [fusion] must leave it loadable"
    | Error msg ->
      Alcotest.(check bool) "save names min_answered" true (string_contains msg "min_answered"))
;;

let test_undeclared_keeper_falls_to_default () =
  with_empty_workspace (fun () ->
    with_runtime_initialized (fun () ->
      (* no keepers/nobody.toml → runtime_id = None → [runtime].default *)
      Alcotest.(check (option string))
        "undeclared keeper dispatches to [runtime].default"
        (Some (Runtime.get_default_route ()))
        (KMC.runtime_route_of_keeper_name "nobody")))
;;

let suites =
  [ ( "runtime-assignment routing"
    , [ Alcotest.test_case
            "[runtime.assignments] drives the Keeper's route"
            `Quick
            test_assignment_drives_the_route
      ; Alcotest.test_case
            "unassigned keeper falls to [runtime].default"
            `Quick
            test_undeclared_keeper_falls_to_default
      ; Alcotest.test_case
            "dashboard runtime assignment writes runtime.toml and refreshes cache"
            `Quick
            test_runtime_assignment_writer_updates_runtime_toml
      ; Alcotest.test_case
            "a Keeper goes by the name that the file gives an order"
            `Quick
            test_a_keeper_goes_by_the_name_that_the_file_gives_an_order
      ; Alcotest.test_case
            "dashboard runtime inventory exposes assignment status"
            `Quick
            test_runtime_inventory_surfaces_assignment_status
      ; Alcotest.test_case
            "dashboard Codex runtime stays unavailable until measured"
            `Quick
            test_codex_runtime_inventory_is_unverified_until_measured
      ; Alcotest.test_case
            "dashboard agent_core runtime is configured and available"
            `Quick
            test_agent_core_runtime_inventory_is_configured
      ; Alcotest.test_case
            "dashboard runtime inventory reports transport kind"
            `Quick
            test_runtime_inventory_reports_transport_kind
      ; Alcotest.test_case
            "dashboard runtime inventory hides where credentials live"
            `Quick
            test_runtime_inventory_hides_where_credentials_live
      ; Alcotest.test_case
            "a Keeper is put on an order only"
            `Quick
            test_a_keeper_is_put_on_an_order_only
      ; Alcotest.test_case
            "dashboard runtime assignment clear validates and refreshes cache"
            `Quick
            test_runtime_assignment_writer_clears_assignment
      ; test_case "the assign tool moves one keeper and keeps the others" `Quick
            test_assign_tool_moves_one_keeper_and_keeps_the_others
      ; test_case "the assign tool gives a keeper its first entry" `Quick
            test_assign_tool_gives_a_keeper_its_first_entry
      ; test_case "the assign tool leaves the same runtime unwritten" `Quick
            test_assign_tool_leaves_the_same_runtime_unwritten
      ; test_case "the assign tool refuses what is no order with the choices" `Quick
            test_assign_tool_refuses_what_is_no_order_with_the_choices
      ; test_case "the assign tool answers and leaves one audit row per answer" `Quick
            test_assign_tool_answers_and_leaves_one_audit_row_per_answer
      ; test_case "runtime and egress publish one final revision" `Quick
            test_runtime_and_egress_change_share_the_published_revision
      ; test_case "an assignment under an inline runtime table is edited in place"
            `Quick test_an_assignment_under_an_inline_runtime_table_is_edited_in_place
      ; test_case "an assignment held in an inline table can be removed" `Quick
            test_an_assignment_held_in_an_inline_table_can_be_removed
      ; test_case "a save is not refused for what the file already has" `Quick
            test_a_save_is_not_refused_for_what_the_file_already_has
      ; test_case "deleted Keeper loses assignment and egress together" `Quick
            test_deleted_keeper_loses_assignment_and_egress_together
      ; test_case "deleted Keeper's private endpoint goes with its assignment" `Quick
            test_deleted_keeper_private_endpoint_goes_with_its_assignment
      ; test_case "deleted Keeper's private endpoint goes without an assignment" `Quick
            test_deleted_keeper_private_endpoint_goes_without_an_assignment
      ; test_case "deleted Keeper's endpoint without a runtime config" `Quick
            test_deleted_keeper_endpoint_without_a_runtime_config
      ; test_case "deleted Keeper's endpoint is released before it leaves" `Quick
            test_deleted_keeper_endpoint_is_released_before_it_leaves
      ; test_case "deleted Keeper's endpoint stays unless it was its alone" `Quick
            test_deleted_keeper_endpoint_stays_unless_the_registry_says_it_was_its_alone
      ; Alcotest.test_case
            "missing runtime config has a typed revision state"
            `Quick
            test_missing_runtime_config_is_typed_without_fabricated_revision
      ; Alcotest.test_case
            "dashboard raw runtime.toml load returns full source"
            `Quick
            test_runtime_config_text_loads_runtime_toml
      ; Alcotest.test_case
            "dashboard raw runtime.toml save validates and reloads cache"
            `Quick
            test_runtime_config_text_save_reloads_runtime_cache
      ; Alcotest.test_case
            "dashboard raw runtime.toml save rejects invalid source before write"
            `Quick
            test_runtime_config_text_save_rejects_invalid_without_write
      ; Alcotest.test_case
            "runtime.toml save rejects an invalid [fusion] before write"
            `Quick
            test_runtime_config_text_save_rejects_invalid_fusion_without_write
      ; Alcotest.test_case
            "runtime config save judges fusion only when changed"
            `Quick
            test_runtime_config_text_save_judges_fusion_only_when_changed
      ; Alcotest.test_case
            "messages-http provider loads and keeper assignment resolves"
            `Quick
            test_messages_http_runtime_loads_and_assignment_resolves
      ] )
  ]
