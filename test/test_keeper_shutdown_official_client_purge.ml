(* The dashboard Keeper purge removes every artifact a same-name successor
   could read as its own, including the facts the stores keep in memory. *)

open Alcotest

module Workspace = Masc.Workspace
module Shutdown = Masc.Keeper_shutdown_types

let keeper_name = "official-purge-keeper"

let runtime_toml ~oauth_source ~account_home:_ ~assignment =
  Printf.sprintf
    {|
[runtime]
default = "main"

[providers.agy]
protocol = "acp"
driver = "antigravity"
command = "/fixture/agy"
args = ["acp"]
credentials = { type = "file", path = "%s" }

[runtime.orders.main]
steps = [{ service = "antigravity", model = "gemini-fixture" }]

[runtime.services.antigravity.models.gemini-fixture]
max-context = 128000

[runtime.assignments]%s
|}
    oauth_source
    assignment
;;

let with_base_path_in_eio f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Eio_main.run @@ fun env ->
  let base_path = Filename.temp_dir "official-client-purge-" "" in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Config_dir_resolver.reset ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      let config = Workspace.default_config base_path in
      let (_ : string) = Workspace.init config ~agent_name:None in
      f env config base_path)
;;

let with_base_path f = with_base_path_in_eio (fun _env -> f)

let write_runtime_toml base_path text =
  let path =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
  in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel text)
;;

let purge config =
  match
    Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
      config
      ~keeper_name
      ~remove_configuration:false
      { Shutdown.requested_name = keeper_name }
  with
  | Ok () -> ()
  | Error detail -> failf "artifact purge: %s" detail
;;

(* The purged Keeper's newest TurnRecord is also held in memory, by its store
   ([Dated_jsonl.read_fact]). The purge removes the store's files itself, so
   it tells the stores, and a same-name successor reads its own files: here
   none. *)
let test_purge_forgets_the_kept_turn_record () =
  with_base_path @@ fun config base_path ->
  let oauth_source = Filename.concat base_path "operator-oauth.json" in
  let account_home = Filename.concat base_path "unused-account" in
  write_runtime_toml
    base_path
    (runtime_toml ~oauth_source ~account_home
       ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main"));
  let store = Masc.Keeper_types_support.keeper_turn_record_store config keeper_name in
  let row = `Assoc [ "row", `Int 1 ] in
  Dated_jsonl.append store row;
  let newest () =
    match Dated_jsonl.read_fact store Dated_jsonl.last_row with
    | Fact_cell.Held (Some (Dated_jsonl.Parsed json)) -> "held " ^ Yojson.Safe.to_string json
    | Fact_cell.Held None -> "held, no row"
    | Fact_cell.Read_and_kept (Some (Dated_jsonl.Parsed json))
    | Fact_cell.Read_not_kept (Some (Dated_jsonl.Parsed json)) ->
      "read " ^ Yojson.Safe.to_string json
    | Fact_cell.Read_and_kept None | Fact_cell.Read_not_kept None -> "read, no row"
    | Fact_cell.Held (Some (Dated_jsonl.Malformed_json _))
    | Fact_cell.Read_and_kept (Some (Dated_jsonl.Malformed_json _))
    | Fact_cell.Read_not_kept (Some (Dated_jsonl.Malformed_json _)) -> "a row that is not JSON"
    | Fact_cell.Read_failed error -> "failed: " ^ Dated_jsonl.read_error_to_string error
  in
  check string "the row is read" ("read " ^ Yojson.Safe.to_string row) (newest ());
  check string "and kept" ("held " ^ Yojson.Safe.to_string row) (newest ());
  purge config;
  check bool "the purge removes the TurnRecord store" false
    (Sys.file_exists (Dated_jsonl.base_dir store));
  check string "and the kept row with it" "read, no row" (newest ())
;;

(* The newest turn's tool audit is held in memory too
   ([Keeper_status_metrics.latest_tool_audit_snapshot_from_files]), and a
   heartbeat row leaves a held audit as it is. A same-name successor that has
   written only a heartbeat has no turn: an audit still held after the purge
   would be the purged Keeper's. *)
let test_purge_forgets_the_kept_tool_audit () =
  with_base_path @@ fun config base_path ->
  let oauth_source = Filename.concat base_path "operator-oauth.json" in
  let account_home = Filename.concat base_path "muse-account" in
  write_runtime_toml
    base_path
    (runtime_toml ~oauth_source ~account_home
       ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main"));
  let turn =
    `Assoc
      (Masc.Keeper_metrics_record.fields Masc.Keeper_metrics_record.Turn
       @ [ "ts", `String "2026-11-19T00:00:01Z"
         ; "channel", `String "turn"
         ; "tool_call_count", `Int 1
         ; "tools_used", `List [ `String "the_purged_keepers_tool" ]
         ])
  in
  let heartbeat =
    `Assoc
      (Masc.Keeper_metrics_record.fields Masc.Keeper_metrics_record.Heartbeat
       @ [ "ts", `String "2026-11-19T00:00:02Z"; "channel", `String "heartbeat" ])
  in
  let tools () =
    match
      Masc.Keeper_status_metrics.latest_tool_audit_snapshot_from_files config ~keeper_name
    with
    | Ok snapshot ->
      Ok
        (Option.map
           (fun (snapshot : Masc.Keeper_status_metrics.tool_audit_snapshot) ->
              snapshot.latest_tool_names)
           snapshot)
    | Error error -> Error (Dated_jsonl.read_error_to_string error)
  in
  let answer = result (option (list string)) string in
  Masc.Keeper_types_support.append_keeper_metrics config keeper_name turn;
  check answer "the turn's tools" (Ok (Some [ "the_purged_keepers_tool" ])) (tools ());
  purge config;
  check bool "the purge removes the metrics store" false
    (Sys.file_exists (Masc.Keeper_types_support.keeper_metrics_dir config keeper_name));
  Masc.Keeper_types_support.append_keeper_metrics config keeper_name heartbeat;
  check answer "the successor has no turn" (Ok None) (tools ())
;;

(* The purge removes the Keeper's store directories with plain [rmdir]. A
   same-name successor in the same process writes into them again: nothing
   remembers that a directory was once made (#53279). *)
let test_a_same_name_successor_writes_after_the_purge () =
  with_base_path @@ fun config base_path ->
  let oauth_source = Filename.concat base_path "operator-oauth.json" in
  let account_home = Filename.concat base_path "muse-account" in
  write_runtime_toml
    base_path
    (runtime_toml ~oauth_source ~account_home
       ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main"));
  let store = Masc.Keeper_types_support.keeper_turn_record_store config keeper_name in
  Dated_jsonl.append store (`Assoc [ "row", `Int 1 ]);
  purge config;
  check bool "the purge removes the TurnRecord store" false
    (Sys.file_exists (Dated_jsonl.base_dir store));
  let successor = Masc.Keeper_types_support.keeper_turn_record_store config keeper_name in
  let row = `Assoc [ "row", `Int 2 ] in
  Dated_jsonl.append successor row;
  check (list string) "the successor's row is in its store"
    [ Yojson.Safe.to_string row ]
    (List.map Yojson.Safe.to_string (Dated_jsonl.read_recent successor 5))
;;

(* The purged Keeper's newest decision row is held in memory too
   ([Keeper_row_facts.newest_decision]). The purge removes the record itself,
   so it tells the kept rows, and a same-name successor reads its own record:
   here none. *)
let test_purge_forgets_the_kept_decision_row () =
  with_base_path @@ fun config base_path ->
  let oauth_source = Filename.concat base_path "operator-oauth.json" in
  let account_home = Filename.concat base_path "muse-account" in
  write_runtime_toml
    base_path
    (runtime_toml ~oauth_source ~account_home
       ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main"));
  let row = `Assoc [ "turn_id", `Int 1 ] in
  Masc.Keeper_types_support.append_decision_record config keeper_name row;
  let newest () =
    Masc.Keeper_runtime_trust_snapshot.latest_decision_json ~config ~keeper_name
    |> Option.map Yojson.Safe.to_string
  in
  check (option string) "the row is read" (Some (Yojson.Safe.to_string row)) (newest ());
  purge config;
  check bool "the purge removes the decision record" false
    (Sys.file_exists
       (Masc.Keeper_types_support.keeper_decision_log_path config keeper_name));
  check (option string) "and the kept row with it" None (newest ())
;;

(* The purge takes the SSH endpoint the purged Keeper's declaration named out
   of the registry with its assignment, when the registry says the account is
   that Keeper's alone. An endpoint another Keeper's declaration names stays. *)
let private_endpoint_table name =
  Printf.sprintf
    "\n[exec.ssh.endpoints.%s]\nhost = \"127.0.0.1\"\nuser = \"k-%s\"\nport = 22268\nremote_root = \"/masc-work\"\nprivate_home = true\n"
    name
    name
;;

let write_remote_keeper base_path name ~endpoint =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel ->
    Out_channel.output_string
      channel
      (Printf.sprintf
         "[keeper]\ninstructions = \"fixture\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = %S\n"
         endpoint))
;;

let declared_endpoint_names base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  match
    Runtime_toml.parse_string (In_channel.with_open_bin path In_channel.input_all)
  with
  | Ok config ->
    config.exec_ssh_endpoints
    |> List.map (fun (endpoint : Exec_ssh_endpoint.t) -> endpoint.name)
    |> List.sort String.compare
  | Error _ -> fail "the purge left a runtime.toml that does not parse"
;;

(* The key pair and pinned host keys bootstrap writes for an entry, at the
   paths an entry that names none gets. *)
let credential_paths base_path name =
  let identity_file = Exec_ssh_endpoint.default_identity_file ~name in
  List.map
    (Filename.concat base_path)
    [ identity_file
    ; Exec_ssh_endpoint.public_key_file identity_file
    ; Exec_ssh_endpoint.default_known_hosts_file ~name
    ]
;;

let write_credentials base_path name =
  List.iter
    (fun path ->
      Fs_compat.mkdir_p (Filename.dirname path);
      Out_channel.with_open_bin path (fun channel ->
        Out_channel.output_string channel "fixture\n"))
    (credential_paths base_path name)
;;

let credentials_there base_path name = List.map Sys.file_exists (credential_paths base_path name)

let test_purge_takes_the_endpoint_only_the_purged_keeper_names () =
  List.iter
    (fun (label, neighbour, remove_configuration, expected) ->
      with_base_path @@ fun config base_path ->
      let oauth_source = Filename.concat base_path "operator-oauth.json" in
      let account_home = Filename.concat base_path "unused-account" in
      write_runtime_toml
        base_path
        (runtime_toml ~oauth_source ~account_home
           ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main")
         ^ private_endpoint_table "solo-purged"
         ^ private_endpoint_table "solo-neighbour");
      write_remote_keeper base_path keeper_name ~endpoint:"solo-purged";
      neighbour base_path;
      write_credentials base_path "solo-purged";
      write_credentials base_path "solo-neighbour";
      (match
         Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
           config
           ~keeper_name
           ~remove_configuration
           { Shutdown.requested_name = keeper_name }
       with
       | Ok () -> ()
       | Error detail -> failf "%s: artifact purge: %s" label detail);
      check (list string) label expected (declared_endpoint_names base_path);
      (* An entry's key pair and pinned host keys go with it and stay with it. *)
      let stays = List.mem "solo-purged" expected in
      check (list bool) (label ^ ": its key files") [ stays; stays; stays ]
        (credentials_there base_path "solo-purged");
      check (list bool) (label ^ ": the neighbour's key files") [ true; true; true ]
        (credentials_there base_path "solo-neighbour");
      (* The declaration is read before the purge removes it. *)
      check bool (label ^ ": the declaration") (not remove_configuration)
        (Sys.file_exists
           (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name)))
    [ ( "the purged Keeper's own endpoint goes"
      , (fun base_path -> write_remote_keeper base_path "neighbour-keeper" ~endpoint:"solo-neighbour")
      , false
      , [ "solo-neighbour" ] )
    ; ( "it goes when the purge also removes the declaration"
      , (fun base_path -> write_remote_keeper base_path "neighbour-keeper" ~endpoint:"solo-neighbour")
      , true
      , [ "solo-neighbour" ] )
    ; ( "an endpoint another Keeper names stays"
      , (fun base_path -> write_remote_keeper base_path "neighbour-keeper" ~endpoint:"solo-purged")
      , false
      , [ "solo-neighbour"; "solo-purged" ] )
    ; ( "an endpoint a declaration that does not read may name stays"
      , (fun base_path ->
          Out_channel.with_open_bin
            (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "neighbour-keeper")
            (fun channel -> Out_channel.output_string channel "[keeper\n"))
      , false
      , [ "solo-neighbour"; "solo-purged" ] )
    ]
;;

(* A key file that cannot be unlinked keeps the entry and does not hold the
   Keeper's removal back. A folder at the key's path stands in for a file the
   server may not remove. While the declaration is still there, a repeated
   purge meets the entry again and finishes. *)
let test_purge_that_cannot_release_a_key_keeps_the_entry () =
  with_base_path @@ fun config base_path ->
  let oauth_source = Filename.concat base_path "operator-oauth.json" in
  let account_home = Filename.concat base_path "unused-account" in
  write_runtime_toml
    base_path
    (runtime_toml ~oauth_source ~account_home
       ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main")
     ^ private_endpoint_table "solo-purged");
  write_remote_keeper base_path keeper_name ~endpoint:"solo-purged";
  write_credentials base_path "solo-purged";
  let key = List.hd (credential_paths base_path "solo-purged") in
  Sys.remove key;
  Fs_compat.mkdir_p key;
  let attempt label =
    match
      Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
        config
        ~keeper_name
        ~remove_configuration:false
        { Shutdown.requested_name = keeper_name }
    with
    | Ok () -> ()
    | Error detail -> failf "%s: %s" label detail
  in
  attempt "a purge that cannot release a key";
  check (list string) "the entry is still declared" [ "solo-purged" ]
    (declared_endpoint_names base_path);
  check (list bool) "the files it did not reach are still there" [ true; true; true ]
    (credentials_there base_path "solo-purged");
  Sys.rmdir key;
  attempt "the repeated purge";
  check (list string) "the repeated purge removes the entry" [] (declared_endpoint_names base_path);
  check (list bool) "and its key files" [ false; false; false ]
    (credentials_there base_path "solo-purged")
;;

(* A connection that is open does not read its key again, so without this a
   removed endpoint would take commands until its connection is replaced. *)
let test_purge_ends_the_connection_its_key_opened () =
  with_base_path_in_eio @@ fun env config base_path ->
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / base_path)
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  Ssh_stand_in.as_server ~sw @@ fun () ->
  let oauth_source = Filename.concat base_path "operator-oauth.json" in
  let account_home = Filename.concat base_path "unused-account" in
  write_runtime_toml
    base_path
    (runtime_toml ~oauth_source ~account_home
       ~assignment:(Printf.sprintf "\n%s = %S" keeper_name "main")
     ^ private_endpoint_table "solo-purged");
  write_remote_keeper base_path keeper_name ~endpoint:"solo-purged";
  write_credentials base_path "solo-purged";
  let pid_path = Filename.concat base_path "ssh.pid" in
  let answer =
    Exec_ssh_protocol.render_probe
      { name = "masc-exec-shim"
      ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
      ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
      ; release = None
      ; source_identity = None
      ; boot_id = None
      }
  in
  let ssh_bin =
    Ssh_stand_in.install
      ~dir:(Filename.concat base_path "ssh")
      ~on_dial:(Printf.sprintf "echo $$ > %s" (Filename.quote pid_path))
      ~shim:(Printf.sprintf "#!/bin/sh\necho %s\n" (Filename.quote answer))
      ()
  in
  let ok = function
    | Ok value -> value
    | Error detail -> fail detail
  in
  let endpoint =
    ok (Masc.Keeper_sandbox_ssh.resolve_endpoint_name ~base_path ~name:"solo-purged")
  in
  let remote =
    ok (Masc.Keeper_sandbox_ssh.create ~ssh_bin ~base_path ~keeper_name ~endpoint ())
  in
  let (_ : Exec_ssh_protocol.major) =
    ok (Masc.Keeper_sandbox_remote.For_testing.run_probe remote)
  in
  let ssh = int_of_string (String.trim (In_channel.with_open_bin pid_path In_channel.input_all)) in
  let runs () =
    match Unix.kill ssh 0 with
    | () -> true
    | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false
  in
  check bool "the endpoint's connection is open" true (runs ());
  purge config;
  check (list string) "the endpoint is gone" [] (declared_endpoint_names base_path);
  check bool "and its connection with it" false (runs ())
;;

(* The purge runs in the server, the process that writes the stores and
   keeps their facts in memory. *)
let () =
  Fact_cell.keep_in_this_process ();
  run "Keeper shutdown official-client purge"
    [ ( "kept facts"
      , [ test_case "purge forgets the kept TurnRecord" `Quick
            test_purge_forgets_the_kept_turn_record
        ; test_case "a same-name successor writes after the purge" `Quick
            test_a_same_name_successor_writes_after_the_purge
        ; test_case "purge forgets the kept decision row" `Quick
            test_purge_forgets_the_kept_decision_row
        ; test_case "purge forgets the kept tool audit" `Quick
            test_purge_forgets_the_kept_tool_audit
        ] )
    ; ( "runtime configuration"
      , [ test_case "purge takes the endpoint only the purged Keeper names" `Quick
            test_purge_takes_the_endpoint_only_the_purged_keeper_names
        ; test_case "purge that cannot release a key keeps the entry" `Quick
            test_purge_that_cannot_release_a_key_keeps_the_entry
        ; test_case "purge ends the connection its key opened" `Quick
            test_purge_ends_the_connection_its_key_opened
        ] )
    ]
;;
