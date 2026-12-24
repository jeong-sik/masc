(** TUI GraphQL [Query.mcpClients] contract tests (RFC #57418 §3.4 & §5).

    Exercises the exact query generated from
    [lib/masc_tui/protocol/mcp_clients_graphql.atd] against live
    [Masc.Graphql_api.handle_query] and decodes the server's JSON response
    through [Masc_tui_protocol.Wire_mcp_clients.decode_mcp_clients]. *)

module Graphql_api = Masc.Graphql_api
module Workspace = Masc.Workspace
module Wire_mcp_clients = Masc_tui_protocol.Wire_mcp_clients
module Mcp_query = Masc_tui_protocol.Mcp_clients_graphql_query

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_mcp_clients_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path)
      else Unix.unlink path
  in
  try rm dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 then true
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.equal (String.sub haystack i nlen) needle then true
      else loop (i + 1)
    in
    loop 0

let read_first_existing candidates =
  match List.find_opt Sys.file_exists candidates with
  | Some path -> In_channel.with_open_bin path In_channel.input_all
  | None ->
      Alcotest.failf "file not found in candidates: %s"
        (String.concat ", " candidates)

let test_generated_query_covers_atd_and_fits_get_budget () =
  Alcotest.(check bool)
    "mcp_clients_path uses GET /graphql?query=" true
    (String.starts_with ~prefix:"/graphql?query=" Wire_mcp_clients.mcp_clients_path);
  Alcotest.(check bool)
    "mcp_clients_path well under 7500-char GET limit" true
    (String.length Wire_mcp_clients.mcp_clients_path < 7500);
  Alcotest.(check string)
    "operation_name" "TuiMcpClientsQuery" Mcp_query.operation_name;
  let atd =
    read_first_existing
      [ "../lib/masc_tui/protocol/mcp_clients_graphql.atd"
      ; "lib/masc_tui/protocol/mcp_clients_graphql.atd"
      ]
  in
  let required_wire_tokens =
    [ "mcpClients"
    ; "clients"
    ; "readFailures"
    ; "name"
    ; "agentType"
    ; "keeperName"
    ; "keeperId"
    ; "status"
    ; "currentTask"
    ; "sessionBoundAt"
    ; "lastSeen"
    ; "capabilities"
    ]
  in
  List.iter
    (fun tok ->
      Alcotest.(check bool)
        ("atd mentions " ^ tok) true
        (contains_substring ~needle:tok atd);
      Alcotest.(check bool)
        ("generated query selects " ^ tok) true
        (contains_substring ~needle:tok Mcp_query.query))
    required_wire_tokens

let test_live_graphql_roundtrip_via_atdgen () =
  with_workspace @@ fun ~config ->
  let agents_dir = Workspace.agents_dir config in
  if not (Sys.file_exists agents_dir) then Unix.mkdir agents_dir 0o755;
  let meta : Masc_domain.agent_meta =
    {
      session_id = "sess-tui";
      agent_type = "mcp";
      pid = None;
      hostname = None;
      tty = None;
      parent_task = None;
      keeper_name = Some "mcp-fixture-keeper";
      keeper_id = Some "keeper-7";
    }
  in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "tui-beta";
      agent_type = "mcp";
      status = Masc_domain.Listening;
      capabilities = [ "read"; "write" ];
      current_task = Some "task-11";
      session_bound_at = "2026-12-07T08:00:00Z";
      last_seen = "2026-12-07T08:15:00Z";
      meta = Some meta;
    }
  in
  write_raw
    (Filename.concat agents_dir "tui-beta.json")
    (Yojson.Safe.to_string (Masc_domain.agent_to_yojson agent));
  let ws_state = Workspace.read_state config in
  Workspace.write_state config
    { ws_state with Masc_domain.active_agents = [ "alpha-state" ] };
  let resp =
    Graphql_api.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
      ~allow_mutations:false ~query:Mcp_query.compact_query ()
  in
  (match resp.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
  let json = Yojson.Safe.from_string resp.body in
  let snap =
    match Wire_mcp_clients.decode_mcp_clients json with
    | Ok r -> r
    | Error msg -> Alcotest.failf "decode_mcp_clients failed: %s" msg
  in
  Alcotest.(check (list string)) "no read failures" [] snap.read_failures;
  let rows = snap.clients in
  Alcotest.(check int) "2 client rows" 2 (List.length rows);
  let r0 = List.nth rows 0 in
  Alcotest.(check string) "sorted first" "alpha-state" r0.name;
  Alcotest.(check bool) "state-only session_bound_at None" true
    (Option.is_none r0.session_bound_at_unix);
  Alcotest.(check bool) "state-only last_seen None" true
    (Option.is_none r0.last_seen_unix);
  let r1 = List.nth rows 1 in
  Alcotest.(check string) "sorted second" "tui-beta" r1.name;
  Alcotest.(check string) "status listening" "listening" r1.status;
  Alcotest.(check (option string)) "keeper_name" (Some "mcp-fixture-keeper") r1.keeper_name;
  Alcotest.(check (option string)) "keeper_id" (Some "keeper-7") r1.keeper_id;
  Alcotest.(check (option string)) "current_task" (Some "task-11") r1.current_task;
  Alcotest.(check bool) "record session_bound_at Some" true
    (Option.is_some r1.session_bound_at_unix);
  Alcotest.(check bool) "record last_seen Some" true
    (Option.is_some r1.last_seen_unix);
  Alcotest.(check (list string)) "capabilities" [ "read"; "write" ] r1.capabilities

let () =
  let open Alcotest in
  run "Tui_graphql_mcp_clients"
    [ ( "query"
      , [ test_case "generated query covers ATD fields and fits GET budget"
            `Quick test_generated_query_covers_atd_and_fits_get_budget
        ] )
    ; ( "roundtrip"
      , [ test_case "live Graphql_api mcpClients decodes via atdgen"
            `Quick test_live_graphql_roundtrip_via_atdgen
        ] )
    ]
