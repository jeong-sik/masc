(* tools/list records a tool assignment for the caller. The caller is the
   admitted credential's owner, the name tools/call looks the assignment up
   by; the bearer is a secret and never reaches the telemetry files. *)

open Alcotest
module Mcp_eio = Masc.Mcp_server_eio
module Telemetry = Masc.Tool_assignment_telemetry

let () = Mirage_crypto_rng_unix.use_default ()

let remove_tree path =
  let rec go path =
    if (Unix.lstat path).Unix.st_kind = Unix.S_DIR then begin
      Array.iter (fun name -> go (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    end
    else Unix.unlink path
  in
  go path

(* The telemetry store follows the workspace this process has chosen, so the
   workspace and the store share one temporary directory. *)
let with_workspace f =
  let base_path = Filename.temp_dir "tools-list-agent-" "" in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
      Masc_test_deps.with_workspace base_path @@ fun () ->
      Eio_main.run (fun env ->
        Fs_compat.set_fs (Eio.Stdenv.fs env);
        Masc_test_deps.init_eio_clock env;
        Telemetry.reset_for_testing ();
        let clock = Eio.Stdenv.clock env in
        Eio.Switch.run (fun sw ->
          let state = Mcp_eio.For_testing.create_state ~base_path () in
          (* The bearer the request carried. [Auth_gate] admitted worker1
             for it before the dispatcher runs. *)
          let token = Auth.generate_token () in
          let list_tools () =
            ignore
              (Mcp_eio.handle_request ~clock ~sw
                 ~sender:(Masc_test_deps.gate_principal "worker1")
                 ~auth_token:token state
                 (Mcp_request_body.parse
                    {|{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}|}))
          in
          f ~base_path ~token list_tools)))

let telemetry_location base_path =
  Dated_jsonl.Store.(at (root_of_base_path ~base_path) Root.Tool_events)

let assigned_agents base_path =
  let open Yojson.Safe.Util in
  Dated_jsonl.read_recent (Dated_jsonl.open_store (telemetry_location base_path)) 50
  |> List.filter (fun row -> row |> member "event_type" |> to_string = "Assigned")
  |> List.map (fun row -> row |> member "agent_id" |> to_string)

let rec file_contents dir =
  if not (Sys.file_exists dir) then []
  else
    Array.to_list (Sys.readdir dir)
    |> List.concat_map (fun name ->
      let path = Filename.concat dir name in
      if Sys.is_directory path then file_contents path
      else [ In_channel.with_open_bin path In_channel.input_all ])

let contains ~sub text =
  let n = String.length sub and m = String.length text in
  let rec at i = i + n <= m && (String.sub text i n = sub || at (i + 1)) in
  at 0

let test_the_assignment_names_the_credential_owner () =
  with_workspace (fun ~base_path ~token list_tools ->
    list_tools ();
    check (list string) "the assignment names the credential's owner" [ "worker1" ]
      (assigned_agents base_path);
    check bool "tools/call can find it by that name" true
      (Option.is_some (Telemetry.find_latest_assignment_id ~agent_id:"worker1"));
    let telemetry = file_contents (Dated_jsonl.Store.dir (telemetry_location base_path)) in
    check bool "the assignment is in a telemetry file" true
      (List.exists (contains ~sub:"worker1") telemetry);
    check bool "the bearer is in no telemetry file" false
      (List.exists (contains ~sub:token) telemetry))

let () =
  run "tools_list_assignment_agent"
    [ ( "tools/list"
      , [ test_case "the assignment names the credential owner" `Quick
            test_the_assignment_names_the_credential_owner
        ] )
    ]
