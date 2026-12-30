(* The turns of a person's Keeper in the localhost preview (plan D2-8), the
   conversation they make (plan S1b-3), and its deletion (plan S1b-3c). The
   zone is on real files, made by the real bootstrap, and its records are made
   by the real writers. The runtime is the provider of a runtime.toml with a
   login receipt of each account. The Claude Code CLI is a script that answers
   the stream-json protocol, the Codex CLI is a script that answers the
   app-server protocol, and each writes down what it was started with.
   Codex has no turn without native tools, so the preview refuses a Codex
   turn before Codex starts one (plan D3c).
   A turn of Claude Code is recorded under the namespace of the person, and
   the next turn of the Keeper resumes the session of the last answer.
   The access is published once per process, so the executable has one case
   and it runs in order. *)

open Masc
open Authz_types
module Access = Runtime_account_access
module Layout = Runtime_account_home_layout
module Login = Server_setup_account_login
module Receipt = Runtime_setup_login_receipt
module B = Authz_bootstrap
module E = Authz_invite_event
module Z = Authz_zone
module R = Login_routes
module Conversation = Server_keeper_conversation

let get = function
  | Ok value -> value
  | Error _ -> Alcotest.fail "a fixture value was refused"
;;

let get_text = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "a fixture step failed: %s" detail
;;

let start_ms = 1_700_000_000_000
let workspace = get (Workspace_id.of_string "workspace-1")

let commit zone ~author ~kind body =
  match Z.commit zone { Z.author; kind; body } with
  | Ok (_ : Z.committed) -> ()
  | Error error -> Alcotest.failf "a record was refused: %s" (Z.error_detail error)
;;

(* The CLI of the template. It answers [auth status] as a signed-in
   subscription, or as an API key when its environment holds one, and a turn
   with "echo: " and the message. It writes the home it was started on, its
   directory, its arguments and the message to [<script>.turn.json], and with
   them the names of its environment and the BLAKE2b-256 of the API key it
   was given, or null. While [<script>.hold] is there it writes
   [<script>.started] after the message and waits. While [<script>.fail] is
   there it ends after the message with no answer, and while [<script>.lost]
   is there it ends so when it was started to resume a session. While
   [<script>.refused] is there it ends the turn as the provider's refusal
   with the HTTP status the file holds. The session
   is the one it was started with, new or resumed. It prints the version
   [<script>.version] holds, or 2.1.322. A purge appends the home and the
   arguments to [<script>.purge.jsonl] and exits 0, or 1 while
   [<script>.purge-fail] is there. *)
let fake_claude = {|#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import sys
import time

args = sys.argv[1:]
script = sys.argv[0]
api_key = os.environ.get("ANTHROPIC_API_KEY")
if "auth" in args and "status" in args:
    if api_key is None:
        print(json.dumps({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "max"}))
    else:
        print(json.dumps({"loggedIn": True, "authMethod": "api_key", "apiProvider": "firstParty"}))
    sys.exit(0)
if args == ["--version"]:
    version = Path(script + ".version")
    print(version.read_text().strip() if version.exists() else "2.1.322 (Claude Code)")
    sys.exit(0)
if "purge" in args:
    with open(script + ".purge.jsonl", "a") as log:
        log.write(json.dumps({"home": os.environ.get("CLAUDE_CONFIG_DIR"), "args": args}) + "\n")
    sys.exit(1 if Path(script + ".purge-fail").exists() else 0)

def read():
    return json.loads(sys.stdin.readline())

def emit(frame):
    print(json.dumps(frame), flush=True)

model = args[args.index("--model") + 1]
session = next(arg.split("=", 1)[1] for arg in args if arg.startswith(("--session-id=", "--resume=")))
request = read()
emit({"type": "control_response", "response": {"subtype": "success",
    "request_id": request["request_id"], "response": {}}})
user = read()
assert user["type"] == "user"
content = user["message"]["content"]
prompt = content if isinstance(content, str) else "".join(block.get("text", "") for block in content)
path = Path(args[args.index("--append-system-prompt-file") + 1]) if "--append-system-prompt-file" in args else None
Path(script + ".turn.json").write_text(json.dumps({"home": os.environ.get("CLAUDE_CONFIG_DIR"),
    "cwd": os.getcwd(), "args": args, "prompt": prompt, "environment": sorted(os.environ),
    "instructions": path.read_text(encoding="utf-8") if path else None,
    "api_key": None if api_key is None else hashlib.blake2b(api_key.encode(), digest_size=32).hexdigest()}))
if Path(script + ".fail").exists():
    sys.exit(1)
if Path(script + ".lost").exists() and any(arg.startswith("--resume=") for arg in args):
    sys.exit(1)
hold = Path(script + ".hold")
if hold.exists():
    Path(script + ".started").write_text("started")
    while hold.exists():
        time.sleep(0.02)
emit({"type": "system", "subtype": "init", "session_id": session})
refused = Path(script + ".refused")
if refused.exists():
    emit({"type": "result", "subtype": "success", "is_error": True, "session_id": session,
        "uuid": "turn-result", "result": "the provider refused the request",
        "api_error_status": int(refused.read_text())})
    for line in sys.stdin:
        pass
    sys.exit(0)
text = "echo: " + prompt
emit({"type": "assistant", "parent_tool_use_id": None, "session_id": session, "uuid": "turn-assistant",
    "message": {"role": "assistant", "model": model, "content": [{"type": "text", "text": text}]}})
emit({"type": "result", "subtype": "success", "is_error": False, "session_id": session,
    "uuid": "turn-result", "result": text, "api_error_status": None})
for line in sys.stdin:
    pass
|}

(* The Codex CLI of the template. It answers the app-server protocol as a
   signed-in subscription, and a turn with "echo: " and the message. It writes
   the home it was started on, its arguments, the parameters of
   [thread/start] and the message to [<script>.turn.json]. *)
let fake_codex = {|#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys

args = sys.argv[1:]
script = sys.argv[0]

def emit(frame):
    print(json.dumps(frame), flush=True)

thread = None
for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        emit({"id": request["id"], "result": {"userAgent": "fixture/0.1"}})
    elif method == "account/read":
        emit({"id": request["id"], "result": {"account": {"type": "chatgpt", "planType": "fixture-plan"},
            "requiresOpenaiAuth": True}})
    elif method == "thread/start":
        thread = request["params"]
        Path(script + ".thread").touch()
        emit({"id": request["id"], "result": {"thread": {"id": "thread-1"}, "model": thread["model"]}})
    elif method == "turn/start":
        prompt = "".join(item.get("text", "") for item in request["params"]["input"])
        Path(script + ".turn.json").write_text(json.dumps({"home": os.environ.get("CODEX_HOME"),
            "args": args, "thread": thread, "prompt": prompt}))
        emit({"id": request["id"], "result": {"turn": {"id": "turn-1"}}})
        message = {"type": "agentMessage", "id": "message-1", "text": "echo: " + prompt, "phase": "final_answer"}
        emit({"method": "item/completed", "params": {"threadId": "thread-1", "turnId": "turn-1",
            "completedAtMs": 1, "item": message}})
        emit({"method": "turn/completed", "params": {"threadId": "thread-1",
            "turn": {"id": "turn-1", "items": [message], "status": "completed"}}})
|}

let runtime_toml ~claude ~codex =
  Printf.sprintf
    {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[runtime.orders.codex]
steps = [{ service = "codex", model = "gpt-5.5" }]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = %S

[providers.codex]
display-name = "Codex"
protocol = "codex-app-server"
command = %S

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000

[runtime.services.codex.models."gpt-5.5"]
max-context = 400000
|}
    claude
    codex
;;

(* A provider of each kind, for what a person is offered (plan L2a), with
   tables of models the catalog does not know. The commands name no file, so a
   check that reaches a client fails at once instead of starting the one on
   PATH. *)
let offered_toml =
  {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[providers.claude_code]
display-name = "Claude Code"
protocol = "claude-code"
command = "./nonexistent/claude"

[providers.local]
display-name = "Local server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.codex]
display-name = "Codex"
protocol = "codex-app-server"
command = "/nonexistent/codex"

[providers.house]
display-name = "House server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.house.credentials]
type = "env"
key = "MASC_TEST_UNUSED_HOUSE_KEY"

[providers.bare]
display-name = "Bare server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[providers.bare.credentials]
type = "env"
key = "MASC_TEST_UNUSED_BARE_KEY"

[runtime.services.claude-code.models.claude-house]
max-context = 200000

[runtime.services.claude-code.models.claude-unsized]

[runtime.services.house.models.house-tools]
max-context = 32000
tools-support = true

[runtime.services.house.models.house-toolless]
max-context = 32000
tools-support = false

[runtime.services.house.models.house-unsized]
tools-support = true
|}
;;

(* What the list says of each provider: its id, and the refusal when its models
   are not called here. *)
let calls_listed ~base_path =
  Person_integrations_view.load ~base_path
  |> Result.map
       (List.map (fun (row : Person_integrations_view.integration) ->
          ( row.integration_id
          , match row.calls with
            | Person_integrations_view.Allowed -> None
            | Person_integrations_view.Refused refusal -> Some refusal )))
;;

let calls_listing =
  let refusal =
    Alcotest.testable
      (fun out (_ : Person_integrations_view.refusal) -> Format.pp_print_string out "refused")
      ( = )
  in
  Alcotest.(result (list (pair string (option refusal))) string)
;;

type someone =
  { person : Login.person
  ; account_id : string
  }

(* The Claude Code home of the account, as the layout spells it. *)
let home_of ~base_path (who : someone) =
  get_text
    (Layout.home
       ~runtime_root:(Layout.person_runtime_root ~base_path ~namespace:who.person.namespace)
       Layout.Claude_home
       ~account_id:who.account_id)
;;

(* The home a login of the person makes for a new account: the runtime root
   under their namespace, as the connect route makes it, and the home under it
   from the spelling of the layout ({!Runtime_setup_login_client.prepare}). *)
let login_home ~account_request ~base_path ~namespace ~account_id ~client =
  let runtime_root = Layout.person_runtime_root ~base_path ~namespace in
  let private_dir path = try Unix.mkdir path 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> () in
  private_dir (Filename.dirname runtime_root);
  private_dir runtime_root;
  match
    Runtime_setup_login_client.prepare ~account_request
      ~browser:Runtime_setup_login_client.host_browser
      ~runtime_root ~account_id ~client ~account:Runtime_setup_login_client.New_home
  with
  | Ok (_ : Runtime_setup_login_client.t) -> ()
  | Error detail -> Alcotest.failf "the login home was not made: %s" detail
;;

(* One person joins through an invitation. *)
let admit zone ~name ~hex =
  let user_id = get (User_id.of_string (String.make 32 hex)) in
  let invite_id = get (Invite_id.of_string ("invite-" ^ name)) in
  let namespace = get (Account_home_namespace.of_string ("ns-" ^ name)) in
  commit
    zone
    ~author:Authz_records.Author.Local_operator
    ~kind:Authz_record.Kind.Invite
    (get
       (E.to_body
          (E.Issued
             { invite_id
             ; token_digest = E.Token_digest.of_token ("token-" ^ name)
             ; expires_at_ms = start_ms + 3_600_000
             ; role = E.Admin
             })));
  commit
    zone
    ~author:(Authz_records.Author.Authenticated (Principal.Human user_id))
    ~kind:Authz_record.Kind.Admission
    (get
       (Authz_admission_event.to_body
          { Authz_admission_event.user_id
          ; identity = get (Authz_external_identity.google ~sub:name)
          ; through = Authz_admission_event.Invite invite_id
          ; membership = { workspace_id = workspace; account_home_namespace = namespace }
          }));
  user_id, namespace
;;

(* The Runtime that asks the account of the person for [model], at [effort] when
   the person chose one. *)
let runtime_on ?effort zone ~name ~user_id ~account ~model =
  let runtime_id = get (Runtime_id.of_string (Provider_account_id.to_string account ^ "." ^ model)) in
  (match
     Authz_runtime.make
       zone
       ~user_id
       ~provider_account_id:account
       ~runtime_id
       ~asked:{ Authz_runtime_event.model; effort; thinking = None }
       ~self_effects:Effect.(Set.of_list [ Read_state; Invoke_model; Use_tool ])
       ~draw:(fun () -> "grant-" ^ name)
   with
   | Ok (_ : Grant_id.t) -> ()
   | Error error -> Alcotest.fail (Authz_write.error_detail error));
  runtime_id
;;

(* One person joins through an invitation and links one account of
   [integration], whose login receipt names that integration, and makes the
   Runtime of [model] on it. The id of the account is the id of its login,
   which has the shape of a generated token. *)
let join ?effort zone ~base_path ~name ~hex ~integration ~client ~model =
  let user_id, namespace = admit zone ~name ~hex in
  let account = get (Provider_account_id.of_string (String.make 64 hex)) in
  login_home
    ~account_request:
      (Runtime_account_access.Own_account { user_id; provider_account_id = account })
    ~base_path ~namespace ~account_id:(Provider_account_id.to_string account) ~client;
  (match
     Authz_provider_account.link
       zone
       ~user_id
       ~provider_account_id:account
       ~integration_id:(get (Integration_id.of_string integration))
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
  (match
     Receipt.save
       ~workspace:base_path
       ~actor:(Runtime_setup_login_session.Person (User_id.to_string user_id))
       { Receipt.login_id = Provider_account_id.to_string account
       ; integration_id = integration
       ; account = Receipt.Linked
       ; status = Receipt.Complete Runtime_setup_login_client.Authenticated
       }
   with
   | Ok () -> ()
   | Error (Receipt.Not_found | Receipt.Unavailable) -> Alcotest.fail "the login receipt was not saved");
  let runtime_id = runtime_on ?effort zone ~name ~user_id ~account ~model in
  { person = { Login.zone; user_id; namespace }; account_id = Provider_account_id.to_string account }, runtime_id
;;

(* One person joins through an invitation and has one key account of
   [integration], as the record that links it says, with the Runtime of
   [model] on it. Neither its home nor its key file is made: the record of a
   key account comes before its files (RFC
   a-persons-api-key-is-their-own-provider-account 3.3). *)
let join_on_key zone ~name ~hex ~integration ~model =
  let user_id, namespace = admit zone ~name ~hex in
  let account = get (Provider_account_id.of_string (String.make 64 hex)) in
  (match
     Authz_provider_account.link_key
       zone
       ~user_id
       ~provider_account_id:account
       ~integration_id:(get (Integration_id.of_string integration))
   with
   | Ok () -> ()
   | Error error -> Alcotest.fail (Authz_provider_account.error_to_string error));
  let runtime_id = runtime_on zone ~name ~user_id ~account ~model in
  { person = { Login.zone; user_id; namespace }; account_id = Provider_account_id.to_string account }, runtime_id
;;

(* Make both the owner's record and its definition through the same request
   the dashboard and MCP use. *)
let keeper ~base_path zone (who : someone) name ?instructions ?runtime () =
  let keeper_id = get (Keeper_id.of_string name) in
  let fields =
    [ "keeper_id", `String name ]
    @ Option.to_list (Option.map (fun text -> "instructions", `String text) instructions)
  in
  let made =
    Auth_preview_keeper.make zone who.person.user_id ~base_path
      ~body:(Yojson.Safe.to_string (`Assoc fields))
  in
  if R.status_code made.R.status <> 200 then Alcotest.fail made.R.body;
  match runtime with
  | None -> ()
  | Some runtime_id ->
    (match Authz_keeper.assign zone ~user_id:who.person.user_id ~keeper_id ~runtime_id with
     | Ok () -> ()
     | Error error -> Alcotest.fail (Authz_keeper.error_detail error))
;;

let engine_name (who : someone) name =
  let state = (Z.snapshot who.person.zone).Z.state.Authz_state.keepers in
  match Authz_keeper_state.find state ~owner:who.person.user_id (get (Keeper_id.of_string name)) with
  | None -> Alcotest.fail "the Keeper was not made"
  | Some entry -> Engine_name.to_string entry.engine_name
;;

(* The answer of a turn of a conversation that the client ended without an
   answer. It names the way on and no cause. *)
let no_answer_in_conversation =
  {|{"error":"The client ended the turn without an answer. When the turns of this conversation keep failing, start a new conversation.","code":"no_answer"}|}
;;

let turn_body ~keeper ~message extra =
  Yojson.Safe.to_string (`Assoc ([ "keeper_id", `String keeper; "message", `String message ] @ extra))
;;

let body ~keeper ~message = turn_body ~keeper ~message []

let seen script =
  match Yojson.Safe.from_file (script ^ ".turn.json") with
  | `Assoc fields -> fields
  | _ -> Alcotest.fail "the CLI wrote no record"
;;

let text_of fields name =
  match List.assoc_opt name fields with
  | Some (`String value) -> value
  | _ -> Alcotest.failf "the CLI record has no %s" name
;;

let args_of fields =
  match List.assoc_opt "args" fields with
  | Some (`List args) ->
    List.map
      (function
        | `String arg -> arg
        | _ -> Alcotest.fail "an argument is not a string")
      args
  | _ -> Alcotest.fail "the CLI record has no arguments"
;;

(* The names of the environment the CLI was started with. *)
let environment_names fields =
  match List.assoc_opt "environment" fields with
  | Some (`List names) ->
    List.map
      (function
        | `String name -> name
        | _ -> Alcotest.fail "a name of the environment is not a string")
      names
  | _ -> Alcotest.fail "the CLI record has no environment"
;;

(* The value after [flag] in [args]. *)
let rec after flag = function
  | name :: value :: _ when String.equal name flag -> Some value
  | _ :: rest -> after flag rest
  | [] -> None
;;

(* The argument that starts with [prefix], without it. *)
let valued prefix args =
  List.find_map
    (fun arg ->
       if String.starts_with ~prefix arg
       then Some (String.sub arg (String.length prefix) (String.length arg - String.length prefix))
       else None)
    args
;;

let new_session = valued "--session-id="
let resumed_session = valued "--resume="

let check_instructions launch expected =
  let args = args_of launch in
  Alcotest.(check bool) "the private file carries the owner's instructions" true
    (String.ends_with ~suffix:expected (text_of launch "instructions"));
  Alcotest.(check (option string)) "the client reads them even on resume"
    (Some "off") (after "--system-prompt-snapshot" args);
  Alcotest.(check (option string)) "the client keeps its own system prompt"
    None (after "--system-prompt-file" args);
  match after "--append-system-prompt-file" args with
  | Some path -> Alcotest.(check bool) "the private file was removed" false (Sys.file_exists path)
  | None -> Alcotest.fail "the client received no instructions file"
;;

(* The directory of the conversations of the person, and the rows of a file
   under it. *)
let records_of ~base_path (who : someone) =
  Filename.concat
    (Layout.person_runtime_root ~base_path ~namespace:who.person.namespace)
    "keeper-conversations"
;;

let rows path =
  In_channel.with_open_bin path In_channel.input_lines
  |> List.map (fun row ->
    match Yojson.Safe.from_string row with
    | `Assoc fields -> fields
    | _ -> Alcotest.failf "a row of %s is not an object" (Filename.basename path))
;;

let kinds path = List.map (fun fields -> text_of fields "kind") (rows path)

(* Login receipts live under the configuration directory of the user. *)
let config_home = "XDG_CONFIG_HOME"

let test_turn () =
  Eio_main.run (fun env ->
    let root = Filename.temp_dir "server-preview-keeper-turn-" "" |> Unix.realpath in
    let previous = Sys.getenv_opt config_home in
    Fun.protect
      ~finally:(fun () ->
        (match previous with
         | Some value -> Unix.putenv config_home value
         | None -> Unix.unsetenv config_home);
        Fs_compat.remove_tree root)
      (fun () ->
        Unix.putenv config_home (Filename.concat root "xdg");
        let base_path = Filename.concat root "base" in
        Unix.mkdir base_path 0o700;
        let store = Filename.concat (Filename.concat root "store") "external.jsonl" in
        let now_ms () = start_ms in
        (match
           B.fresh_bootstrap
             { B.base_path
             ; config_dir = Some (Filename.concat root "config")
             ; external_store = store
             ; workspace_id = workspace
             ; now_ms
             }
         with
         | Ok (_ : B.completed) -> ()
         | Error error -> Alcotest.failf "bootstrap refused: %s" (B.error_to_string error));
        let zone =
          match
            Z.open_at_start ~changes:None ~now_ms ~log_path:(Authz_log.path_of_base_path ~base_path) ~store_path:store
          with
          | Ok zone -> zone
          | Error error -> Alcotest.failf "zone not opened: %s" (Z.open_error_to_string error)
        in
        let script name body =
          let path = Filename.concat root name in
          Out_channel.with_open_bin path (fun out -> output_string out body);
          Unix.chmod path 0o700;
          path
        in
        let claude = script "claude" fake_claude in
        let codex = script "codex" fake_codex in
        let config = Filename.concat (Common.masc_dir_from_base_path ~base_path) "config" in
        Fs_compat.mkdir_p config;
        Out_channel.with_open_bin
          (Filename.concat config Config_dir_resolver.runtime_toml_filename)
          (fun out -> output_string out (runtime_toml ~claude ~codex));
        let alice, alice_runtime =
          join ~effort:Llm_provider.Reasoning_effort.High zone ~base_path ~name:"alice" ~hex:'a'
            ~integration:"claude_code" ~client:Runtime_setup_login_client.Claude
            ~model:"claude-sonnet-5"
        in
        (* The stream of a person's connection allows no origin (issue
           #51421); the operator's stream reflects only origins admitted by
           the current request authority. *)
        let from_elsewhere =
          Httpun.Request.create
            ~headers:(Httpun.Headers.of_list [ "origin", "https://elsewhere.example" ])
            `POST
            "/api/v1/setup/accounts/login"
        in
        let authority =
          match
            Server_request_authority.make_trust_policy
              ~bind_host:"127.0.0.1"
              ~bind_port:8935
              ~https_port:None
              ~explicit_base_url:None
          with
          | Ok policy -> Server_request_authority.projection_context policy
          | Error err ->
            Alcotest.fail (Server_request_authority.trust_policy_error_to_string err)
        in
        Server_request_authority.with_current authority (fun () ->
          Alcotest.(check (list (pair string string)))
            "a person's stream allows no origin"
            []
            (Login.stream_cors_headers (Login.Person alice.person) from_elsewhere);
          Alcotest.(check (option string))
            "the operator's stream rejects an unadmitted foreign origin"
            None
            (List.assoc_opt
               "access-control-allow-origin"
               (Login.stream_cors_headers (Login.Operator { actor = "operator" }) from_elsewhere));
          let from_same_origin =
            Httpun.Request.create
              ~headers:(Httpun.Headers.of_list [ "origin", "http://127.0.0.1:8935" ])
              `POST
              "/api/v1/setup/accounts/login"
          in
          Alcotest.(check (option string))
            "the operator's stream allows an admitted origin"
            (Some "http://127.0.0.1:8935")
            (List.assoc_opt
               "access-control-allow-origin"
               (Login.stream_cors_headers (Login.Operator { actor = "operator" }) from_same_origin)));
        (* A person signs in from another machine, so their client is handed
           a command in place of the browser of this one (issue #52675); the
           operator's client keeps the browser. *)
        let browser_command owner =
          match Login.sign_in_browser owner with
          | Ok browser -> Runtime_setup_login_client.browser_command browser
          | Error detail -> Alcotest.fail detail
        in
        Alcotest.(check bool)
          "a person's sign-in is handed a command in place of the browser"
          true
          (Option.is_some (browser_command (Login.Person alice.person)));
        Alcotest.(check (option string))
          "the operator's sign-in keeps the browser of this machine"
          None
          (browser_command (Login.Operator { actor = "operator" }));
        let bob, bob_runtime =
          join zone ~base_path ~name:"bob" ~hex:'b' ~integration:"claude_code"
            ~client:Runtime_setup_login_client.Claude ~model:"claude-sonnet-5"
        in
        let carol, carol_runtime =
          join zone ~base_path ~name:"carol" ~hex:'c' ~integration:"codex"
            ~client:Runtime_setup_login_client.Codex ~model:"gpt-5.5"
        in
        let keeper = keeper ~base_path in
        let alice_role = "Compare every bid.\n가격은 원으로 적어 주세요." in
        let bob_role = "Translate the first paragraph." in
        keeper zone alice "keeper-alice" ~instructions:alice_role ~runtime:alice_runtime ();
        keeper zone alice "keeper-alice-second" ~runtime:alice_runtime ();
        keeper zone alice "keeper-alice-idle" ();
        keeper zone bob "keeper-bob" ~runtime:bob_runtime ();
        (* A Keeper name is a person's own: he has a Keeper of the name of
           hers (issue #51073). *)
        keeper zone bob "keeper-alice" ~instructions:bob_role ~runtime:bob_runtime ();
        keeper zone carol "keeper-carol" ~instructions:"Review each draft." ~runtime:carol_runtime ();
        (match
           Access.publish
             (Access.Multi_account { zone; base_path; now = (fun () -> Float.of_int start_ms /. 1000.) })
         with
         | Ok (_ : Access.published) -> ()
         | Error error -> Alcotest.fail (Access.publish_error_to_string error));
        (* What the page of a person is told before any call (plan L2a): the
           Claude Code model runs here, and the Codex one is refused for the
           native tools that refuse Carol's turn below. *)
        Alcotest.check calls_listing
          "the integrations a person is offered"
          (Ok
             [ "claude_code", None
             ; "codex", Some Person_integrations_view.Native_tools_reach_other_homes
             ])
          (calls_listed ~base_path);
        (* A person logs in to the official clients that keep their credential
           in the home of the account, and gives a key to a server that takes
           one. *)
        let every_kind =
          match Runtime_toml.parse_string offered_toml with
          | Ok config -> config
          | Error _ -> Alcotest.fail "the runtime.toml of every kind does not parse"
        in
        let offered = Server_person_integrations.of_config every_kind in
        Alcotest.(check (list string))
          "the providers a person may connect, in declared order"
          [ "claude_code"; "codex"; "house"; "bare" ]
          (List.map
             (fun (offer : Server_person_integrations.integration) -> offer.integration_id)
             offered);
        (* Their models come from the catalog and from the table of their
           service. The order asks one of them and does not narrow the list. *)
        let models_of id =
          match
            List.find_opt
              (fun (offer : Server_person_integrations.integration) ->
                String.equal offer.integration_id id)
              offered
          with
          | Some offer ->
            List.map (fun (offered : Server_person_integrations.model) -> offered.model) offer.models
          | None -> Alcotest.failf "%s is not offered" id
        in
        let of_claude = models_of "claude_code" in
        Alcotest.(check (list (pair string bool)))
          "a model of the catalog, one of the table, and one whose window nobody states"
          [ "claude-sonnet-5", true
          ; "claude-sonnet-5-5", true
          ; "claude-house", true
          ; "claude-unsized", false
          ]
          (List.map
             (fun model -> model, List.mem model of_claude)
             [ "claude-sonnet-5"; "claude-sonnet-5-5"; "claude-house"; "claude-unsized" ]);
        Alcotest.(check (option string))
          "the model to ask first is at the head"
          (Option.bind (Runtime_model_services.find Runtime_service.Claude_code)
             (fun (service : Runtime_model_services.t) ->
               Option.map
                 (fun (step : Runtime_model_services.first_step) -> step.model)
                 service.first_step))
          (List.nth_opt of_claude 0);
        Alcotest.(check (list string))
          "a server the catalog does not know offers what its table says calls tools and holds"
          [ "house-tools" ]
          (models_of "house");
        Alcotest.(check (list string))
          "the integrations a person registers an API key for"
          [ "claude_code"; "house"; "bare" ]
          (List.filter_map
             (fun (offer : Server_person_integrations.integration) ->
               if offer.takes_key then Some offer.integration_id else None)
             offered);
        Alcotest.(check (list string))
          "the integrations whose models are called here"
          [ "claude_code"; "house"; "bare" ]
          (List.filter_map
             (fun (offer : Server_person_integrations.integration) ->
               match offer.calls with
               | Server_person_integrations.Allowed -> Some offer.integration_id
               | Server_person_integrations.Refused (Access.Native_tools_reach_other_homes _) -> None
               | Server_person_integrations.Refused refusal ->
                 Alcotest.failf
                   "%s was refused for another reason: %s"
                   offer.integration_id
                   (Access.native_refusal_to_string refusal))
             offered);
        (* The list reads the runtime.toml of the base path it is given. *)
        (let every_kind_base = Filename.concat root "every-kind" in
         let config =
           Filename.concat (Common.masc_dir_from_base_path ~base_path:every_kind_base) "config"
         in
         Fs_compat.mkdir_p config;
         Out_channel.with_open_bin
           (Filename.concat config Config_dir_resolver.runtime_toml_filename)
           (fun out -> output_string out offered_toml);
         let gone = Filename.concat every_kind_base "gone" in
         Unix.mkdir gone 0o700;
         let original = Unix.getcwd () in
         let listing =
           Fun.protect ~finally:(fun () -> Unix.chdir original) (fun () ->
             Unix.chdir gone;
             Unix.rmdir gone;
             let target =
               Person_login_target.person_target every_kind ~integration_id:"claude_code"
             in
             let missing_directory =
               Person_login_target.No_login
                 (Executable_path_unavailable (Working_directory_unavailable Unix.ENOENT))
             in
             Alcotest.(check bool) "login reports a missing working directory" true
               (target = Error missing_directory);
             calls_listed ~base_path:every_kind_base)
         in
         Alcotest.check calls_listing
           "integration listing remains available when the login working directory is gone"
           (Ok
              [ "claude_code", None
              ; "codex", Some Person_integrations_view.Native_tools_reach_other_homes
              ; "house", None
              ; "bare", None
              ])
           listing);
        (* What a start says of those providers. The catalog does not know the
           bare server and no table describes a model of it, so it is called
           here and offers none. *)
        (let note =
           Alcotest.testable
             (fun out -> function
               | Server_person_integrations.Access_unpublished ->
                 Format.pp_print_string out "Access_unpublished"
               | Server_person_integrations.No_person_provider ->
                 Format.pp_print_string out "No_person_provider"
               | Server_person_integrations.No_model integration_id ->
                 Format.fprintf out "No_model %s" integration_id)
             ( = )
         in
         Alcotest.(check (list note))
           "only the provider that is called here and offers no model is noted"
           [ Server_person_integrations.No_model "bare" ]
           (Server_person_integrations.start_notes offered);
         (* The notes of providers as they would be read in other states of a
            process: none declared, one that offers no model and is not called,
            and a reading before the access is published, where each provider
            reads as refused and the answer must not look like a table in which
            every provider offers a model. *)
         let provider ~models ~calls =
           { Server_person_integrations.integration_id = "claude_code"
           ; display_name = "Claude Code"
           ; models
           ; calls
           ; takes_login = true
           ; takes_key = true
           }
         in
         Alcotest.(check (list note))
           "no provider a person signs in to"
           [ Server_person_integrations.No_person_provider ]
           (Server_person_integrations.start_notes []);
         Alcotest.(check (list note))
           "a provider that offers no model and is not called here"
           []
           (Server_person_integrations.start_notes
              [ provider
                  ~models:[]
                  ~calls:
                    (Server_person_integrations.Refused
                       (Access.Native_tools_reach_other_homes Runtime_native_tools.codex_default))
              ]);
         Alcotest.(check (list note))
           "a reading before the publication is one note, whatever the providers offer"
           [ Server_person_integrations.Access_unpublished ]
           (Server_person_integrations.start_notes
              [ provider
                  ~models:[ { model = "claude-sonnet-5"; efforts = None; thinking_switch = false } ]
                  ~calls:
                    (Server_person_integrations.Refused Runtime_account_access.Native_unpublished)
              ; provider ~models:[] ~calls:Server_person_integrations.Allowed
              ]));
        (* The answer of a turn of [keeper] on [runtime]: its fields in
           order, [text], and whether the turn resumed. The conversation it
           names is the value. *)
        let answered label ~keeper ~runtime ~text ~continued (status, body) =
          let fields =
            match status, Yojson.Safe.from_string body with
            | 200, `Assoc fields -> fields
            | _ -> Alcotest.failf "%s: the turn was not answered: %d %s" label status body
          in
          Alcotest.(check (list string))
            (label ^ ": the fields of the answer")
            [ "keeper_id"; "runtime_id"; "model"; "text"; "conversation_id"; "turn_id"; "continued" ]
            (List.map fst fields);
          List.iter
            (fun (name, expected) ->
               Alcotest.(check string) (label ^ ": " ^ name) expected (text_of fields name))
            [ "keeper_id", keeper
            ; "runtime_id", Runtime_id.to_string runtime
            ; "model", "claude-sonnet-5"
            ; "text", text
            ];
          Alcotest.(check bool)
            (label ^ ": whether the turn resumed")
            true
            (List.assoc_opt "continued" fields = Some (`Bool continued));
          text_of fields "conversation_id"
        in
        let reply ?(pat = Pat_binding.Not_pat) (who : someone) body =
          let answer = Server_preview_keeper_turn.run ~env ~person:who.person ~pat ~base_path ~body in
          R.status_code answer.R.status, answer.R.body
        in
        let check_reply label expected actual = Alcotest.(check (pair int string)) label expected actual in
        let engine = engine_name alice "keeper-alice" in
        let definition = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path in
        let path = definition engine in
        let refused reason =
          let status, failure = reply alice (body ~keeper:"keeper-alice" ~message:"unsent") in
          Alcotest.(check int) reason 503 status;
          Alcotest.(check string) "unreadable definitions use the server error code"
            "server_unavailable"
            Yojson.Safe.Util.(Yojson.Safe.from_string failure |> member "code" |> to_string);
          Alcotest.(check bool) "the client received no message" false
            (Sys.file_exists (claude ^ ".turn.json"));
          let records = Conversation.root ~base_path ~namespace:alice.person.namespace in
          let listed = get (Conversation.conversations records (get (Keeper_id.of_string "keeper-alice"))) in
          Alcotest.(check bool) "the refusal opened no conversation" true (List.is_empty listed)
        in
        Sys.remove path;
        refused "a missing definition cannot start a turn";
        Unix.symlink (definition (engine_name bob "keeper-alice")) path;
        refused "a link cannot substitute another owner's definition";
        Sys.remove path;
        Out_channel.with_open_bin path (fun out -> output_string out "[keeper]\ninstructions = \"\"\n");
        refused "an invalid definition cannot start a turn";
        Sys.remove path;
        keeper zone alice "keeper-alice" ~instructions:alice_role ();
        Alcotest.(check string) "repeating creation repairs the same Keeper" engine
          (engine_name alice "keeper-alice");
        (* The person's Keeper answers on the home of their own account. *)
        let before_first_turn = Sse.current_id () in
        let first_reply =
          reply alice
            (turn_body ~keeper:"keeper-alice" ~message:"hello" [ "expected_conversation_id", `Null ])
        in
        let conversation =
          answered
            "her Keeper answers"
            ~keeper:"keeper-alice"
            ~runtime:alice_runtime
            ~text:"echo: hello"
            ~continued:false
            first_reply
        in
        (* The turn tells its Keeper's readers of its two rows, and of its
           progress between them, on the account observer stream and on the
           hub. The first progress is sent when the turn starts. Whether a
           later one with the text is sent depends on the time between the
           frames. *)
        let of_her_keeper (delivery : Sse.delivery) =
          match delivery.Sse.payload with
          | `Assoc fields ->
            (match List.assoc_opt "type" fields, List.assoc_opt "name" fields with
             | Some (`String event_type), Some (`String name) when String.equal name engine ->
               Some (event_type, fields)
             | _ -> None)
          | _ -> None
        in
        let told =
          List.filter_map
            of_her_keeper
            (Sse.replay_after_for_account_observer
               ~may_read:(fun _ -> true) before_first_turn)
              .Sse.deliveries
        in
        let appended = "keeper_chat_appended" in
        let progress_event = Server_preview_keeper_turn_progress.changed_event in
        let progress =
          List.filter_map
            (fun (event_type, fields) ->
               if String.equal event_type progress_event then Some fields else None)
            told
        in
        Alcotest.(check (list string))
          "the asked row, the progress, then the answered row"
          ((appended :: List.map (fun _ -> progress_event) progress) @ [ appended ])
          (List.map fst told);
        let activity_and_text fields = text_of fields "activity", text_of fields "text_tail" in
        (match progress with
         | [] -> Alcotest.fail "the turn told no progress"
         | first :: later ->
           Alcotest.(check (pair string string))
             "the first progress waits for the answer"
             ("waiting", "")
             (activity_and_text first);
           List.iter
             (fun fields ->
                Alcotest.(check (pair string string))
                  "a later progress carries the text"
                  ("streaming", "echo: hello")
                  (activity_and_text fields))
             later);
        let hub_session_told ~may_read =
          List.filter_map
            of_her_keeper
            (Sse.replay_after_for_session ~may_read
               ~session_id:"turn-test-hub-session"
               ~kind:Sse.Observer
               before_first_turn)
              .Sse.deliveries
        in
        Alcotest.(check int)
          "a hub session that does not read her Keeper receives none of them"
          0
          (List.length
             (hub_session_told ~may_read:(function
                | Sse.About.Workspace -> true
                | Sse.About.State_readers | Sse.About.Keeper _ | Sse.About.Operators -> false)));
        Alcotest.(check (list string))
          "a hub session that reads her Keeper receives the same events"
          (List.map fst told)
          (List.map fst (hub_session_told ~may_read:(fun _ -> true)));
        let first_turn_id =
          Yojson.Safe.Util.(Yojson.Safe.from_string (snd first_reply) |> member "turn_id" |> to_string)
        in
        let first = seen claude in
        check_instructions first alice_role;
        let session =
          match new_session (args_of first), resumed_session (args_of first) with
          | Some session, None -> session
          | _ -> Alcotest.fail "the first turn did not start a session"
        in
        Alcotest.(check string) "on the home of her account" (home_of ~base_path alice) (text_of first "home");
        (* A request that a personal access token authenticated runs the turn
           only inside the scope of that token. *)
        let token effects =
          Pat_binding.Pat
            { Pat_scope.scope =
                { Authorization_scope.runtimes = Runtime_scope.all
                ; channels = Channel_scope.only (Channel.Set.singleton Channel.Direct)
                ; allowed_effects = Effect_scope.only (Effect.Set.of_list effects)
                }
            ; expires_at = None
            }
        in
        (* The second turn of the Keeper goes on in the conversation: the
           client resumes the session of the first answer, in the directory
           of the first turn. *)
        Alcotest.(check string)
          "a token that covers the turn stays in the conversation"
          conversation
          (answered
             "a token that covers the turn"
             ~keeper:"keeper-alice"
             ~runtime:alice_runtime
             ~text:"echo: by token"
             ~continued:true
             (reply
                ~pat:(token Effect.[ Invoke_model; Manage_own_keeper; Use_tool ])
                alice
                (body ~keeper:"keeper-alice" ~message:"by token")));
        let second = seen claude in
        check_instructions second alice_role;
        Alcotest.(check (pair (option string) (option string)))
          "the second turn resumes the session of the first"
          (None, Some session)
          (new_session (args_of second), resumed_session (args_of second));
        Alcotest.(check string)
          "in the directory of the first turn"
          (text_of first "cwd")
          (text_of second "cwd");
        Alcotest.(check int)
          "a token that manages Keepers and calls no model"
          403
          (fst
             (reply
                ~pat:(token Effect.[ Manage_own_keeper; Read_state ])
                alice
                (body ~keeper:"keeper-alice" ~message:"refused")));
        Alcotest.(check string)
          "the refused turn started no client"
          "by token"
          (text_of (seen claude) "prompt");
        Alcotest.(check string) "with her message" "hello" (text_of first "prompt");
        Alcotest.(check (option string))
          "at the effort she chose"
          (Some "high")
          (after "--effort" (args_of first));
        Alcotest.(check (option string))
          "with no built-in tool but the lookup"
          (Some "ToolSearch")
          (after "--tools" (args_of first));
        (* The client reads none of the notations of her message itself: an
           [@path] stays text and a [/name] runs nothing (issue #51072). *)
        Alcotest.(check bool)
          "with the commands of the client off"
          true
          (List.mem "--disable-slash-commands" (args_of first));
        Alcotest.(check bool)
          "with the file mentions of the client off"
          true
          (List.mem "CLAUDE_CODE_DISABLE_FILE_MENTIONS" (environment_names first));
        (* The sweep of tool blobs does not read the files of the persons
           (Server_tool_blob_scope). That is safe while the turn has no tool
           of masc, which could store an output and leave its reference
           there. The set is passed empty and strict, so the MCP servers and
           connectors of the Keeper owner's own account do not load either. *)
        Alcotest.(check bool)
          "with no tool of masc and no server of the account"
          true
          (match after "--mcp-config" (args_of first) with
           | None -> false
           | Some value ->
             Yojson.Safe.equal
               (`Assoc [])
               (Yojson.Safe.Util.member "mcpServers" (Yojson.Safe.from_string value)));
        Alcotest.(check bool)
          "with the MCP set strict"
          true
          (List.mem "--strict-mcp-config" (args_of first));
        let alice_records = records_of ~base_path alice in
        let alice_turns = List.fold_left Filename.concat alice_records [ conversation; "turns.jsonl" ] in
        Alcotest.(check string)
          "in the directory of the conversation, under her namespace"
          (List.fold_left Filename.concat alice_records [ conversation; "cwd" ])
          (text_of first "cwd");
        (* The token that calls no model was refused before the record. *)
        Alcotest.(check (list string))
          "the two turns are recorded"
          [ "asked"; "answered"; "asked"; "answered" ]
          (kinds alice_turns);
        (match rows alice_turns with
         | [ asked; answer; _; _ ] ->
           Alcotest.(check string) "her message is recorded" "hello" (text_of asked "message");
           Alcotest.(check string) "the answer is recorded" "echo: hello" (text_of answer "text");
           Alcotest.(check string) "with the session of the client" session (text_of answer "session_id")
         | _ -> Alcotest.fail "the record does not have four rows");
        let (_ : string) =
          answered
            "request field order does not change the turn"
            ~keeper:"keeper-alice"
            ~runtime:alice_runtime
            ~text:"echo: reversed"
            ~continued:true
            (reply alice {|{"message":"reversed","keeper_id":"keeper-alice"}|})
        in
        let reversed = seen claude in
        Alcotest.(check string)
          "reversed fields keep her account home"
          (home_of ~base_path alice)
          (text_of reversed "home");
        Alcotest.(check string)
          "reversed fields keep the message"
          "reversed"
          (text_of reversed "prompt");
        (* Another person's Keeper is not there for her, and nothing starts. *)
        Sys.remove (claude ^ ".turn.json");
        check_reply
          "another person's Keeper"
          (404, {|{"error":"No Keeper of yours has this name.","code":"unknown_keeper"}|})
          (reply alice (body ~keeper:"keeper-bob" ~message:"hello"));
        check_reply
          "her Keeper with no Runtime"
          (409, {|{"error":"The Keeper has no model. Give it one of yours first.","code":"keeper_has_no_runtime"}|})
          (reply alice (body ~keeper:"keeper-alice-idle" ~message:"hello"));
        (* The owner has this id in the log. The create route refuses it
           for a new Keeper, so seed the existing record directly. *)
        (match
           Authz_keeper.make zone ~user_id:alice.person.user_id
             ~keeper_id:(get (Keeper_id.of_string "base"))
             ~turn_scope:Authorization_scope.all
             ~draw:(fun () -> "policy-base")
             ~draw_engine_name:(fun () -> "kp-policy-base")
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
        check_reply
          "her Keeper of a name that no new Keeper can have"
          (409, {|{"error":"The Keeper has no model. Give it one of yours first.","code":"keeper_has_no_runtime"}|})
          (reply alice (body ~keeper:"base" ~message:"hello"));
        check_reply
          "a blank message"
          (400, {|{"error":"The message is blank.","code":"message_blank"}|})
          (reply alice (body ~keeper:"keeper-alice" ~message:" \n"));
        check_reply
          "a message over the limit"
          (400, {|{"error":"The message is longer than 4096 bytes.","code":"message_too_long"}|})
          (reply
             alice
             (body ~keeper:"keeper-alice" ~message:(String.make (Server_preview_keeper_turn.max_message_bytes + 1) 'a')));
        List.iter
          (fun (label, request) ->
            Alcotest.(check int) label 400 (fst (reply alice request)))
          [ "malformed JSON", "{"
          ; "a non-object body", "[]"
          ; "missing Keeper", {|{"message":"hello"}|}
          ; "missing message", {|{"keeper_id":"keeper-alice"}|}
          ; "non-string Keeper", {|{"keeper_id":1,"message":"hello"}|}
          ; "non-string message", {|{"keeper_id":"keeper-alice","message":null}|}
          ; "additional field", {|{"keeper_id":"keeper-alice","message":"hello","extra":true}|}
          ; "duplicate Keeper", {|{"keeper_id":"keeper-alice","message":"hello","keeper_id":"keeper-bob"}|}
          ; "duplicate message", {|{"keeper_id":"keeper-alice","message":"hello","message":"second"}|}
          ; "duplicate replacing a missing field", {|{"keeper_id":"keeper-alice","keeper_id":"keeper-bob"}|}
          ];
        Alcotest.(check int)
          "a name that is not a Keeper name"
          400
          (fst (reply alice (body ~keeper:".." ~message:"hello")));
        Alcotest.(check bool) "no client started" false (Sys.file_exists (claude ^ ".turn.json"));
        (* One call of an account at a time: her second Keeper runs on the
           same account, so it is told the account is busy and does not wait. *)
        let hold = claude ^ ".hold" in
        Out_channel.with_open_bin hold (fun (_ : out_channel) -> ());
        let clock = Eio.Stdenv.clock env in
        let rec started tries =
          if Sys.file_exists (claude ^ ".started")
          then ()
          else if tries = 0
          then Alcotest.fail "the first turn did not start"
          else (
            Eio.Time.sleep clock 0.02;
            started (tries - 1))
        in
        let held, (busy, refused_meanwhile) =
          Eio.Fiber.pair
            (fun () -> reply alice (body ~keeper:"keeper-alice" ~message:"first"))
            (fun () ->
              started 500;
              let busy = reply alice (body ~keeper:"keeper-alice-second" ~message:"second") in
              (* A turn the log refuses takes no call of the account: it is
                 answered as refused, and not told that a call runs. *)
              let refused =
                reply
                  ~pat:(token Effect.[ Manage_own_keeper; Read_state ])
                  alice
                  (body ~keeper:"keeper-alice-second" ~message:"refused")
              in
              Sys.remove hold;
              busy, refused)
        in
        Alcotest.(check int)
          "a turn the log refuses, while a call of the account runs"
          403
          (fst refused_meanwhile);
        check_reply
          "a turn while another runs on the account"
          (409, {|{"error":"A call of the account of this Keeper's model is running. Try again when it ends.","code":"account_call_running"}|})
          busy;
        Alcotest.(check int) "the first turn answers" 200 (fst held);
        Alcotest.(check string) "the first turn's message" "first" (text_of (seen claude) "prompt");
        (* The refused call wrote nothing: this is the first turn of her
           second Keeper, in a conversation of its own. *)
        let second_conversation =
          answered
            "the account is free again"
            ~keeper:"keeper-alice-second"
            ~runtime:alice_runtime
            ~text:"echo: second"
            ~continued:false
            (reply alice (body ~keeper:"keeper-alice-second" ~message:"second"))
        in
        Alcotest.(check bool)
          "her second Keeper has a conversation of its own"
          false
          (String.equal conversation second_conversation);
        (* A turn the client ends without an answer is recorded as failed,
           and the next turn resumes the session of the last answer. *)
        let fail = claude ^ ".fail" in
        Out_channel.with_open_bin fail (fun (_ : out_channel) -> ());
        check_reply
          "a turn the client ends without an answer"
          (502, no_answer_in_conversation)
          (reply alice (body ~keeper:"keeper-alice" ~message:"lost"));
        Sys.remove fail;
        (match List.rev (rows alice_turns) with
         | failed :: asked :: _ ->
           Alcotest.(check string) "the failed turn is recorded" "failed" (text_of failed "kind");
           Alcotest.(check string) "with the kind of the failure" "no_answer" (text_of failed "failure");
           Alcotest.(check string) "after its message" "lost" (text_of asked "message")
         | _ -> Alcotest.fail "the failed turn left no rows");
        let (_ : string) =
          answered
            "the turn after a failed one"
            ~keeper:"keeper-alice"
            ~runtime:alice_runtime
            ~text:"echo: again"
            ~continued:true
            (reply alice (body ~keeper:"keeper-alice" ~message:"again"))
        in
        Alcotest.(check (option string))
          "resumes the session of the last answer"
          (Some session)
          (resumed_session (args_of (seen claude)));
        (* A conversation stays on the account it began on. Her idle Keeper
           gets a Runtime, and its conversation is one that began on another
           account: the turn is refused and no client starts. *)
        let idle = get (Keeper_id.of_string "keeper-alice-idle") in
        (match Authz_keeper.assign zone ~user_id:alice.person.user_id ~keeper_id:idle ~runtime_id:alice_runtime with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_keeper.error_detail error));
        let elsewhere =
          match
            Conversation.start
              (Conversation.root ~base_path ~namespace:alice.person.namespace)
              idle
              (get (Provider_account_id.of_string "another-account"))
              ~deleted:(Server_keeper_conversation_purge.deletion_began alice.person)
              ~draw:(fun () -> "conversation-elsewhere")
              ~now_ms:(fun () -> start_ms)
              ~one_call_of:Runtime_account_call.one_call_of
          with
          | Ok (conversation : Conversation.conversation) ->
            Conversation.Conversation_id.to_string conversation.conversation_id
          | Error Conversation.Account_busy -> Alcotest.fail "the account was busy"
          | Error (Conversation.Record_failed error) -> Alcotest.fail (Conversation.error_to_string error)
        in
        Sys.remove (claude ^ ".turn.json");
        check_reply
          "a conversation that began on another subscription"
          ( 409
          , {|{"error":"The conversation of this Keeper began on another subscription of yours. Start a new conversation.","code":"conversation_on_other_subscription"}|}
          )
          (reply alice (body ~keeper:"keeper-alice-idle" ~message:"hello"));
        Alcotest.(check bool)
          "the conversation of another subscription has no turn"
          false
          (Sys.file_exists (Filename.concat alice_records elsewhere));
        (* She starts a new conversation of the Keeper, on the account of the
           Runtime it has now, and its next turn runs there in a session of
           its own. *)
        let renew who body =
          let answer =
            Server_preview_keeper_conversation.start ~env ~person:who.person ~base_path ~body
          in
          R.status_code answer.R.status, answer.R.body
        in
        let only_keeper name = Yojson.Safe.to_string (`Assoc [ "keeper_id", `String name ]) in
        let renewed =
          match renew alice (only_keeper "keeper-alice-idle") with
          | 200, body ->
            (match Yojson.Safe.from_string body with
             | `Assoc [ ("keeper_id", `String "keeper-alice-idle"); ("conversation_id", `String id) ] -> id
             | _ -> Alcotest.failf "the new conversation is answered as %s" body)
          | status, body -> Alcotest.failf "no new conversation: %d %s" status body
        in
        let send_with_expectation id message =
          reply alice
            (turn_body ~keeper:"keeper-alice-idle" ~message [ "expected_conversation_id", id ])
        in
        let stale =
          (409, {|{"error":"The current conversation changed. Review it before sending your message.","code":"conversation_changed"}|})
        in
        check_reply "a tab showing the old conversation is refused" stale
          (send_with_expectation (`String elsewhere) "stale draft");
        check_reply "a tab showing no conversation is refused when one already exists" stale
          (send_with_expectation `Null "first draft from another tab");
        Alcotest.(check bool) "refusing stale messages does not start the client" false
          (Sys.file_exists (claude ^ ".turn.json"));
        Alcotest.(check bool) "refusing stale messages writes no turns in the new conversation" false
          (Sys.file_exists (Filename.concat alice_records renewed));
        Alcotest.(check string)
          "the turn after it runs in the new conversation"
          renewed
          (answered
             "the turn in a new conversation"
             ~keeper:"keeper-alice-idle"
             ~runtime:alice_runtime
             ~text:"echo: fresh"
             ~continued:false
             (send_with_expectation (`String renewed) "fresh"));
        Alcotest.(check (option string))
          "in a session of its own"
          None
          (resumed_session (args_of (seen claude)));
        Sys.remove (claude ^ ".turn.json");
        (* A session the vendor no longer has: the client does not resume it.
           Each turn tries the session of the last answer again and fails,
           and the server starts no session in its place. The stand-in ends
           such a turn as one with no answer; how the real client ends it is
           not measured. *)
        let lost = claude ^ ".lost" in
        Out_channel.with_open_bin lost (fun (_ : out_channel) -> ());
        List.iter
          (fun message ->
            check_reply
              "a turn of a conversation whose session is gone"
              (502, no_answer_in_conversation)
              (reply alice (body ~keeper:"keeper-alice" ~message));
            Alcotest.(check (option string))
              "tries the session of the last answer again"
              (Some session)
              (resumed_session (args_of (seen claude))))
          [ "gone"; "still gone" ];
        Sys.remove (claude ^ ".turn.json");
        (* The directory of a conversation that others can enter is not used:
           the turn is refused and no client starts. *)
        let alice_conversation = Filename.concat alice_records conversation in
        Unix.chmod alice_conversation 0o755;
        check_reply
          "a turn of a conversation whose directory is not private"
          (503, {|{"error":"The record of this conversation could not be read or written.","code":"conversation_record_unavailable"}|})
          (reply alice (body ~keeper:"keeper-alice" ~message:"open"));
        Alcotest.(check bool)
          "starts no client"
          false
          (Sys.file_exists (claude ^ ".turn.json"));
        Unix.chmod alice_conversation 0o700;
        (* A new conversation of her first Keeper is the way on: the next
           turn starts a session of its own though the client still resumes
           none, and the rows of the conversation before it stay. *)
        let rows_before = List.length (rows alice_turns) in
        (match renew alice (only_keeper "keeper-alice") with
         | 200, (_ : string) -> ()
         | status, body -> Alcotest.failf "no new conversation: %d %s" status body);
        Alcotest.(check bool)
          "her first Keeper has another conversation"
          false
          (String.equal
             conversation
             (answered
                "the first turn after a new conversation"
                ~keeper:"keeper-alice"
                ~runtime:alice_runtime
                ~text:"echo: anew"
                ~continued:false
                (reply alice (body ~keeper:"keeper-alice" ~message:"anew"))));
        Alcotest.(check int)
          "the conversation before it keeps its rows and gets no other"
          rows_before
          (List.length (rows alice_turns));
        Alcotest.(check (pair bool (option string)))
          "the turn started a session and resumed none"
          (true, None)
          (Option.is_some (new_session (args_of (seen claude))), resumed_session (args_of (seen claude)));
        Sys.remove lost;
        (* She reads what she asked and was answered. The read answers the
           current conversation, and an earlier one by its id. *)
        let read (who : someone) query =
          let answer =
            Server_preview_keeper_conversation.read ~person:who.person ~base_path ~query
          in
          R.status_code answer.R.status, answer.R.body
        in
        let read_fields label answer =
          match answer with
          | 200, body ->
            (match Yojson.Safe.from_string body with
             | `Assoc fields -> fields
             | _ -> Alcotest.failf "%s: the read is not an object" label)
          | status, body -> Alcotest.failf "%s: not read: %d %s" label status body
        in
        let turns_of fields =
          match List.assoc_opt "turns" fields with
          | Some (`List turns) ->
            List.map
              (function
                | `Assoc turn -> turn
                | _ -> Alcotest.fail "a turn is not an object")
              turns
          | _ -> Alcotest.fail "the read has no turns"
        in
        let shown fields = List.map (fun turn -> text_of turn "message", text_of turn "outcome") (turns_of fields) in
        let now = read_fields "the current conversation" (read alice [ "keeper_id", "keeper-alice" ]) in
        Alcotest.(check (list string))
          "the fields of the read"
          [ "keeper_id"; "current_conversation_id"; "conversations"; "conversation_id"; "turns" ]
          (List.map fst now);
        Alcotest.(check (list (pair string string)))
          "the current conversation has the turn after it was started"
          [ "anew", "answered" ]
          (shown now);
        Alcotest.(check bool)
          "the current conversation is not the first"
          false
          (String.equal conversation (text_of now "current_conversation_id"));
        Alcotest.(check string)
          "the turns read are those of the current conversation"
          (text_of now "current_conversation_id")
          (text_of now "conversation_id");
        (match List.assoc_opt "conversations" now with
         | Some (`List [ `Assoc first; `Assoc second ]) ->
           Alcotest.(check string) "the first conversation is listed first" conversation (text_of first "conversation_id");
           Alcotest.(check string)
             "the current one is listed last"
             (text_of now "current_conversation_id")
             (text_of second "conversation_id");
           Alcotest.(check (list string))
             "a listed conversation holds no text"
             [ "conversation_id"; "provider_account_id"; "started_at_ms" ]
             (List.map fst first);
           Alcotest.(check string)
             "and names the account it began on"
             alice.account_id
             (text_of first "provider_account_id")
         | _ -> Alcotest.fail "the Keeper does not list two conversations");
        let earlier =
          read_fields
            "the first conversation"
            (read alice [ "keeper_id", "keeper-alice"; "conversation_id", conversation ])
        in
        Alcotest.(check (list (pair string string)))
          "the first conversation has its turns in order"
          [ "hello", "answered"
          ; "by token", "answered"
          ; "reversed", "answered"
          ; "first", "answered"
          ; "lost", "failed"
          ; "again", "answered"
          ; "gone", "failed"
          ; "still gone", "failed"
          ]
          (shown earlier);
        (match turns_of earlier with
         | answered_turn :: _ ->
           Alcotest.(check (list string))
             "an answered turn names no session"
             [ "turn_id"; "message"; "asked_at_ms"; "outcome"; "text"; "model"; "answered_at_ms" ]
             (List.map fst answered_turn);
           Alcotest.(check string)
             "the recorded answer has the same turn id as the POST response"
             first_turn_id
             (text_of answered_turn "turn_id");
           Alcotest.(check string) "with the answer" "echo: hello" (text_of answered_turn "text")
         | [] -> Alcotest.fail "the first conversation has no turn");
        Alcotest.(check (list (pair string bool)))
          "each failed turn names its failure, and its client was started with the message"
          [ "no_answer", true; "no_answer", true; "no_answer", true ]
          (List.filter_map
             (fun turn ->
                if String.equal (text_of turn "outcome") "failed"
                then Some (text_of turn "failure", List.assoc_opt "model_may_have_read" turn = Some (`Bool true))
                else None)
             (turns_of earlier));
        (* A turn the server stopped in has its message and no end. *)
        let records = Conversation.root ~base_path ~namespace:alice.person.namespace in
        (match Conversation.conversations records idle with
         | Ok listed ->
           (match List.rev listed with
            | { Conversation.conversation; started_at_ms = _ } :: _ ->
              (match
                 Result.bind (Conversation.open_turn records conversation) (fun turn ->
                   Conversation.ask
                     turn
                     ~message:"stopped"
                     ~draw:(fun () -> "turn-stopped")
                     ~now_ms:(fun () -> start_ms))
               with
               | Ok (_ : Conversation.asked) -> ()
               | Error error -> Alcotest.fail (Conversation.error_to_string error))
            | [] -> Alcotest.fail "her idle Keeper has no conversation")
         | Error error -> Alcotest.fail (Conversation.error_to_string error));
        let stopped = read_fields "a stopped turn" (read alice [ "keeper_id", "keeper-alice-idle" ]) in
        Alcotest.(check (list (pair string string)))
          "the stopped turn is read as unrecorded"
          [ "fresh", "answered"; "stopped", "unrecorded" ]
          (shown stopped);
        (* The record is hers: his Keeper of the same name does not have her
           conversation, and he reads his own. *)
        check_reply
          "her conversation is not one of his Keeper"
          (404, {|{"error":"No conversation of this Keeper has this id.","code":"unknown_conversation"}|})
          (read bob [ "keeper_id", "keeper-alice"; "conversation_id", conversation ]);
        Alcotest.(check (list (pair string string)))
          "his Keeper of her Keeper's name has no turn yet"
          []
          (shown (read_fields "his Keeper" (read bob [ "keeper_id", "keeper-alice" ])));
        check_reply
          "the conversation of another person's Keeper"
          (404, {|{"error":"No Keeper of yours has this name.","code":"unknown_keeper"}|})
          (read alice [ "keeper_id", "keeper-bob" ]);
        List.iter
          (fun (label, query) -> Alcotest.(check int) label 400 (fst (read alice query)))
          [ "a read with no Keeper", []
          ; "a read with two Keepers", [ "keeper_id", "keeper-alice"; "keeper_id", "keeper-alice-second" ]
          ; "a read with another name", [ "keeper_id", "keeper-alice"; "limit", "1" ]
          ; "a read with an id that is no id", [ "keeper_id", "keeper-alice"; "conversation_id", ".." ]
          ; "a read with a name that is no Keeper name", [ "keeper_id", ".." ]
          ];
        (* A row a stopped server left half written. The read writes nothing
           and is refused. The next turn of the conversation cuts the row, and
           the read after it has that turn. *)
        let current = text_of now "current_conversation_id" in
        let current_turns = List.fold_left Filename.concat alice_records [ current; "turns.jsonl" ] in
        let whole = In_channel.with_open_bin current_turns In_channel.input_all in
        let half = {|{"kind":"asked","turn_id":"half|} in
        Out_channel.with_open_gen
          [ Open_wronly; Open_append; Open_binary ]
          0o600
          current_turns
          (fun out -> output_string out half);
        check_reply
          "the read of a record with a half written row"
          ( 503
          , {|{"error":"A stopped server left the last row of the conversation record half written. A new conversation of the Keeper cuts the row, and so does its next turn on a model of Claude Code.","code":"conversation_row_half_written"}|}
          )
          (read alice [ "keeper_id", "keeper-alice" ]);
        Alcotest.(check string)
          "the read leaves the row as it was"
          (whole ^ half)
          (In_channel.with_open_bin current_turns In_channel.input_all);
        Alcotest.(check string)
          "the next turn of the conversation goes on in it"
          current
          (answered
             "the turn after a half written row"
             ~keeper:"keeper-alice"
             ~runtime:alice_runtime
             ~text:"echo: after"
             ~continued:true
             (reply alice (body ~keeper:"keeper-alice" ~message:"after")));
        Alcotest.(check (list (pair string string)))
          "and the read after it has that turn, and not the half row"
          [ "anew", "answered"; "after", "answered" ]
          (shown (read_fields "after a half written row" (read alice [ "keeper_id", "keeper-alice" ])));
        (* A conversation gets no turn after a new one starts, so the start
           cuts such a row in it, and the conversation reads whole by its
           id. *)
        let settled = In_channel.with_open_bin current_turns In_channel.input_all in
        Out_channel.with_open_gen
          [ Open_wronly; Open_append; Open_binary ]
          0o600
          current_turns
          (fun out -> output_string out half);
        Alcotest.(check int)
          "a new conversation after a half written row"
          200
          (fst (renew alice (only_keeper "keeper-alice")));
        Alcotest.(check string)
          "cuts the row of the conversation it follows"
          settled
          (In_channel.with_open_bin current_turns In_channel.input_all);
        Alcotest.(check (list (pair string string)))
          "and that conversation reads whole"
          [ "anew", "answered"; "after", "answered" ]
          (shown
             (read_fields
                "the conversation a new one follows"
                (read alice [ "keeper_id", "keeper-alice"; "conversation_id", current ])));
        (* No new conversation starts while a call of the account of the
           current one runs: a turn of it could write after the start. *)
        let followed =
          text_of
            (read_fields "a new conversation" (read alice [ "keeper_id", "keeper-alice" ]))
            "current_conversation_id"
        in
        (match
           Runtime_account_call.one_call_of
             (get (Provider_account_id.of_string alice.account_id))
             ~busy:"the call of the test did not start"
             (fun (_ : Runtime_account_call.t) -> Ok (renew alice (only_keeper "keeper-alice")))
         with
         | Ok answer ->
           check_reply
             "a new conversation while a call of the account runs"
             (409, {|{"error":"A call of the account of this Keeper's current conversation is running. Try again when it ends.","code":"account_call_running"}|})
             answer
         | Error busy -> Alcotest.fail busy);
        Alcotest.(check string)
          "starts none"
          followed
          (text_of
             (read_fields "after a refused start" (read alice [ "keeper_id", "keeper-alice" ]))
             "current_conversation_id");
        Sys.remove (claude ^ ".turn.json");
        check_reply
          "a new conversation of another person's Keeper"
          (404, {|{"error":"No Keeper of yours has this name.","code":"unknown_keeper"}|})
          (renew alice (only_keeper "keeper-bob"));
        List.iter
          (fun (label, request) -> Alcotest.(check int) label 400 (fst (renew alice request)))
          [ "a new conversation: malformed JSON", "{"
          ; "a new conversation: no Keeper", "{}"
          ; "a new conversation: an additional field", {|{"keeper_id":"keeper-alice","message":"hello"}|}
          ; "a new conversation: a duplicate Keeper", {|{"keeper_id":"keeper-alice","keeper_id":"keeper-bob"}|}
          ; "a new conversation: a non-string Keeper", {|{"keeper_id":1}|}
          ];
        (* A row the server does not understand refuses the turn. It is not
           skipped and not repaired. *)
        let second_turns =
          List.fold_left Filename.concat alice_records [ second_conversation; "turns.jsonl" ]
        in
        let before = In_channel.with_open_bin second_turns In_channel.input_all in
        Out_channel.with_open_gen
          [ Open_wronly; Open_append; Open_binary ]
          0o600
          second_turns
          (fun out -> output_string out "{\"kind\":\"answered\"}\n");
        check_reply
          "a row the server does not understand"
          (500, {|{"error":"The record of this conversation has a row the server does not understand.","code":"conversation_row_not_understood"}|})
          (reply alice (body ~keeper:"keeper-alice-second" ~message:"hello"));
        Alcotest.(check string)
          "the record keeps the row and gets no other"
          (before ^ "{\"kind\":\"answered\"}\n")
          (In_channel.with_open_bin second_turns In_channel.input_all);
        check_reply
          "the read of a record with such a row"
          (500, {|{"error":"The record of this conversation has a row the server does not understand.","code":"conversation_row_not_understood"}|})
          (read alice [ "keeper_id", "keeper-alice-second" ]);
        Alcotest.(check bool) "no client started for either" false (Sys.file_exists (claude ^ ".turn.json"));
        (* Bob's Keeper answers on his home, not hers. *)
        let (_ : string) =
          answered
            "his Keeper answers"
            ~keeper:"keeper-bob"
            ~runtime:bob_runtime
            ~text:"echo: hi"
            ~continued:false
            (reply bob (body ~keeper:"keeper-bob" ~message:"hi"))
        in
        check_instructions (seen claude) Person_keeper_declaration.default_instructions;
        Alcotest.(check string) "on the home of his account" (home_of ~base_path bob) (text_of (seen claude) "home");
        (* Her turns above ran her Keeper of that name on her home. His Keeper
           of the same name runs on his Runtime and his home. *)
        (* Her Keeper of that name has a conversation. His is another: its
           first turn starts a session of its own, in a directory under his
           namespace, and her record does not get its rows. *)
        let her_rows = List.length (rows alice_turns) in
        let his_conversation =
          answered
            "his Keeper of her Keeper's name answers"
            ~keeper:"keeper-alice"
            ~runtime:bob_runtime
            ~text:"echo: his"
            ~continued:false
            (reply bob (body ~keeper:"keeper-alice" ~message:"his"))
        in
        let his = seen claude in
        check_instructions his bob_role;
        Alcotest.(check (option string))
          "his turn resumes no session"
          None
          (resumed_session (args_of his));
        Alcotest.(check bool)
          "his session is not hers"
          false
          (Option.equal String.equal (new_session (args_of his)) (Some session));
        Alcotest.(check string)
          "in a directory under his namespace"
          (List.fold_left Filename.concat (records_of ~base_path bob) [ his_conversation; "cwd" ])
          (text_of his "cwd");
        Alcotest.(check int) "her record gets no row of his turn" her_rows (List.length (rows alice_turns));
        Alcotest.(check string)
          "on his home, not hers"
          (home_of ~base_path bob)
          (text_of (seen claude) "home");
        Alcotest.(check bool)
          "a home of its own"
          false
          (String.equal (home_of ~base_path alice) (home_of ~base_path bob));
        (* She deletes a conversation (plan S1b-3c). Claude Code purges the
           project the turns of it started in, on the home of the account
           they ran on, and the directory of the conversation goes. *)
        let delete (who : someone) id =
          let answer =
            Server_preview_keeper_conversation.delete ~env ~person:who.person ~base_path ~conversation_id:id
          in
          R.status_code answer.R.status, answer.R.body
        in
        let deleted id copy =
          200, Yojson.Safe.to_string (`Assoc [ "conversation_id", `String id; "vendor_copy", `String copy ])
        in
        let not_hers =
          404, {|{"error":"No conversation of yours has this id.","code":"unknown_conversation"}|}
        in
        let not_of_keeper =
          404, {|{"error":"No conversation of this Keeper has this id.","code":"unknown_conversation"}|}
        in
        let purges = claude ^ ".purge.jsonl" in
        let purged () = if Sys.file_exists purges then List.length (rows purges) else 0 in
        let status_of (who : someone) id =
          Authz_purge_state.find_conversation
            (Z.snapshot zone).Z.state.Authz_state.purges
            { Authz_purge_event.owner = who.person.user_id
            ; conversation_id = get (Conversation.Conversation_id.of_string id)
            }
        in
        let listed fields =
          match List.assoc_opt "conversations" fields with
          | Some (`List listed) ->
            List.map
              (function
                | `Assoc fields -> text_of fields "conversation_id", List.assoc_opt "deletion" fields
                | _ -> Alcotest.fail "a listed conversation is not an object")
              listed
          | _ -> Alcotest.fail "the read has no list"
        in
        check_reply "her first conversation is deleted" (deleted conversation "removed") (delete alice conversation);
        (match rows purges with
         | [ asked ] ->
           Alcotest.(check (list string))
             "the CLI purges the project of its turns, with no settings layer"
             [ "--setting-sources="; "purge"; "--yes"; List.fold_left Filename.concat alice_records [ conversation; "cwd" ] ]
             (args_of asked);
           Alcotest.(check string) "on the home of her account" (home_of ~base_path alice) (text_of asked "home")
         | _ -> Alcotest.fail "the CLI was not asked once");
        Alcotest.(check bool) "its directory is gone" false (Sys.file_exists alice_conversation);
        (match status_of alice conversation with
         | Some (Authz_purge_state.Purged { vendor_copy = Authz_purge_event.Removed }) -> ()
         | Some _ | None -> Alcotest.fail "the log does not have the deletion as gone through");
        check_reply
          "a read of the deleted conversation"
          not_of_keeper
          (read alice [ "keeper_id", "keeper-alice"; "conversation_id", conversation ]);
        check_reply "a deletion of it again" not_hers (delete alice conversation);
        check_reply "his deletion of her conversation" not_hers (delete bob current);
        Alcotest.(check bool) "starts none" true (Option.is_none (status_of alice current));
        (* Her current conversation had no turn, so no client holds it and
           the CLI is not asked. She has no current conversation after it:
           no earlier one comes back. *)
        check_reply "her current conversation, with no turn" (deleted followed "none") (delete alice followed);
        Alcotest.(check int) "the CLI is not asked for it" 1 (purged ());
        let after = read_fields "after the deletions" (read alice [ "keeper_id", "keeper-alice" ]) in
        Alcotest.(check bool)
          "she has no current conversation"
          true
          (List.assoc_opt "current_conversation_id" after = Some `Null);
        Alcotest.(check (list (pair string (option string))))
          "the list keeps the conversation she did not delete"
          [ current, None ]
          (List.map (fun (id, deletion) -> id, Option.map Yojson.Safe.to_string deletion) (listed after));
        let later =
          answered
            "the turn after her current conversation is deleted"
            ~keeper:"keeper-alice"
            ~runtime:alice_runtime
            ~text:"echo: later"
            ~continued:false
            (reply alice (body ~keeper:"keeper-alice" ~message:"later"))
        in
        Alcotest.(check bool)
          "goes on in a new conversation"
          false
          (List.mem later [ conversation; current; followed ]);
        Alcotest.(check bool)
          "and makes no directory of the deleted one"
          false
          (Sys.file_exists (Filename.concat alice_records followed));
        (* A directory that cannot be removed: the log has the deletion as
           failed, the list shows it so, and the conversation is not read. A
           deletion again ends it, and the CLI is not asked again for the
           copy it removed. *)
        let current_directory = Filename.concat alice_records current in
        Unix.chmod current_directory 0o500;
        let refused =
          Fun.protect ~finally:(fun () -> Unix.chmod current_directory 0o700) (fun () -> delete alice current)
        in
        check_reply
          "a deletion whose directory cannot be removed"
          ( 503
          , {|{"error":"The files of this conversation could not all be removed. It is listed as a deletion that failed, and no turn goes on in it. Ask again to delete it.","code":"conversation_not_deleted"}|}
          )
          refused;
        Alcotest.(check int) "the CLI purged its project" 2 (purged ());
        (match status_of alice current with
         | Some
             (Authz_purge_state.Failed
                { failed_stage = Authz_purge_event.Folder_not_removed; vendor_copy = Authz_purge_event.Removed }) ->
           ()
         | Some _ | None -> Alcotest.fail "the log does not have the deletion as failed");
        Alcotest.(check (list (pair string (option string))))
          "the list shows the deletion that failed"
          [ current, Some {|"failed"|}; later, None ]
          (List.map
             (fun (id, deletion) -> id, Option.map Yojson.Safe.to_string deletion)
             (listed (read_fields "a failed deletion" (read alice [ "keeper_id", "keeper-alice" ]))));
        check_reply
          "and does not read it"
          not_of_keeper
          (read alice [ "keeper_id", "keeper-alice"; "conversation_id", current ]);
        check_reply "a deletion of it again" (deleted current "removed") (delete alice current);
        Alcotest.(check int) "does not ask the CLI again" 2 (purged ());
        Alcotest.(check bool) "and removes the directory" false (Sys.file_exists current_directory);
        (* A CLI older than claude purge is not asked, and one that does not
           exit 0 leaves the copy as one that may remain. *)
        let version = claude ^ ".version" in
        Out_channel.with_open_bin version (fun out -> output_string out "2.1.287 (Claude Code)\n");
        check_reply "a deletion with an older CLI" (deleted later "may_remain") (delete alice later);
        Sys.remove version;
        Alcotest.(check int) "the older CLI is not asked to purge" 2 (purged ());
        let refuse = claude ^ ".purge-fail" in
        Out_channel.with_open_bin refuse (fun (_ : out_channel) -> ());
        check_reply "a deletion the CLI does not purge" (deleted renewed "may_remain") (delete alice renewed);
        Sys.remove refuse;
        Alcotest.(check int) "the CLI was asked" 3 (purged ());
        (* A deletion waits for no call of the account: it is told the
           account is busy and writes nothing. *)
        (match
           Runtime_account_call.one_call_of
             (get (Provider_account_id.of_string bob.account_id))
             ~busy:"the call of the test did not start"
             (fun (_ : Runtime_account_call.t) -> Ok (delete bob his_conversation))
         with
         | Ok answer ->
           check_reply
             "a deletion while a call of the account runs"
             ( 409
             , {|{"error":"A call of the account this conversation began on is running. Try again when it ends.","code":"account_call_running"}|}
             )
             answer
         | Error busy -> Alcotest.fail busy);
        Alcotest.(check bool) "writes nothing" true (Option.is_none (status_of bob his_conversation));
        (* A deletion that stopped after its first record: nothing shows the
           conversation, and the next deletion of it ends it. *)
        let his_target =
          Authz_purge_event.Keeper_conversation
            { owner = bob.person.user_id; conversation_id = get (Conversation.Conversation_id.of_string his_conversation) }
        in
        (match Authz_purge.start zone ~user_id:bob.person.user_id his_target with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_purge.error_detail error));
        let pending = read_fields "a pending deletion" (read bob [ "keeper_id", "keeper-alice" ]) in
        Alcotest.(check (pair bool int))
          "is not shown, and leaves no current conversation"
          (true, 0)
          (List.assoc_opt "current_conversation_id" pending = Some `Null, List.length (listed pending));
        check_reply "the next deletion ends it" (deleted his_conversation "removed") (delete bob his_conversation);
        Alcotest.(check bool)
          "and removes its directory"
          false
          (Sys.file_exists (Filename.concat (records_of ~base_path bob) his_conversation));
        check_reply "a deletion of an id that is no id" (400, {|{"error":"The path ends in the id of the conversation.","code":"invalid_request"}|}) (delete alice "..");
        (* A start the log does not take: another process holds the lock of
           the log, so the append fails after the intent of the start went
           into the store. The zone blocks the conversation (design 8.3): it
           is listed as a deletion that failed and not read, though the log
           has no record of it. The next deletion of it ends it and closes
           the block, past a row a stopped server left half written in the
           index. *)
        let blocked =
          answered
            "the turn before a deletion the log does not take"
            ~keeper:"keeper-alice"
            ~runtime:alice_runtime
            ~text:"echo: blocked"
            ~continued:false
            (reply alice (body ~keeper:"keeper-alice" ~message:"blocked"))
        in
        let ((held, (_ : out_channel)) as holder) =
          Unix.open_process_args
            "python3"
            [| "python3"
             ; "-c"
             ; "import fcntl, os, sys\n\
                fd = os.open(sys.argv[1], os.O_RDWR)\n\
                fcntl.lockf(fd, fcntl.LOCK_EX)\n\
                print('held', flush=True)\n\
                sys.stdin.read()\n"
             ; Fs_compat.private_jsonl_lock_path (Authz_log.path_of_base_path ~base_path)
            |]
        in
        Alcotest.(check string) "another process holds the lock of the log" "held" (input_line held);
        let refused = delete alice blocked in
        Alcotest.(check bool) "and lets it go" true (Unix.close_process holder = Unix.WEXITED 0);
        check_reply
          "a deletion the log does not take"
          ( 503
          , {|{"error":"The deletion could not be recorded, and nothing was deleted. Ask again to delete it.","code":"server_unavailable"}|}
          )
          refused;
        let blocked_subject =
          Authz_purge_event.subject
            (Authz_purge_event.Keeper_conversation
               { owner = alice.person.user_id; conversation_id = get (Conversation.Conversation_id.of_string blocked) })
        in
        Alcotest.(check (list bool))
          "keeps its directory, has no record in the log, and is blocked"
          [ true; true; true ]
          [ Sys.file_exists (Filename.concat alice_records blocked)
          ; Option.is_none (status_of alice blocked)
          ; Authz_state.revocation (Z.snapshot zone).Z.state blocked_subject
            = Authz_records.Revocation_state.Pending
          ];
        let blocked_list = read_fields "a blocked deletion" (read alice [ "keeper_id", "keeper-alice" ]) in
        Alcotest.(check (pair bool (list (pair string (option string)))))
          "is listed as a deletion that failed, and is not current"
          (true, [ blocked, Some {|"failed"|} ])
          ( List.assoc_opt "current_conversation_id" blocked_list = Some `Null
          , List.map (fun (id, deletion) -> id, Option.map Yojson.Safe.to_string deletion) (listed blocked_list) );
        check_reply "and is not read" not_of_keeper (read alice [ "keeper_id", "keeper-alice"; "conversation_id", blocked ]);
        Out_channel.with_open_gen
          [ Open_wronly; Open_append; Open_binary ]
          0o600
          (Filename.concat alice_records "index.jsonl")
          (fun out -> output_string out {|{"kind":"started","conversation_id":"half|});
        let asked = purged () in
        check_reply "a deletion of it again" (deleted blocked "removed") (delete alice blocked);
        Alcotest.(check int) "asks the CLI" (asked + 1) (purged ());
        (match status_of alice blocked with
         | Some (Authz_purge_state.Purged { vendor_copy = Authz_purge_event.Removed }) -> ()
         | Some _ | None -> Alcotest.fail "the log does not have the deletion as gone through");
        Alcotest.(check (list bool))
          "removes its directory, ends the block, and cuts the half row of the index"
          [ false; true; true ]
          [ Sys.file_exists (Filename.concat alice_records blocked)
          ; Authz_state.revocation (Z.snapshot zone).Z.state blocked_subject
            = Authz_records.Revocation_state.Not_pending
          ; fst (read alice [ "keeper_id", "keeper-alice" ]) = 200
          ];
        (* The start of a server ends what a stopped one left: a pending
           deletion, and a deleted conversation a restore brought back. The
           CLI is asked again for a copy the deletion removed, and not for a
           conversation no client got a message of. *)
        let stopped =
          answered
            "the turn before a server stops in its deletion"
            ~keeper:"keeper-alice"
            ~runtime:alice_runtime
            ~text:"echo: stopped"
            ~continued:false
            (reply alice (body ~keeper:"keeper-alice" ~message:"stopped"))
        in
        (match
           Authz_purge.start
             zone
             ~user_id:alice.person.user_id
             (Authz_purge_event.Keeper_conversation
                { owner = alice.person.user_id; conversation_id = get (Conversation.Conversation_id.of_string stopped) })
         with
         | Ok () -> ()
         | Error error -> Alcotest.fail (Authz_purge.error_detail error));
        let restore id =
          let directory = Filename.concat alice_records id in
          Unix.mkdir directory 0o700;
          Out_channel.with_open_bin (Filename.concat directory "turns.jsonl") (fun out ->
            output_string out "restored\n");
          directory
        in
        let restored = [ restore conversation; restore followed ] in
        let left = Filename.concat alice_records stopped :: restored in
        (* Through the one function a start calls, so a start that drops the
           deletions of conversations fails here. *)
        let resume () = Eio.Switch.run (fun sw -> Server_stopped_work.start ~sw ~env ~zone ~base_path) in
        let asked_before = purged () in
        (match
           Runtime_account_call.one_call_of
             (get (Provider_account_id.of_string alice.account_id))
             ~busy:"the call of the test did not start"
             (fun (_ : Runtime_account_call.t) -> Ok (resume ()))
         with
         | Ok () -> ()
         | Error busy -> Alcotest.fail busy);
        Alcotest.(check (list bool))
          "a start while a call of the account runs leaves them"
          [ true; true; true ]
          (List.map Sys.file_exists left);
        (match status_of alice stopped with
         | Some (Authz_purge_state.Pending { earlier_vendor_copy = None }) -> ()
         | Some _ | None -> Alcotest.fail "the deletion is not pending");
        Alcotest.(check int) "and asks the CLI for none" asked_before (purged ());
        resume ();
        Alcotest.(check (list bool)) "the next start ends them" [ false; false; false ] (List.map Sys.file_exists left);
        (match status_of alice stopped, status_of alice conversation, status_of alice followed with
         | ( Some (Authz_purge_state.Purged { vendor_copy = Authz_purge_event.Removed })
           , Some (Authz_purge_state.Purged { vendor_copy = Authz_purge_event.Removed })
           , Some (Authz_purge_state.Purged { vendor_copy = Authz_purge_event.No_copy }) ) -> ()
         | _ -> Alcotest.fail "the log does not have the three deletions as gone through");
        Alcotest.(check (list (list string)))
          "the CLI purges the project of the pending one and of the one it removed"
          (List.sort
             compare
             (List.map
                (fun id ->
                   [ "--setting-sources="; "purge"; "--yes"; List.fold_left Filename.concat alice_records [ id; "cwd" ] ])
                [ conversation; stopped ]))
          (List.sort
             compare
             (List.map
                args_of
                (List.filteri
                   (fun index (_ : (string * Yojson.Safe.t) list) -> index >= asked_before)
                   (rows purges))));
        resume ();
        Alcotest.(check int) "a start with nothing left asks the CLI for none" (asked_before + 2) (purged ());
        (* Carol's Keeper runs on Codex. Its least posture reads what the
           server process reads, which holds the homes of other people, so
           the turn is refused and Codex runs none. *)
        check_reply
          "her Codex Keeper is refused for its native tools"
          ( 403
          , Yojson.Safe.to_string
              (`Assoc
                  [ ( "error"
                    , `String
                        (Access.native_refusal_to_string
                           (Access.Native_tools_reach_other_homes Runtime_native_tools.Native_read)) )
                  ; "code", `String "native_tools_refused"
                  ]) )
          (reply carol (body ~keeper:"keeper-carol" ~message:"hello"));
        Alcotest.(check bool) "Codex received no instructions" false (Sys.file_exists (codex ^ ".thread"));
        Alcotest.(check bool) "Codex ran no turn" false (Sys.file_exists (codex ^ ".turn.json"));
        (* A key account (RFC a-persons-api-key-is-their-own-provider-account
           3.3 to 3.5). Dave has no login: the record of his account says it
           holds a key of the Claude Code provider. *)
        let dave, dave_runtime =
          join_on_key zone ~name:"dave" ~hex:'d' ~integration:"claude_code" ~model:"claude-sonnet-5"
        in
        keeper zone dave "keeper-dave" ~runtime:dave_runtime ();
        let dave_account = get (Provider_account_id.of_string dave.account_id) in
        let turn_record = claude ^ ".turn.json" in
        let forget () = if Sys.file_exists turn_record then Sys.remove turn_record in
        (* The status and the code of an answer that is an error. *)
        let refused (status, answer) =
          match Yojson.Safe.from_string answer with
          | `Assoc fields ->
            (match List.assoc_opt "code" fields with
             | Some (`String code) -> status, code
             | Some _ | None -> Alcotest.failf "the answer has no code: %d" status)
          | _ -> Alcotest.failf "the answer is not an object: %d" status
        in
        let dave_turn () = reply dave (body ~keeper:"keeper-dave" ~message:"hello") in
        (* The record of the account is there and its files are not, as a
           process that died between the two leaves it. *)
        forget ();
        Alcotest.(check (pair int string))
          "a key account whose files were not made: its key is missing"
          (409, "key_missing")
          (refused (dave_turn ()));
        Alcotest.(check bool) "and no client started" false (Sys.file_exists turn_record);
        (* Another person names the account and is told it is not theirs,
           the answer of an account that is not there. *)
        (match
           Runtime_account_call.one_call_of
             dave_account
             ~busy:(Login.Refused (`Service_unavailable, "the call of the test did not start"))
             (fun in_call ->
                Login.person_runtime in_call bob.person ~base_path (Login.Recorded dave_runtime))
         with
         | Error (Login.Refused (`Not_found, (_ : string))) -> ()
         | Error (Login.Refused ((`Bad_request | `Service_unavailable), detail)) ->
           Alcotest.failf "another person was refused for another reason: %s" detail
         | Error (Login.Key_unusable (_ : Runtime_api_key_file.read_error)) ->
           Alcotest.fail "another person was told of the key of the account"
         | Ok (_ : Login.prepared) -> Alcotest.fail "another person got the runtime of the account");
        (* The home and the key file of the account. *)
        login_home
          ~account_request:
            (Access.Own_account
               { user_id = dave.person.user_id; provider_account_id = dave_account })
          ~base_path
          ~namespace:dave.person.namespace
          ~account_id:dave.account_id
          ~client:Runtime_setup_login_client.Claude;
        let key_text = "sk-test-the-key-of-dave" in
        let key_file =
          get_text
            (Layout.key_file
               ~runtime_root:(Layout.person_runtime_root ~base_path ~namespace:dave.person.namespace)
               ~account_id:dave_account
               ~generation:Key_generation.first)
        in
        (match Runtime_api_key_file.key_of_string key_text with
         | None -> Alcotest.fail "the fixture key is no key"
         | Some key ->
           (match
              Runtime_api_key_file.write
                ~runtime_root:(Layout.person_runtime_root ~base_path ~namespace:dave.person.namespace)
                ~account_id:dave_account
                ~generation:Key_generation.first
                key
            with
            | Ok () -> ()
            | Error
                ( Runtime_api_key_file.Root_unavailable _
                | Runtime_api_key_file.Folder_not_private _
                | Runtime_api_key_file.Generation_taken
                | Runtime_api_key_file.Not_written _ ) -> Alcotest.fail "the key file was not written"));
        (* What the server process itself runs on: a key, two tokens, the
           choice of another provider, its credential and an endpoint. None
           of them is of a person. *)
        let of_the_server =
          [ "ANTHROPIC_API_KEY", "the-key-of-the-server"
          ; "ANTHROPIC_AUTH_TOKEN", "the-token-of-the-server"
          ; "CLAUDE_CODE_OAUTH_TOKEN", "the-oauth-token-of-the-server"
          ; "CLAUDE_CODE_USE_BEDROCK", "1"
          ; "AWS_SECRET_ACCESS_KEY", "the-cloud-secret-of-the-server"
          ; "ANTHROPIC_BASE_URL", "https://endpoint-of-the-server.example"
          ]
        in
        let held_before = List.map (fun (name, (_ : string)) -> name, Sys.getenv_opt name) of_the_server in
        Fun.protect
          ~finally:(fun () ->
            List.iter
              (fun (name, value) ->
                 match value with
                 | Some value -> Unix.putenv name value
                 | None -> Unix.unsetenv name)
              held_before)
          (fun () ->
            List.iter (fun (name, value) -> Unix.putenv name value) of_the_server;
            (* The names of the environment the client was started with, and
               the digest of the API key in it. *)
            let ran_on () =
              let fields = seen claude in
              let names =
                match List.assoc_opt "environment" fields with
                | Some (`List names) ->
                  List.filter_map
                    (function
                      | `String name -> Some name
                      | _ -> None)
                    names
                | Some _ | None -> Alcotest.fail "the CLI record has no environment"
              in
              let api_key =
                match List.assoc_opt "api_key" fields with
                | Some (`String digest) -> Some digest
                | Some `Null -> None
                | Some _ | None -> Alcotest.fail "the CLI record has no API key member"
              in
              ( text_of fields "home"
              , api_key
              , List.filter (fun (name, (_ : string)) -> List.mem name names) of_the_server
                |> List.map fst )
            in
            let ran_on_t = Alcotest.(triple string (option string) (list string)) in
            (* His Keeper answers on his key: the client has his home, his
               key as its one API key, and nothing else the server runs on. *)
            forget ();
            let dave_conversation =
              answered
                "the Keeper of a key account answers"
                ~keeper:"keeper-dave"
                ~runtime:dave_runtime
                ~text:"echo: hello"
                ~continued:false
                (dave_turn ())
            in
            Alcotest.check
              ran_on_t
              "on his home and his key, with nothing the server runs on beside it"
              ( home_of ~base_path dave
              , Some Digest.BLAKE256.(to_hex (string key_text))
              , [ "ANTHROPIC_API_KEY" ] )
              (ran_on ());
            (* A login account is given no API key, and nothing the server
               runs on either. The Keeper is new, so its turn starts a
               conversation. *)
            keeper zone bob "keeper-bob-beside-a-key" ~runtime:bob_runtime ();
            forget ();
            let (_ : string) =
              answered
                "the Keeper of a login account answers beside the key of the server"
                ~keeper:"keeper-bob-beside-a-key"
                ~runtime:bob_runtime
                ~text:"echo: hello"
                ~continued:false
                (reply bob (body ~keeper:"keeper-bob-beside-a-key" ~message:"hello"))
            in
            Alcotest.check
              ran_on_t
              "a login account runs on its home and no API key"
              (home_of ~base_path bob, None, [])
              (ran_on ());
            (* The provider refuses the request with an HTTP status (RFC
               3.5). A 401 on the key account is the refusal of its key: the
               answer and the record of the turn say so. *)
            let refused_file = claude ^ ".refused" in
            let refused_with status =
              Out_channel.with_open_bin refused_file (fun channel ->
                Out_channel.output_string channel (string_of_int status))
            in
            let dave_turns =
              List.fold_left
                Filename.concat
                (records_of ~base_path dave)
                [ dave_conversation; "turns.jsonl" ]
            in
            let last_failure () =
              match List.rev (rows dave_turns) with
              | failed :: _ -> text_of failed "kind", text_of failed "failure"
              | [] -> Alcotest.fail "the conversation of the key account has no row"
            in
            Fun.protect
              ~finally:(fun () -> if Sys.file_exists refused_file then Sys.remove refused_file)
              (fun () ->
                refused_with 401;
                forget ();
                Alcotest.(check (pair int string))
                  "a 401 of the provider on a key account: its key was refused"
                  (409, "key_refused")
                  (refused (dave_turn ()));
                Alcotest.(check bool)
                  "the client was started with the message"
                  true
                  (Sys.file_exists turn_record);
                Alcotest.(check (pair string string))
                  "the record of the turn keeps the kind the answer gave"
                  ("failed", "key_refused")
                  (last_failure ());
                (* The same status on an account of a login names no key. *)
                Alcotest.(check (pair int string))
                  "a 401 of the provider on a login account is a turn without an answer"
                  (502, "no_answer")
                  (refused (reply bob (body ~keeper:"keeper-bob-beside-a-key" ~message:"hello")));
                (* Another status says nothing of the key. *)
                refused_with 403;
                Alcotest.(check (pair int string))
                  "a 403 of the provider on a key account is a turn without an answer"
                  (502, "no_answer")
                  (refused (dave_turn ()));
                Alcotest.(check (pair string string))
                  "and is recorded as one"
                  ("failed", "no_answer")
                  (last_failure ()));
            (* A key file its group reads is not read, and no client
               starts. *)
            Unix.chmod key_file 0o640;
            forget ();
            Alcotest.(check (pair int string))
              "a key file open to its group is not read"
              (409, "key_unreadable")
              (refused (dave_turn ()));
            Alcotest.(check bool) "and no client started" false (Sys.file_exists turn_record));
        (* HTTP provider API key route lifecycle in Multi_account mode (RFC 3.9):
           registration without CLI home, POST /setup/accounts/verify over HTTP/1
           against loopback (401 -> key_refused, 200 -> runtime made), zero operator
           credential leakage, and rotation -> existing runtime with updated key. *)
        Eio.Switch.run (fun sw ->
          let reply_status = ref 401 in
          let observed_requests : ((string * string) list * string) list ref = ref [] in
          let listening =
            Eio.Net.listen
              ~sw
              ~backlog:8
              ~reuse_addr:true
              env#net
              (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
          in
          Eio.Fiber.fork_daemon ~sw (fun () ->
            while true do
              Eio.Net.accept_fork ~sw listening ~on_error:(fun _ -> ()) (fun flow _addr ->
                let reader = Eio.Buf_read.of_flow ~max_size:65536 flow in
                let _request_line = Eio.Buf_read.line reader in
                let rec read_headers acc =
                  let line = Eio.Buf_read.line reader in
                  let trimmed =
                    let n = String.length line in
                    if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1) else line
                  in
                  if String.equal trimmed ""
                  then List.rev acc
                  else (
                    match String.index_opt trimmed ':' with
                    | Some idx ->
                      let k = String.lowercase_ascii (String.trim (String.sub trimmed 0 idx)) in
                      let v =
                        String.trim (String.sub trimmed (idx + 1) (String.length trimmed - idx - 1))
                      in
                      read_headers ((k, v) :: acc)
                    | None -> read_headers acc)
                in
                let headers = read_headers [] in
                let content_len =
                  match List.assoc_opt "content-length" headers with
                  | Some s -> Option.value (int_of_string_opt s) ~default:0
                  | None -> 0
                in
                let req_body = Eio.Buf_read.take content_len reader in
                observed_requests := (headers, req_body) :: !observed_requests;
                let status, reason, resp_body =
                  if !reply_status = 401
                  then 401, "Unauthorized", {|{"error":{"message":"bad auth","type":"auth_error"}}|}
                  else (
                    let tool_content =
                      match Yojson.Safe.from_string req_body with
                      | `Assoc fields ->
                        (match List.assoc_opt "messages" fields with
                         | Some (`List msgs) ->
                           List.find_map
                             (function
                               | `Assoc msg ->
                                 (match List.assoc_opt "role" msg, List.assoc_opt "content" msg with
                                  | Some (`String "tool"), Some (`String c) -> Some c
                                  | _ -> None)
                               | _ -> None)
                             msgs
                         | _ -> None)
                      | _ | exception Yojson.Json_error _ -> None
                    in
                    let json =
                      match tool_content with
                      | None ->
                        `Assoc
                          [ "id", `String "chatcmpl-1"
                          ; "object", `String "chat.completion"
                          ; "model", `String "anthropic/claude-sonnet-5"
                          ; ( "choices"
                            , `List
                                [ `Assoc
                                    [ "index", `Int 0
                                    ; ( "message"
                                      , `Assoc
                                          [ "role", `String "assistant"
                                          ; "content", `Null
                                          ; ( "tool_calls"
                                            , `List
                                                [ `Assoc
                                                    [ "id", `String "call_1"
                                                    ; "type", `String "function"
                                                    ; ( "function"
                                                      , `Assoc
                                                          [ "name", `String "runtime_readiness_challenge"
                                                          ; "arguments", `String "{}"
                                                          ] )
                                                    ]
                                                ] )
                                          ] )
                                    ; "finish_reason", `String "tool_calls"
                                    ]
                                ] )
                          ]
                      | Some challenge_json ->
                        `Assoc
                          [ "id", `String "chatcmpl-2"
                          ; "object", `String "chat.completion"
                          ; "model", `String "anthropic/claude-sonnet-5"
                          ; ( "choices"
                            , `List
                                [ `Assoc
                                    [ "index", `Int 0
                                    ; ( "message"
                                      , `Assoc
                                          [ "role", `String "assistant"
                                          ; "content", `String challenge_json
                                          ] )
                                    ; "finish_reason", `String "stop"
                                    ]
                                ] )
                          ]
                    in
                    200, "OK", Yojson.Safe.to_string json)
                in
                let response =
                  Printf.sprintf
                    "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s"
                    status
                    reason
                    (String.length resp_body)
                    resp_body
                in
                Eio.Flow.copy_string response flow;
                (try Eio.Flow.shutdown flow `Send with
                 | Eio.Io _ | Unix.Unix_error _ -> ()))
            done);
          let port =
            match Eio.Net.listening_addr listening with
            | `Tcp (_, port) -> port
            | `Unix _ -> Alcotest.fail "expected TCP listening port"
          in
          let http_toml =
            Printf.sprintf
              {|[runtime]
default = "main"

[runtime.orders.main]
steps = [{ service = "openrouter", model = "anthropic/claude-sonnet-5" }]

[providers.openrouter]
display-name = "OpenRouter"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d/v1"

[providers.openrouter.credentials]
type = "inline"
value = "sk-operator-http-must-not-leak"

[providers.openrouter.headers]
x-operator-secret = "op-header-must-not-leak"

[providers.local]
display-name = "Local server"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"

[runtime.services.openrouter.models."anthropic/claude-sonnet-5"]
max-context = 200000
tools-support = false

[runtime.services.openrouter.models."anthropic/claude-sonnet-5-high"]
max-context = 200000
tools-support = true

[runtime.services.openrouter.models."house/toolless"]
max-context = 200000
tools-support = false
|}
              port
          in
          Out_channel.with_open_bin
            (Server_runtime_setup_actions.config_path ~base_path)
            (fun out -> output_string out http_toml);
          let integrations = Server_person_integrations.of_config (match Runtime_toml.parse_string http_toml with Ok c -> c | Error _ -> Alcotest.fail "bad http_toml") in
          Alcotest.(check (list (pair string (pair bool bool))))
            "HTTP integrations expose connect=[key] only and keep local excluded"
            [ "openrouter", (false, true) ]
            (List.map
               (fun (i : Server_person_integrations.integration) ->
                  i.integration_id, (i.takes_login, i.takes_key))
               integrations);
          let toolless = "house/toolless" in
          Alcotest.(check (list bool))
            "the model the check below passes with is offered, whatever the file says of its tools, \
             and not the one it refuses for calling none"
            [ true; false ]
            (List.map
               (fun model ->
                  List.exists
                    (fun (i : Server_person_integrations.integration) ->
                      List.exists
                        (fun (offered : Server_person_integrations.model) ->
                          String.equal offered.model model)
                        i.models)
                    integrations)
               [ "anthropic/claude-sonnet-5"; toolless ]);
          let reg_reply =
            Server_key_account.register
              ~person:dave.person
              ~base_path
              ~body:(Yojson.Safe.to_string (`Assoc [ "integration_id", `String "openrouter"; "key", `String "sk-person-http-key-1" ]))
          in
          Alcotest.(check int) ("register HTTP key: " ^ reg_reply.R.body) 200 (R.status_code reg_reply.R.status);
          let http_account_id =
            match Yojson.Safe.from_string reg_reply.R.body with
            | `Assoc fields ->
              (match List.assoc_opt "provider_account_id" fields with
               | Some (`String id) -> id
               | _ -> Alcotest.fail "missing provider_account_id")
            | _ -> Alcotest.fail "invalid registration response"
          in
          let dave_root = Layout.person_runtime_root ~base_path ~namespace:dave.person.namespace in
          Alcotest.(check (result bool string))
            "HTTP account has no Claude_home"
            (Ok false)
            (Layout.home ~runtime_root:dave_root Layout.Claude_home ~account_id:http_account_id
             |> Result.map Sys.file_exists);
          Eio_context.set_env env;
          Eio_context.set_clock (Eio.Stdenv.clock env);
          let run_verify body_str =
            let out = Buffer.create 1024 in
            let conn =
              Httpun.Server_connection.create (fun reqd ->
                Login.verify
                  ~person:dave.person
                  ~base_path
                  ~body:body_str
                  (Httpun.Reqd.request reqd)
                  (Http_reqd.of_httpun reqd))
            in
            let raw =
              Printf.sprintf
                "POST %s HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: %d\r\n\r\n%s"
                Auth_preview.verify_path
                (String.length body_str)
                body_str
            in
            let input = Bigstringaf.of_string ~off:0 ~len:(String.length raw) raw in
            ignore (Httpun.Server_connection.read_eof conn input ~off:0 ~len:(Bigstringaf.length input));
            let rec drain () =
              match Httpun.Server_connection.next_write_operation conn with
              | `Write iovecs ->
                let written =
                  List.fold_left
                    (fun total (iov : Bigstringaf.t Httpun.IOVec.t) ->
                      Buffer.add_string out (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
                      total + iov.len)
                    0
                    iovecs
                in
                Httpun.Server_connection.report_write_result conn (`Ok written);
                drain ()
              | `Yield | `Close (_ : int) -> ()
            in
            drain ();
            let resp_text = Buffer.contents out in
            match String.index_opt resp_text '\n' with
            | None -> Alcotest.failf "malformed verify HTTP response: %S" resp_text
            | Some _ ->
              let body_start =
                let sep = "\r\n\r\n" in
                let rec find i =
                  if i + 4 > String.length resp_text then Alcotest.fail "no body separator"
                  else if String.sub resp_text i 4 = sep then i + 4
                  else find (i + 1)
                in
                find 0
              in
              let json_str = String.sub resp_text body_start (String.length resp_text - body_start) in
              Yojson.Safe.from_string json_str
          in
          let asks model effort =
            Yojson.Safe.to_string
              (`Assoc
                  [ "provider_account_id", `String http_account_id
                  ; "model", `String model
                  ; "effort", effort
                  ; "thinking", `Null
                  ])
          in
          let recorded () =
            Authz_runtime_state.owned_by (Z.snapshot zone).Z.state.Authz_state.runtimes dave.person.user_id
            |> List.filter_map (fun ((_ : Runtime_id.t), (runtime : Authz_runtime_state.runtime)) ->
              if String.equal (Provider_account_id.to_string runtime.provider_account_id) http_account_id
              then Some runtime.asked
              else None)
          in
          let unasked label body is_refusal =
            let calls = List.length !observed_requests and before = recorded () in
            Alcotest.(check bool) label true (is_refusal (run_verify body));
            Alcotest.(check int) (label ^ ": the account is not called") calls (List.length !observed_requests);
            Alcotest.(check bool) (label ^ ": nothing is recorded") true (recorded () = before)
          in
          let refused_unasked label body =
            unasked label body (function
              | `Assoc fields -> List.mem_assoc "error" fields
              | _ -> Alcotest.fail "expected assoc verify response")
          in
          refused_unasked
            "an effort the model does not take"
            (asks "anthropic/claude-sonnet-5" (`String "ultra"));
          unasked "a model that calls no tool" (asks toolless `Null) (fun answer ->
            Yojson.Safe.Util.(answer |> member "verification" |> member "failure" |> member "code")
            = `String "tools_not_declared");
          let verify_body = asks "anthropic/claude-sonnet-5" (`String "high") in
          let check_request answer =
            let module Verification = Runtime_verification_account in
            let expected = Verification.request_of_json (Yojson.Safe.from_string verify_body) in
            let actual = Verification.request_of_json (Yojson.Safe.Util.member "request" answer) in
            Alcotest.(check bool) "the check identifies the account and all model choices" true
              (Result.is_ok expected && expected = actual)
          in
          let v401 = run_verify verify_body in
          check_request v401;
          (match v401 with
           | `Assoc fields ->
             (match List.assoc_opt "verification" fields, List.assoc_opt "runtime" fields with
              | Some (`Assoc verif), Some `Null ->
                Alcotest.(check bool) "401 verification status=failed" true (List.assoc_opt "status" verif = Some (`String "failed"));
                (match List.assoc_opt "failure" verif with
                 | Some (`Assoc f) ->
                   Alcotest.(check bool)
                     "401 failure code is key_refused"
                     true
                     (List.assoc_opt "code" f = Some (`String "key_refused"))
                 | _ -> Alcotest.failf "missing failure object in %S" (Yojson.Safe.to_string v401))
              | _ -> Alcotest.failf "expected failed verification + null runtime in %S" (Yojson.Safe.to_string v401))
           | _ -> Alcotest.fail "expected assoc verify response");
          (match !observed_requests with
           | (hdrs, _) :: _ ->
             Alcotest.(check (option string))
               "401 request carried person key 1"
               (Some "Bearer sk-person-http-key-1")
               (List.assoc_opt "authorization" hdrs);
             Alcotest.(check (option string))
               "operator header stripped from request"
               None
               (List.assoc_opt "x-operator-secret" hdrs)
           | [] -> Alcotest.fail "expected loopback HTTP request on 401 verify");
          reply_status := 200;
          observed_requests := [];
          let v200 = run_verify verify_body in
          check_request v200;
          (match v200 with
           | `Assoc fields ->
             (match List.assoc_opt "verification" fields, List.assoc_opt "runtime" fields with
              | Some (`Assoc verif), Some (`Assoc rt) ->
                Alcotest.(check bool) "200 verification status=verified" true (List.assoc_opt "status" verif = Some (`String "verified"));
                Alcotest.(check bool) "first pass records runtime=made" true (List.assoc_opt "record" rt = Some (`String "made"))
              | _ -> Alcotest.failf "expected passed verification + made runtime in %S" (Yojson.Safe.to_string v200))
           | _ -> Alcotest.fail "expected assoc verify response");
          Alcotest.(check bool)
            "the record says what the person asked"
            true
            (match recorded () with
             | [ asked ] ->
               Authz_runtime_event.equal_asked
                 asked
                 { model = "anthropic/claude-sonnet-5"
                 ; effort = Some Llm_provider.Reasoning_effort.High
                 ; thinking = None
                 }
             | [] | _ :: _ :: _ -> false);
          refused_unasked
            "another question that spells the same id"
            (asks "anthropic/claude-sonnet-5-high" `Null);
          let rep_reply =
            Server_key_account.replace
              ~person:dave.person
              ~base_path
              ~provider_account_id:http_account_id
              ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String "sk-person-http-key-2" ]))
          in
          Alcotest.(check int) ("rotate HTTP key: " ^ rep_reply.R.body) 200 (R.status_code rep_reply.R.status);
          observed_requests := [];
          let v200_rot = run_verify verify_body in
          check_request v200_rot;
          (match v200_rot with
           | `Assoc fields ->
             (match List.assoc_opt "verification" fields, List.assoc_opt "runtime" fields with
              | Some (`Assoc verif), Some (`Assoc rt) ->
                Alcotest.(check bool) "rotated verification status=verified" true (List.assoc_opt "status" verif = Some (`String "verified"));
                Alcotest.(check bool) "rotated verify records runtime=existing" true (List.assoc_opt "record" rt = Some (`String "existing"))
              | _ -> Alcotest.failf "expected existing runtime after rotation in %S" (Yojson.Safe.to_string v200_rot))
           | _ -> Alcotest.fail "expected assoc verify response");
          Alcotest.(check bool)
            "all requests after rotation carried rotated person key"
            true
            (!observed_requests <> []
             && List.for_all
                  (fun (hdrs, _) ->
                     List.assoc_opt "authorization" hdrs = Some "Bearer sk-person-http-key-2"
                     && List.assoc_opt "x-operator-secret" hdrs = None)
                  !observed_requests);
          let rem_reply =
            Server_key_account.remove ~person:dave.person ~base_path ~provider_account_id:http_account_id
          in
          Alcotest.(check int) ("remove HTTP key: " ^ rem_reply.R.body) 200 (R.status_code rem_reply.R.status))))
;;

let () =
  Alcotest.run
    "server_preview_keeper_turn"
    [ "turn", [ Alcotest.test_case "a turn of a person's Keeper" `Quick test_turn ] ]
;;
