(** A Keeper's turn offering, and its calls, when it holds several accounts
    of one service.

    The RFC's second layer, checked against the real files under a temp base
    path and a recorded MCP server:

    - the offering: one account is offered as the service lists it; several
      are offered once per tool with a required [account] argument, and a
      tool that cannot carry that argument is reported rather than offered;
    - the call: the named account's token goes out, the [account] argument
      does not, and a call that names no usable account sends nothing;
    - the approval: a call to any account but default records it, so a rule
      for one account never matches another's call. *)

open Alcotest

module Gate = Masc.Keeper_identity_gate
module Identity_tools = Masc.Keeper_identity_tools
module Mode = Masc.Keeper_gate_mode
module Queue = Masc.Keeper_approval_queue
module Projection = Masc.Keeper_secret_projection
module Provider = Keeper_oauth_provider
module Account = Keeper_oauth_account
module Pending = Keeper_oauth_pending

let check = Alcotest.check
let keeper_name = "account-calls-fixture"
let provider_id = "slack"

let account name =
  match Account.of_string name with
  | Ok account -> account
  | Error problem -> Alcotest.failf "%S is not an account name: %s" name problem
;;

let work () = account "work"

let provider ?(id = provider_id) () =
  match Keeper_oauth_declarations.find id with
  | Some (Keeper_oauth_declarations.Declared provider) -> provider
  | Some (Keeper_oauth_declarations.Unreadable { problem; _ }) ->
    Alcotest.failf "the %s declaration does not read: %s" id problem
  | None -> Alcotest.failf "no provider is declared as %s" id
;;

let temp_base () =
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-account-calls-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir path 0o700;
  path
;;

let query_schema =
  `Assoc
    [ "type", `String "object"
    ; "properties", `Assoc [ "query", `Assoc [ "type", `String "string" ] ]
    ; "required", `List [ `String "query" ]
    ]
;;

let tool ?(input_schema = query_schema) name =
  { Mcp_client.name; output = Mcp_output_contract.empty; description = "does " ^ name; input_schema; read_only = Some true }
;;

let save_catalog ?(service = provider_id) ?(discovered_at = 0.) ~base_path ~account tools =
  let provider = provider ~id:service () in
  let attachment =
    Pending.capture_attachment (Pending.for_base_path base_path) ~keeper:keeper_name
      ~provider_id:service ~account
  in
  match Pending.begin_catalog attachment with
  | None -> Alcotest.fail "the catalog publication was superseded"
  | Some publication ->
    (match
       Identity_tools.save ~publication
         { Identity_tools.provider_id = service
         ; provider_label = provider.Provider.label
         ; discovered_at
         ; tools
         }
     with
     | Pending.Published () -> ()
     | Pending.Publication_superseded -> Alcotest.fail "the catalog was superseded"
     | Pending.Publication_failed problem -> Alcotest.failf "saving failed: %s" problem)
;;

let token_of ?(service = provider_id) account =
  Printf.sprintf "token-%s-%s" service (Account.to_string account)
;;

let project_token ?(service = provider_id) ~base_path account =
  match
    Projection.set_env_entry ~base_path ~keeper_name ~scope:Projection.Keeper_secret
      ~name:(Provider.places (provider ~id:service ()) ~account).Provider.token_env
      ~value:(token_of ~service account)
  with
  | Ok () -> ()
  | Error problem -> Alcotest.failf "projecting a token failed: %s" problem
;;

let offering ~base_path = Identity_tools.for_turn ~base_path ~keeper_name

let offered_named ~base_path name =
  match
    List.find_opt
      (fun (offered : Identity_tools.offered_tool) ->
        String.equal offered.Identity_tools.schema.Agent_core.Types.name name)
      (offering ~base_path).Identity_tools.offered
  with
  | Some offered -> offered
  | None -> Alcotest.failf "%s was not offered" name
;;

(* The one tool [service] offers, found by its declaration rather than by the
   name the model is given. *)
let offered_by ~base_path service =
  match
    List.filter
      (fun (offered : Identity_tools.offered_tool) ->
        String.equal offered.Identity_tools.provider.Provider.id service)
      (offering ~base_path).Identity_tools.offered
  with
  | [ offered ] -> offered
  | offered -> Alcotest.failf "%s offers %d tools, not one" service (List.length offered)
;;

(* Atlassian and every service of the Google group, read from the shipped
   declarations so a Google service added later is covered too. *)
let google_and_atlassian () =
  let google =
    List.filter_map
      (function
        | Keeper_oauth_declarations.Declared provider
          when String.equal provider.Provider.client_group "google" ->
          Some provider.Provider.id
        | Keeper_oauth_declarations.Declared _ -> None
        | Keeper_oauth_declarations.Unreadable { id; problem } ->
          Alcotest.failf "the %s declaration does not read: %s" id problem)
      (Keeper_oauth_declarations.all ())
  in
  if google = [] then Alcotest.fail "no shipped declaration is in the google client group";
  "atlassian" :: google
;;

let member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

let account_names = List.map Account.to_string

(* ---- the offering ---- *)

let test_one_other_account_is_offered_as_listed () =
  let base_path = temp_base () in
  let work = work () in
  save_catalog ~base_path ~account:work [ tool "search_messages" ];
  let offered = offered_named ~base_path "slack_search_messages" in
  check bool "the calls go to the one account there is" true
    (match offered.Identity_tools.account_choice with
     | Identity_tools.Only only -> Account.equal only work
     | Identity_tools.Named_by_call _ -> false);
  check bool "and the model sees the service's own schema" true
    (offered.Identity_tools.schema.Agent_core.Types.input_schema = Some query_schema)
;;

let test_several_accounts_add_one_account_argument () =
  let base_path = temp_base () in
  let work = work () in
  save_catalog ~base_path ~account:Account.default
    [ tool "search_messages"; tool "post_message" ];
  save_catalog ~base_path ~account:work [ tool "search_messages" ];
  let offered = (offering ~base_path).Identity_tools.offered in
  check (list string) "each tool is offered once"
    [ "slack_search_messages"; "slack_post_message" ]
    (List.map
       (fun (offered : Identity_tools.offered_tool) ->
         offered.Identity_tools.schema.Agent_core.Types.name)
       offered);
  let choice name =
    match (offered_named ~base_path name).Identity_tools.account_choice with
    | Identity_tools.Named_by_call (first, rest) -> account_names (first :: rest)
    | Identity_tools.Only _ -> Alcotest.failf "%s takes no account argument" name
  in
  check (list string) "a tool both accounts list names both" [ "default"; "work" ]
    (choice "slack_search_messages");
  check (list string) "a tool one account lists names that one" [ "default" ]
    (choice "slack_post_message");
  let schema =
    match
      (offered_named ~base_path "slack_search_messages").Identity_tools.schema
        .Agent_core.Types.input_schema
    with
    | Some schema -> schema
    | None -> Alcotest.fail "the offered tool carries no input schema"
  in
  let enum =
    match Option.bind (member "properties" schema) (member "account") with
    | Some property ->
      (match member "enum" property with
       | Some (`List names) -> List.map Yojson.Safe.to_string names
       | _ -> [])
    | None -> []
  in
  check (list string) "the model schema lists the accounts" [ {|"default"|}; {|"work"|} ] enum;
  check (list string) "and requires one after the service's own"
    [ "query"; "account" ]
    (match member "required" schema with
     | Some (`List required) -> List.map Yojson.Safe.Util.to_string required
     | _ -> []);
  check bool "the service's own argument is still offered" true
    (Option.bind (member "properties" schema) (member "query")
     = Some (`Assoc [ "type", `String "string" ]));
  check bool "the remote schema is kept as the service listed it" true
    ((offered_named ~base_path "slack_search_messages").Identity_tools.remote_input_schema
     = query_schema)
;;

let unusable_names ~base_path = List.map fst (offering ~base_path).Identity_tools.unusable

let test_a_tool_that_takes_account_is_not_offered () =
  let base_path = temp_base () in
  let takes_account =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "account", `Assoc [ "type", `String "string" ] ]
      ]
  in
  save_catalog ~base_path ~account:Account.default [ tool ~input_schema:takes_account "whoami" ];
  save_catalog ~base_path ~account:(work ()) [ tool ~input_schema:takes_account "whoami" ];
  check bool "it is reported" true (List.mem "slack_whoami" (unusable_names ~base_path));
  check bool "and not offered" false
    (List.exists
       (fun (offered : Identity_tools.offered_tool) ->
         String.equal offered.Identity_tools.schema.Agent_core.Types.name "slack_whoami")
       (offering ~base_path).Identity_tools.offered)
;;

(* A service that changed a tool is listed anew by one account first. The
   tool stays offered to both, as the newer list has it. *)
let test_a_tool_whose_schema_differs_is_offered_as_last_listed () =
  let base_path = temp_base () in
  let newer = `Assoc [ "type", `String "object" ] in
  save_catalog ~base_path ~discovered_at:1. ~account:Account.default [ tool "search_messages" ];
  save_catalog ~base_path ~discovered_at:2. ~account:(work ())
    [ tool ~input_schema:newer "search_messages" ];
  let offered = offered_named ~base_path "slack_search_messages" in
  check bool "the newer schema is offered" true
    (offered.Identity_tools.remote_input_schema = newer);
  check (list string) "to both accounts" [ "default"; "work" ]
    (account_names (Identity_tools.choice_accounts offered.Identity_tools.account_choice));
  check (list string) "and nothing is unusable" [] (unusable_names ~base_path)
;;

(* Two accounts with one catalog unreadable: the tool still asks which
   account, so a call meant for the unreadable one is not sent to the other. *)
let test_one_unreadable_catalog_of_two_still_asks_for_an_account () =
  let base_path = temp_base () in
  let work = work () in
  save_catalog ~base_path ~account:Account.default [ tool "search_messages" ];
  save_catalog ~base_path ~account:work [ tool "search_messages" ];
  Out_channel.with_open_bin
    (Identity_tools.catalog_path ~base_path ~keeper_name ~provider_id ~account:Account.default)
    (fun channel -> Out_channel.output_string channel "{ not json");
  check bool "the account is still named by the call" true
    (match (offered_named ~base_path "slack_search_messages").Identity_tools.account_choice with
     | Identity_tools.Named_by_call (only, []) -> Account.equal only work
     | Identity_tools.Named_by_call _ | Identity_tools.Only _ -> false);
  check (list string) "and the unreadable one is reported" [ "slack" ] (unusable_names ~base_path)
;;

(* ---- the call ---- *)

let allow_external ~base_path =
  match
    Mode.set_external (Masc.Workspace.default_config base_path) ~actor:"account-calls-test"
      Mode.Always_allow
  with
  | Ok _ -> ()
  | Error message -> Alcotest.failf "could not open the external lane: %s" message
;;

let install_queue ~base_path =
  match Queue.install_persistence ~base_path with
  | Ok _ -> ()
  | Error error -> Alcotest.fail (Masc.Keeper_approval_queue_result.install_error_to_string error)
;;

let meta () =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String keeper_name ]) with
  | Ok meta -> meta
  | Error detail -> Alcotest.failf "meta fixture rejected: %s" detail
;;

let invocation () =
  Agent_core.Tool_contract.Invocation.create ~tool_use_id:"account-call-fixture" ~turn:1
    ~completion:Agent_core.Tool_contract.Continue_after_success
    ~schedule:
      { planned_index = 0
      ; batch_index = 0
      ; batch_size = 1
      ; execution_mode = Agent_core.Tool_contract.Serial
      }
;;

type sent_call = {
  authorization : string option;
  remote_name : Yojson.Safe.t option;
  arguments : Yojson.Safe.t option;
}

(* An MCP server that lists [tools] and records what each tools/call carried.
   Nothing here reaches a network. *)
let recording_server ?(answer = fun ~url:_ _ -> "ok") tools =
  let calls = ref [] in
  let post ~url ~headers ~body =
    let request = Yojson.Safe.from_string body in
    let id = Option.value (member "id" request) ~default:`Null in
    let reply result =
      Ok
        { Masc_http_client.status = 200
        ; headers = [ "content-type", "application/json" ]
        ; body =
            Yojson.Safe.to_string
              (`Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", result ])
        }
    in
    match member "method" request with
    | Some (`String "initialize") ->
      reply
        (`Assoc
          [ "protocolVersion", `String Mcp_transport_protocol.default_protocol_version
          ; "capabilities", `Assoc []
          ])
    | Some (`String "tools/list") ->
      reply
        (`Assoc
          [ ( "tools"
            , `List
                (List.map
                   (fun (tool : Mcp_client.tool) ->
                     `Assoc
                       [ "name", `String tool.Mcp_client.name
                       ; "description", `String tool.Mcp_client.description
                       ; "inputSchema", tool.Mcp_client.input_schema
                       ; "annotations", `Assoc [ "readOnlyHint", `Bool true ]
                       ])
                   tools) )
          ])
    | Some (`String "tools/call") ->
      let authorization =
        List.find_map
          (fun (name, value) ->
            if String.equal (String.lowercase_ascii name) "authorization" then Some value
            else None)
          headers
      in
      let call =
        { authorization
        ; remote_name = Option.bind (member "params" request) (member "name")
        ; arguments = Option.bind (member "params" request) (member "arguments") } in
      calls := call :: !calls;
      let text = answer ~url call in
      reply
        (`Assoc
          [ "content", `List [ `Assoc [ "type", `String "text"; "text", `String text ] ]
          ; "isError", `Bool false
          ])
    | Some _ | None ->
      Ok
        { Masc_http_client.status = 200
        ; headers = [ "content-type", "application/json" ]
        ; body =
            Yojson.Safe.to_string
              (`Assoc
                [ "jsonrpc", `String "2.0"
                ; "id", id
                ; "error", `Assoc [ "code", `Int (-32601); "message", `String "not found" ]
                ])
        }
  in
  post, calls
;;

let never _ = Alcotest.fail "renewal reached the network when it should not have"

let transports_of_post send =
  let post : Mcp_client.post = { deadline_s = 60.; send = (fun ~deadline:_ -> send) } in
  { Identity_tools.mcp_post = post
  ; token_post = (fun ~url:_ ~headers:_ ~body:_ -> never ())
  ; discover = (fun ~mcp_url:_ -> never ())
  ; endpoint_post = never
  }
;;

let execute ~base_path ~post offered arguments =
  let tool =
    Gate.agent_tool ~transports:(transports_of_post post)
      ~config:(Masc.Workspace.default_config base_path) ~meta:(meta ())
      ~inline_ceiling_bytes:(fun () -> Common.max_tool_result_wire_bytes) offered
  in
  Agent_core.Base.Tool.execute ~invocation:(invocation ()) tool arguments
;;

let test_slack_search_and_file_call () =
  let base_path = temp_base () in
  let work = work () in
  let file = tool ~input_schema:(`Assoc
    [ "type", `String "object"
    ; "properties", `Assoc [ "file_id", `Assoc [ "type", `String "string" ] ]
    ; "required", `List [`String "file_id"] ]) "slack_read_file" in
  let thread = tool ~input_schema:(`Assoc
    [ "type", `String "object"
    ; "properties", `Assoc (List.map (fun key -> key, `Assoc ["type", `String "string"])
        ["channel_id"; "message_ts"])
    ; "required", `List [`String "channel_id"; `String "message_ts"] ]) "slack_read_thread" in
  let tools = [tool "slack_search_public"; thread; file; tool "slack_get_file_upload_url";
               tool "slack_send_message"; tool "slack_read_unlisted"] in
  save_catalog ~base_path ~account:Account.default [file];
  save_catalog ~base_path ~account:work tools;
  let offered = (offering ~base_path).offered in
  let identity_tool_index = Masc.Keeper_identity_tool_index.of_tools ~descriptors:[] offered in
  let effect_of tool_name = Masc.Keeper_tool_approval_policy.undescribed_effect
      ~identity_tool_index ~tool_name in
  let open Outside_text_laws in
  check bool "search sends a query" true (effect_of "slack_slack_search_public" = Sends_to_network);
  check bool "the file read sends a query" true (effect_of "slack_slack_read_file" = Sends_to_network);
  List.iter (fun name -> check bool name true (effect_of name = Writes_outside))
    ["slack_slack_send_message"; "slack_slack_get_file_upload_url";
     "slack_slack_read_unlisted"; "slack_slack_search_public_and_private"];
  allow_external ~base_path;
  project_token ~base_path work;
  (* Synthetic MCP text results supply the coordinates for the next call.
     The client itself must not depend on a particular search-result layout. *)
  let answer ~url call =
    check string "same official endpoint" "https://mcp.slack.com/mcp" url;
    check (option string) "selected login" (Some ("Bearer " ^ token_of work)) call.authorization;
    let expect fields =
      check bool "only service arguments cross the wire" true
        (Option.equal Yojson.Safe.equal call.arguments (Some (`Assoc fields))) in
    match call.remote_name with
    | Some (`String "slack_search_public") ->
      expect ["query", `String "in:ops costs"];
      {|{"channel_id":"C7","message_ts":"1700000000.000420"}|}
    | Some (`String "slack_read_thread") ->
      expect ["channel_id", `String "C7"; "message_ts", `String "1700000000.000420"];
      {|{"files":[{"id":"F42"}]}|}
    | Some (`String "slack_read_file") ->
      expect ["file_id", `String "F42"];
      "region,cost\n서울,25\n"
    | _ -> Alcotest.fail "unexpected Slack operation"
  in
  let post, calls = recording_server ~answer tools in
  let read name fields =
    let offered = offered_named ~base_path name in
    match execute ~base_path ~post offered (`Assoc (("account", `String "work") :: fields)) with
    | Ok result -> result.Agent_core.Types.content
    | Error err -> Alcotest.fail err.Agent_core.Types.message
  in
  let module J = Yojson.Safe.Util in
  let found = read "slack_slack_search_public" ["query", `String "in:ops costs"]
    |> Yojson.Safe.from_string in
  let reply = read "slack_slack_read_thread"
      ["channel_id", J.member "channel_id" found; "message_ts", J.member "message_ts" found]
    |> Yojson.Safe.from_string in
  let file_id = J.(reply |> member "files" |> index 0 |> member "id") in
  check string "file contents reach the Keeper" "region,cost\n서울,25\n"
    (read "slack_slack_read_file" ["file_id", file_id]);
  check int "one search, one thread and one file" 3 (List.length !calls)
;;

let two_accounts ~base_path =
  let work = work () in
  save_catalog ~base_path ~account:Account.default [ tool "search_messages" ];
  save_catalog ~base_path ~account:work [ tool "search_messages" ];
  project_token ~base_path Account.default;
  project_token ~base_path work;
  work
;;

let test_a_call_carries_the_named_accounts_token_and_not_the_argument () =
  let base_path = temp_base () in
  allow_external ~base_path;
  let work = two_accounts ~base_path in
  let post, calls = recording_server [ tool "search_messages" ] in
  let offered = offered_named ~base_path "slack_search_messages" in
  (match
     execute ~base_path ~post offered
       (`Assoc [ "query", `String "standup"; "account", `String "work" ])
   with
   | Ok _ -> ()
   | Error err -> Alcotest.failf "the call failed: %s" err.Agent_core.Types.message);
  match !calls with
  | [ call ] ->
    check (option string) "the work account's token went out"
      (Some ("Bearer " ^ token_of work)) call.authorization;
    check bool "the service got its own arguments and no account" true
      (call.arguments = Some (`Assoc [ "query", `String "standup" ]))
  | calls -> Alcotest.failf "expected one tools/call, got %d" (List.length calls)
;;

let test_a_call_that_names_no_usable_account_sends_nothing () =
  let base_path = temp_base () in
  allow_external ~base_path;
  ignore (two_accounts ~base_path);
  let post, calls = recording_server [ tool "search_messages" ] in
  let offered = offered_named ~base_path "slack_search_messages" in
  List.iter
    (fun (why, arguments) ->
      match execute ~base_path ~post offered arguments with
      | Ok output ->
        Alcotest.failf "%s ran: %s" why output.Agent_core.Types.content
      | Error err ->
        check bool (why ^ " can be corrected") true err.Agent_core.Types.recoverable)
    [ "no account", `Assoc [ "query", `String "standup" ]
    ; "an account it does not hold", `Assoc [ "query", `String "x"; "account", `String "home" ]
    ; "a number", `Assoc [ "query", `String "x"; "account", `Int 1 ]
    ];
  check int "nothing was sent" 0 (List.length !calls)
;;

(* One account left after another was detached: a model that saw both in an
   earlier turn may still name one. Naming the one there is goes out without
   the argument; naming the detached one is refused, not sent as this one. *)
let test_a_lone_account_refuses_a_call_naming_another () =
  let base_path = temp_base () in
  allow_external ~base_path;
  let work = work () in
  save_catalog ~base_path ~account:work [ tool "search_messages" ];
  project_token ~base_path work;
  let post, calls = recording_server [ tool "search_messages" ] in
  let offered = offered_named ~base_path "slack_search_messages" in
  (match
     execute ~base_path ~post offered
       (`Assoc [ "query", `String "standup"; "account", `String "default" ])
   with
   | Ok output -> Alcotest.failf "a call naming default ran: %s" output.Agent_core.Types.content
   | Error err -> check bool "it can be corrected" true err.Agent_core.Types.recoverable);
  check int "nothing was sent for it" 0 (List.length !calls);
  (match
     execute ~base_path ~post offered
       (`Assoc [ "query", `String "standup"; "account", `String "work" ])
   with
   | Ok _ -> ()
   | Error err -> Alcotest.failf "a call naming work failed: %s" err.Agent_core.Types.message);
  match !calls with
  | [ call ] ->
    check bool "the service got its own arguments and no account" true
      (call.arguments = Some (`Assoc [ "query", `String "standup" ]))
  | calls -> Alcotest.failf "expected one tools/call, got %d" (List.length calls)
;;

(* One Keeper holding two accounts of Slack, Atlassian and every Google
   service at once. Each token names its service and account, so a call that
   took another account's or another service's credential shows here. *)
let test_every_service_goes_out_as_the_named_account () =
  let base_path = temp_base () in
  allow_external ~base_path;
  let accounts = [ Account.default; work () ] in
  let services = provider_id :: google_and_atlassian () in
  List.iter
    (fun service ->
      List.iter
        (fun account ->
          save_catalog ~service ~base_path ~account [ tool "search_messages" ];
          project_token ~service ~base_path account)
        accounts)
    services;
  List.iter
    (fun service ->
      let says what = Printf.sprintf "%s: %s" service what in
      let offered = offered_by ~base_path service in
      let post, calls = recording_server [ tool "search_messages" ] in
      let urls = ref [] in
      let post ~url ~headers ~body =
        urls := url :: !urls;
        post ~url ~headers ~body
      in
      List.iter
        (fun account ->
          calls := [];
          let name = Account.to_string account in
          (match
             execute ~base_path ~post offered
               (`Assoc [ "query", `String "standup"; "account", `String name ])
           with
           | Ok _ -> ()
           | Error err ->
             Alcotest.failf "%s as %s failed: %s" service name err.Agent_core.Types.message);
          match !calls with
          | [ call ] ->
            check (option string) (says ("the token of " ^ name))
              (Some ("Bearer " ^ token_of ~service account)) call.authorization;
            check bool (says "its own arguments and no account") true
              (call.arguments = Some (`Assoc [ "query", `String "standup" ]))
          | calls ->
            Alcotest.failf "%s as %s: expected one tools/call, got %d" service name
              (List.length calls))
        accounts;
      check (list string) (says "only its own server was reached")
        [ (provider ~id:service ()).Provider.mcp_url ]
        (List.sort_uniq String.compare !urls);
      calls := [];
      (match execute ~base_path ~post offered (`Assoc [ "query", `String "standup" ]) with
       | Ok _ -> Alcotest.failf "%s: a call naming no account ran" service
       | Error err ->
         check bool (says "a missing account can be corrected") true
           err.Agent_core.Types.recoverable);
      check int (says "and nothing was sent for it") 0 (List.length !calls))
    services
;;

(* ---- the approval ---- *)

let pending_inputs ~base_path =
  match Queue.list_pending_dashboard_json_for_workspace ~base_path with
  | Ok items -> Yojson.Safe.to_string (`List items)
  | Error error ->
    Alcotest.failf "the pending queue did not read: %s"
      (Masc.Keeper_approval_queue_result.storage_error_to_string error)
;;

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.equal (String.sub haystack i n) needle || scan (i + 1)) in
  n = 0 || scan 0
;;

(* The default account's input is the one it had before accounts existed,
   so rules already granted still match it; any other account's carries
   its name, so neither matches the other's call. *)
let test_an_approval_input_names_any_account_but_default () =
  let provider = provider () in
  let input account =
    Gate.gate_input ~provider ~account ~remote_name:"search_messages"
      ~arguments:(`Assoc [ "query", `String "standup" ])
      ~input_schema:query_schema ~read_only:(Some true)
  in
  check bool "the default account's input has no account" true
    (member "account" (input Account.default) = None);
  check bool "work's names it" true (member "account" (input (work ())) = Some (`String "work"));
  check bool "so the two never match" false (input Account.default = input (work ()));
  match Gate.replay_of_gate_input (input (work ())) with
  | Error problem -> Alcotest.failf "the input did not decode: %s" problem
  | Ok call ->
    check string "a replay reaches the recorded account" "work"
      (Account.to_string call.Gate.account);
    check (option string) "and the approval line says which" (Some "slack/search_messages as work")
      (Gate.call_summary call)
;;

let test_an_approval_input_refuses_a_second_spelling () =
  let provider = provider () in
  let with_account value =
    match
      Gate.gate_input ~provider ~account:Account.default ~remote_name:"search_messages"
        ~arguments:(`Assoc []) ~input_schema:query_schema ~read_only:None
    with
    | `Assoc fields -> `Assoc (fields @ [ "account", value ])
    | _ -> Alcotest.fail "the input is not an object"
  in
  List.iter
    (fun (why, value) ->
      check bool (why ^ " is refused") true
        (Result.is_error (Gate.replay_of_gate_input (with_account value))))
    [ "the default account written out", `String "default"
    ; "a malformed name", `String "Work"
    ; "a number", `Int 1
    ]
;;

(* With the default account detached and work left, the tool is offered as
   work's own, and its deferred call still records work: a rule granted
   while default was there does not match it. *)
let test_a_lone_other_account_still_records_its_name () =
  let base_path = temp_base () in
  install_queue ~base_path;
  let work = work () in
  save_catalog ~base_path ~account:work [ tool "search_messages" ];
  project_token ~base_path work;
  let post, calls = recording_server [ tool "search_messages" ] in
  (match
     execute ~base_path ~post
       (offered_named ~base_path "slack_search_messages")
       (`Assoc [ "query", `String "standup" ])
   with
   | Ok _ -> ()
   | Error err -> Alcotest.failf "a deferral is an answer: %s" err.Agent_core.Types.message);
  check int "nothing was sent before approval" 0 (List.length !calls);
  check bool "the pending input names work" true
    (contains ~needle:{|"account":"work"|} (pending_inputs ~base_path))
;;

(* A call naming work, deferred and approved, then run from the stored
   input: the replay reads the account back from the approval. *)
let approved_call_naming_work ?(service = provider_id) ~base_path () =
  let config = Masc.Workspace.default_config base_path in
  let keeper = meta () in
  (match Masc.Keeper_meta_store.replace_snapshot config keeper with
   | Ok () -> ()
   | Error error -> Alcotest.fail error);
  install_queue ~base_path;
  let work = work () in
  save_catalog ~service ~base_path ~account:Account.default [ tool "search_messages" ];
  save_catalog ~service ~base_path ~account:work [ tool "search_messages" ];
  let unreachable ~url:_ ~headers:_ ~body:_ =
    Alcotest.fail "the service was reached before approval"
  in
  (match
     execute ~base_path ~post:unreachable
       (offered_by ~base_path service)
       (`Assoc [ "query", `String "standup"; "account", `String "work" ])
   with
   | Ok _ -> ()
   | Error err -> Alcotest.failf "a deferral is an answer: %s" err.Agent_core.Types.message);
  let pending =
    match Queue.list_pending_entries_for_workspace ~base_path with
    | Ok [ pending ] -> pending
    | Ok _ -> Alcotest.fail "expected exactly one pending approval"
    | Error error ->
      Alcotest.fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Queue.resolve_with_policy ~base_path ~id:pending.Keeper_approval_queue_rules_types.id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Human_operator ()
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Queue.resolve_error_to_string error));
  let grant =
    match
      Masc.Keeper_gate.cycle_grant_of_resolution
        { Keeper_event_queue.approval_id = pending.id
        ; decision = Keeper_event_queue.Hitl_approved
        ; channel = pending.continuation_channel
        }
    with
    | Some grant -> grant
    | None -> Alcotest.fail "the approval produced no grant"
  in
  let call =
    match Gate.replay_of_gate_input pending.Keeper_approval_queue_rules_types.input with
    | Ok call -> call
    | Error problem -> Alcotest.fail problem
  in
  config, keeper, grant, call
;;

let replay ~post (config, keeper, grant, call) =
  Gate.replay_call_with_outcome ~transports:(transports_of_post post) ~config ~meta:keeper
    ~gate_grant:grant call
;;

let test_an_approved_call_runs_as_the_account_it_recorded () =
  let base_path = temp_base () in
  let approved = approved_call_naming_work ~base_path () in
  project_token ~base_path Account.default;
  project_token ~base_path (work ());
  let post, calls = recording_server [ tool "search_messages" ] in
  let result = replay ~post approved in
  (match result.Masc.Keeper_tool_execution.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Deferred () | Tool_result.Failed _ ->
     Alcotest.failf "the approved call did not run: %s" result.raw_output);
  match !calls with
  | [ call ] ->
    check (option string) "it went as work" (Some ("Bearer " ^ token_of (work ())))
      call.authorization;
    check bool "without the account argument" true
      (call.arguments = Some (`Assoc [ "query", `String "standup" ]))
  | calls -> Alcotest.failf "expected one tools/call, got %d" (List.length calls)
;;

(* Work's login is gone by the time the approval comes; default's is there.
   The replay fails rather than going as default. *)
let test_an_approved_call_is_not_sent_as_another_account () =
  let base_path = temp_base () in
  let approved = approved_call_naming_work ~base_path () in
  project_token ~base_path Account.default;
  let post, calls = recording_server [ tool "search_messages" ] in
  let result = replay ~post approved in
  (match result.Masc.Keeper_tool_execution.disposition with
   | Tool_result.Failed _ -> ()
   | Tool_result.Completed () | Tool_result.Deferred () ->
     Alcotest.failf "the approved call ran without work's token: %s" result.raw_output);
  check int "nothing was sent" 0 (List.length !calls)
;;

let test_every_service_replays_as_the_recorded_account () =
  List.iter
    (fun service ->
      let base_path = temp_base () in
      let approved = approved_call_naming_work ~service ~base_path () in
      project_token ~service ~base_path Account.default;
      project_token ~service ~base_path (work ());
      let post, calls = recording_server [ tool "search_messages" ] in
      let result = replay ~post approved in
      (match result.Masc.Keeper_tool_execution.disposition with
       | Tool_result.Completed () -> ()
       | Tool_result.Deferred () | Tool_result.Failed _ ->
         Alcotest.failf "%s: the approved call did not run: %s" service result.raw_output);
      check (list (option string)) (service ^ ": it went once, as work")
        [ Some ("Bearer " ^ token_of ~service (work ())) ]
        (List.map (fun call -> call.authorization) !calls))
    (google_and_atlassian ())
;;

let () =
  Alcotest.run "keeper_identity_account_calls"
    [ ( "offering",
        [ Alcotest.test_case "one other account is offered as listed" `Quick
            test_one_other_account_is_offered_as_listed;
          Alcotest.test_case "several accounts add one account argument" `Quick
            test_several_accounts_add_one_account_argument;
          Alcotest.test_case "a tool that takes account is not offered" `Quick
            test_a_tool_that_takes_account_is_not_offered;
          Alcotest.test_case "a tool whose schema differs is offered as last listed" `Quick
            test_a_tool_whose_schema_differs_is_offered_as_last_listed;
          Alcotest.test_case "one unreadable catalog of two still asks for an account" `Quick
            test_one_unreadable_catalog_of_two_still_asks_for_an_account
        ] );
      ( "call",
        [ Alcotest.test_case "Slack grants declared reads alone and calls as the chosen user"
            `Quick test_slack_search_and_file_call;
          Alcotest.test_case "a call carries the named account's token and not the argument"
            `Quick test_a_call_carries_the_named_accounts_token_and_not_the_argument;
          Alcotest.test_case "a call that names no usable account sends nothing" `Quick
            test_a_call_that_names_no_usable_account_sends_nothing;
          Alcotest.test_case "a lone account refuses a call naming another" `Quick
            test_a_lone_account_refuses_a_call_naming_another;
          Alcotest.test_case "every Slack, Google and Atlassian service goes out as the named account"
            `Quick test_every_service_goes_out_as_the_named_account
        ] );
      ( "approval",
        [ Alcotest.test_case "an approval input names any account but default" `Quick
            test_an_approval_input_names_any_account_but_default;
          Alcotest.test_case "an approval input refuses a second spelling" `Quick
            test_an_approval_input_refuses_a_second_spelling;
          Alcotest.test_case "a lone other account still records its name" `Quick
            test_a_lone_other_account_still_records_its_name;
          Alcotest.test_case "an approved call runs as the account it recorded" `Quick
            test_an_approved_call_runs_as_the_account_it_recorded;
          Alcotest.test_case "an approved call is not sent as another account" `Quick
            test_an_approved_call_is_not_sent_as_another_account;
          Alcotest.test_case "every Google and Atlassian service replays as the recorded account"
            `Quick test_every_service_replays_as_the_recorded_account
        ] )
    ]
;;
