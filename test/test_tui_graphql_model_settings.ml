(** What the Models screen of the TUI reads, against the live server.

    Runs the query generated from
    [lib/masc_tui/protocol/model_settings_graphql/model_settings_graphql.atd]
    against [Masc.Graphql_api.handle_query] and reads the answer as the screen
    does. A field the server does not have and a name that only one side
    changes fail here and not on the screen. *)

open Alcotest
module Edit = Runtime_models_edit
module Query = Masc_tui_protocol.Model_settings_graphql_query
module Schema = Runtime_schema
module Screen = Masc_tui_protocol.Wire_models
module Sent = Masc_tui_protocol.Wire_models_write
module Wire = Runtime_models_wire

(* {1 A server} *)

(* Two logins of one client that take turns, a third that only one step calls,
   and a server of one's own that is sent a value. *)
let file =
  {|[runtime]
default = "main"
spare = "backup"
max-context = 300000

[providers.first]
display-name = "First login"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/first"

[providers.second]
display-name = "Second login"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/second"
max-concurrent = 2

[providers.apart]
display-name = "Kept apart"
protocol = "claude-code"
command = "/usr/bin/true"
account-home = "/nowhere/apart"

[providers.own]
display-name = "Own server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[runtime.services.claude-code]
accounts = ["first", "second"]
start = "by_keeper"

[runtime.services.own.models."big/model:1"]
max-context = 524288
tools-support = true

[runtime.orders.main]
steps = [
  { service = "claude-code", model = "claude-opus-5-6", effort = "high" },
  { service = "claude-code", model = "claude-opus-5-6", effort = "low", accounts = ["apart"] },
]

[runtime.orders.backup]
max-context = 200000
steps = [
  { service = "own", model = "big/model:1", temperature = 0.5 },
]

[runtime.assignments]
keeper-a = "backup"
keeper-b = "main"
|}

let with_server use =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "tui-model-settings" "" in
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore saved;
      Fs_compat.remove_tree base_path;
      Fs_compat.clear_fs ())
    (fun () ->
      Masc_test_deps.with_workspace base_path
      @@ fun () ->
      let config = Workspace_utils.default_config base_path in
      let (_ : string) = Masc.Workspace.init config ~agent_name:None in
      let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun out -> output_string out file);
      match Runtime.init_default_degraded_report ~config_path:path with
      | Ok Runtime.Initialized -> use config
      | Ok (Runtime.Initialized_degraded _) ->
          fail "the server left out a model of the settings"
      | Error error ->
          failf "the server did not come up: %s" (Runtime.strict_init_error_to_string error))

let settings config : Screen.t =
  let answer =
    Masc.Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Query.compact_query ()
  in
  match Masc_tui_protocol.Wire_models_read.decode (Yojson.Safe.from_string answer.body) with
  | Ok settings -> settings
  | Error reason -> failf "the screen cannot read the answer: %s\n%s" reason answer.body

(* {1 The settings} *)

let login_of id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> Runtime_instance.quota_scope_of_runtime runtime
  | None -> failf "%s is not loaded" id

let test_the_answer_is_read () =
  with_server
  @@ fun config ->
  let scope = login_of "first.claude-opus-5-6-high" in
  Runtime_credential_refusal.note_refused ~scope ~at:(Unix.gettimeofday ())
    Runtime_credential_refusal.Credential_rejected;
  Fun.protect ~finally:(fun () -> Runtime_credential_refusal.note_answered ~scope)
  @@ fun () ->
  let settings = settings config in
  check (list (option string)) "the default order and the spare one"
    [ Some "main"; Some "backup" ]
    [ settings.default_order; settings.spare_order ];
  let service name =
    List.find (fun (s : Screen.service) -> String.equal s.name name) settings.services
  in
  let client = service "claude-code" and own = service "own" in
  check bool "a client whose accounts take turns" true
    (client.kind = Client && client.start = By_keeper);
  check bool "a server of one's own" true
    (own.kind = Api && own.start = First
     && List.map (fun (a : Screen.account) -> a.billing) own.accounts = [ Local ]);
  check
    (list (pair string (option int)))
    "the accounts of the client in their order, and the one on no list after them"
    [ ("first", Some 0); ("second", Some 1); ("apart", None) ]
    (List.map (fun (a : Screen.account) -> (a.name, a.place)) client.accounts);
  check bool "the login that was refused waits for a person" true
    (match (List.hd client.accounts).standing with
     | Some { state = Blocked_account; cause = Some Cause_credential; _ } -> true
     | Some _ | None -> false);
  let keeper =
    List.find (fun (k : Screen.keeper) -> String.equal k.name "keeper-b") settings.keepers
  in
  check (option string) "so the other one answers a Keeper of that order" (Some "second")
    (Option.map (fun (p : Screen.keeper_position) -> p.account) keeper.next);
  check (list string) "and then the one that only a step names" [ "apart" ]
    (List.filter_map
       (fun (p : Screen.keeper_position) ->
         if String.equal p.order "main" then Some p.account else None)
       keeper.next_after)

(* What the server makes of the changes the screen sends. *)
let received changes =
  let body = Sent.body ~expected_revision:"r1" (Sent.Edit changes) in
  match Wire.changes_of_yojson (Yojson.Safe.Util.member "changes" body) with
  | Ok changes -> changes
  | Error reason ->
      failf "the server cannot read %s: %s" (Yojson.Safe.to_string body) reason

let orders = testable Schema.pp_orders Schema.equal_orders

(* The screen sends a whole order back to change one step of it. *)
let test_an_order_is_sent_back_whole () =
  with_server
  @@ fun config ->
  let settings = settings config in
  let as_read (order : Screen.order) : Sent.change =
    Set_order
      {
        order = order.name;
        steps = List.map (fun (step : Screen.step) -> step.spec) order.steps;
        max_context = order.context_limit;
      }
  in
  let before =
    match Runtime_toml.parse_string file with
    | Ok before -> before
    | Error _ -> fail "the file does not load"
  in
  match Edit.plan ~content:file before (received (List.map as_read settings.orders)) with
  | Ok after -> check orders "each step says all it said" before.orders after.config.orders
  | Error refusals ->
      failf "refused: %s" (String.concat "\n" (List.map Wire.refusal_text refusals))

let () =
  let case name test = test_case name `Quick test in
  run "Tui_graphql_model_settings"
    [
      ( "the settings",
        [
          case "are read" test_the_answer_is_read;
          case "are sent back whole" test_an_order_is_sent_back_whole;
        ] );
    ]
