(** [Query.keeperToolApprovals] and the [KeeperToolApproval] node list the open
    tool-approval waits of this workspace that the caller may read, one
    judgement per Keeper, and fail when the entry point supplied no judge. The
    last case drives [GET /graphql] through the read gate, so the judge the
    route builds is the one under test. *)

open Masc

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_keeper_tool_approvals_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
        Unix.rmdir path
      end
      else Unix.unlink path
  in
  try rm dir with _ -> ()

type held = { keeper : string; approval_id : string; workspace : string option }

let tool_call_id_of (h : held) = "call-" ^ h.approval_id

(* Opens one wait per [held] row, runs [body] once every wait is listed, then
   answers them so the waiting fibers end. *)
let with_open_waits ~clock (held : held list) body =
  let registry = Keeper_tool_approval_registry.shared () in
  let wait (h : held) () =
    ignore
      (Keeper_tool_approval_registry.await registry ~clock
         ?base_path:h.workspace ~on_registered:Fun.id ~keeper_name:h.keeper
         ~tool_call_id:(tool_call_id_of h) ~approval_id:h.approval_id
         ~tool_name:"Execute" ~args:"{}"
         ~question:("Run Execute for " ^ h.approval_id ^ "?")
         ~because:"fs tools change something outside this turn"
         ~timeout_sec:5.0
        : Keeper_tool_approval_registry.outcome)
  in
  let settle_all () =
    List.iter
      (fun (h : held) ->
        ignore
          (Keeper_tool_approval_registry.settle registry ~keeper_name:h.keeper
             ~tool_call_id:(tool_call_id_of h) ~approval_id:h.approval_id
             Keeper_tool_approval_registry.Approve
            : bool))
      held
  in
  let drive () =
    let rec until_listed attempts =
      if
        List.length (Keeper_tool_approval_registry.pending registry)
        < List.length held
        && attempts > 0
      then begin
        Eio.Time.sleep clock 0.005;
        until_listed (attempts - 1)
      end
    in
    until_listed 200;
    Fun.protect ~finally:settle_all body
  in
  Eio.Fiber.all (drive :: List.map wait held)

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config ~clock:(Eio.Stdenv.clock env))

let run_query ~config ?reads_keeper query =
  let response =
    Graphql_api.handle_query ~config
      ~caller:(Masc_test_deps.operator_caller ())
      ?reads_keeper ~query ()
  in
  Alcotest.(check bool) "HTTP 200" true (response.status = `OK);
  Yojson.Safe.from_string response.body

let errors_of json =
  match Yojson.Safe.Util.member "errors" json with
  | `List errors -> errors
  | `Null -> []
  | _ -> Alcotest.fail "errors is not a list"

let names_missing_judge json =
  List.exists
    (fun error ->
      match Yojson.Safe.Util.member "message" error with
      | `String message -> String.equal message "Keeper read judge is not configured"
      | _ -> false)
    (errors_of json)

let list_query =
  "{ keeperToolApprovals { id approvalId keeperName tool question because askedAt \
   timeoutSec viewerCanAnswer } }"

let mine = { keeper = "keeper.mine"; approval_id = "ap-mine"; workspace = None }
let other = { keeper = "keeper.other"; approval_id = "ap-other"; workspace = None }

(* A wait the workspace of [config] holds. *)
let in_workspace (config : Workspace.config) (h : held) =
  { h with workspace = Some config.Workspace.base_path }
let reads_only_mine keeper = String.equal keeper mine.keeper

(* The rows of a read that succeeded. *)
let listed json =
  Alcotest.(check int) "the read raised no error" 0
    (List.length (errors_of json));
  match Yojson.Safe.Util.(member "data" json |> member "keeperToolApprovals") with
  | `List rows -> rows
  | _ -> Alcotest.fail "data.keeperToolApprovals is not a list"

(* The rows a response carries; a failed read carries none. *)
let rows_of json =
  let open Yojson.Safe.Util in
  match member "data" json with
  | `Null -> []
  | data -> (
      match member "keeperToolApprovals" data with
      | `List rows -> rows
      | _ -> [])

let test_list_follows_the_callers_keeper_read_right () =
  with_workspace @@ fun ~config ~clock ->
  with_open_waits ~clock (List.map (in_workspace config) [ mine; other ]) @@ fun () ->
  let open Yojson.Safe.Util in
  let rows = listed (run_query ~config ~reads_keeper:reads_only_mine list_query) in
  Alcotest.(check (list string))
    "only the readable Keeper's wait is listed" [ mine.approval_id ]
    (List.map (fun row -> row |> member "approvalId" |> to_string) rows);
  (match rows with
   | [ row ] ->
       Alcotest.(check string)
         "the row names its Keeper" mine.keeper
         (row |> member "keeperName" |> to_string);
       Alcotest.(check string)
         "the row carries why the call is held"
         "fs tools change something outside this turn"
         (row |> member "because" |> to_string);
       Alcotest.(check string)
         "the global id names the node type and the approval id"
         Graphql_node_ref.(encode (Keeper_tool_approval mine.approval_id))
         (row |> member "id" |> to_string)
   | _ -> Alcotest.fail "expected exactly one row");
  let all_rows =
    listed (run_query ~config ~reads_keeper:(fun _ -> true) list_query)
  in
  Alcotest.(check (list string))
    "a caller who reads every Keeper sees both waits"
    [ mine.approval_id; other.approval_id ]
    (List.sort String.compare
       (List.map (fun row -> row |> member "approvalId" |> to_string) all_rows));
  let none_rows =
    listed (run_query ~config ~reads_keeper:(fun _ -> false) list_query)
  in
  Alcotest.(check int) "a caller who reads no Keeper sees none" 0
    (List.length none_rows)

let test_list_fails_without_a_keeper_judge () =
  with_workspace @@ fun ~config ~clock ->
  with_open_waits ~clock [ in_workspace config mine ] @@ fun () ->
  let json = run_query ~config list_query in
  Alcotest.(check bool)
    "no judge: the read fails with the missing judge named, not a listing" true
    (names_missing_judge json);
  Alcotest.(check int) "no judge: no rows come back" 0
    (List.length (rows_of json))

let node_query id =
  Printf.sprintf
    "{ node(id: %S) { __typename ... on KeeperToolApproval { approvalId \
     keeperName } } }"
    id

let test_node_refetch_follows_the_same_right () =
  with_workspace @@ fun ~config ~clock ->
  with_open_waits ~clock (List.map (in_workspace config) [ mine; other ]) @@ fun () ->
  let open Yojson.Safe.Util in
  let id_of (h : held) =
    Graphql_node_ref.(encode (Keeper_tool_approval h.approval_id))
  in
  let node json = json |> member "data" |> member "node" in
  let mine_node =
    node (run_query ~config ~reads_keeper:reads_only_mine (node_query (id_of mine)))
  in
  Alcotest.(check string)
    "a readable wait refetches as a KeeperToolApproval" "KeeperToolApproval"
    (mine_node |> member "__typename" |> to_string);
  Alcotest.(check string)
    "the refetched node is that wait" mine.approval_id
    (mine_node |> member "approvalId" |> to_string);
  let unreadable =
    run_query ~config ~reads_keeper:reads_only_mine (node_query (id_of other))
  in
  Alcotest.(check int) "refetching an unreadable wait raises no error" 0
    (List.length (errors_of unreadable));
  Alcotest.(check bool)
    "a wait of a Keeper the caller cannot read refetches as null" true
    (node unreadable = `Null);
  let no_judge = run_query ~config (node_query (id_of mine)) in
  Alcotest.(check bool)
    "no judge: the refetch fails with the missing judge named" true
    (names_missing_judge no_judge)

(* A wait registered under another workspace's base path is not this
   workspace's wait, even when the caller may read its Keeper. *)
let test_a_wait_of_another_workspace_is_not_listed () =
  with_workspace @@ fun ~config ~clock ->
  let here = in_workspace config mine in
  let elsewhere =
    { keeper = mine.keeper
    ; approval_id = "ap-elsewhere"
    ; workspace = Some (config.Workspace.base_path ^ "-elsewhere")
    }
  in
  with_open_waits ~clock [ here; elsewhere ] @@ fun () ->
  let open Yojson.Safe.Util in
  let rows = listed (run_query ~config ~reads_keeper:(fun _ -> true) list_query) in
  Alcotest.(check (list string))
    "only this workspace's wait is listed" [ here.approval_id ]
    (List.map (fun row -> row |> member "approvalId" |> to_string) rows);
  let refetched =
    run_query ~config ~reads_keeper:(fun _ -> true)
      (node_query
         Graphql_node_ref.(encode (Keeper_tool_approval elsewhere.approval_id)))
  in
  Alcotest.(check int) "refetching it raises no error" 0
    (List.length (errors_of refetched));
  Alcotest.(check bool) "the other workspace's wait refetches as null" true
    (refetched |> member "data" |> member "node" = `Null)

(* ---- through the read gate: the judge [GET /graphql] builds ---- *)

let percent_encode text =
  let buffer = Buffer.create (String.length text * 3) in
  String.iter
    (fun c ->
      match c with
      | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '~' ->
          Buffer.add_char buffer c
      | c -> Buffer.add_string buffer (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents buffer

(* Hands [GET /graphql?query=...] to the handler behind the same read gate the
   route sits under and collects the bytes the connection writes. The write
   result is reported for the full iovec length: reporting zero would stall
   the connection's writer and hang the test. *)
let graphql_response ~headers query =
  let output = Buffer.create 4096 in
  let connection =
    Httpun.Server_connection.create (fun reqd ->
        Server_auth_gate_wrappers.with_read_auth
          (fun state request reqd ->
            Server_routes_http_pages.handle_graphql state request reqd)
          (Httpun.Reqd.request reqd)
          (Http_reqd.of_httpun reqd))
  in
  let extra_headers =
    List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers
    |> String.concat ""
  in
  let request =
    Printf.sprintf
      "GET /graphql?query=%s HTTP/1.1\r\nHost: localhost:8935\r\nAccept: \
       application/json\r\n%s\r\n"
      (percent_encode query) extra_headers
  in
  let input = Bigstringaf.of_string ~off:0 ~len:(String.length request) request in
  ignore
    (Httpun.Server_connection.read_eof connection input ~off:0
       ~len:(Bigstringaf.length input));
  let rec drain () =
    match Httpun.Server_connection.next_write_operation connection with
    | `Write iovecs ->
        let written =
          List.fold_left
            (fun acc (iov : Bigstringaf.t Httpun.IOVec.t) ->
              Buffer.add_string output
                (Bigstringaf.substring iov.buffer ~off:iov.off ~len:iov.len);
              acc + iov.len)
            0 iovecs
        in
        Httpun.Server_connection.report_write_result connection (`Ok written);
        drain ()
    | `Yield | `Close _ -> ()
  in
  drain ();
  Buffer.contents output

let status_of response =
  match String.split_on_char ' ' response with
  | _ :: code :: _ -> (
      match int_of_string_opt code with
      | Some status -> status
      | None -> Alcotest.failf "no status code in %S" response)
  | _ -> Alcotest.failf "no status line in %S" response

let body_of response =
  match Str.bounded_split (Str.regexp "\r\n\r\n") response 2 with
  | [ _; body ] -> body
  | _ -> Alcotest.failf "no body separator in response: %S" response

let operator_keeper = "keeper.operator"
let person_keeper = "keeper.person"

(* An Admin session reads and answers the Operator Keeper's waits and not a
   person's; the person who owns the other Keeper reads and answers that one's.
   A Player session reads neither. Each caller reaches the fields through the
   route's own judge. *)
let test_the_route_builds_the_judge_from_the_caller () =
  let dir = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir dir)
    (fun () ->
      Eio_main.run @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      let config = Workspace_utils.default_config dir in
      Eio.Switch.run @@ fun sw ->
      Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
        (fun () ->
          let authority =
            match
              Server_request_authority.of_host_port ~host:"localhost" ~port:8935
            with
            | Ok authority -> authority
            | Error `Malformed -> Alcotest.fail "test authority must be valid"
          in
          Server_request_authority.with_current authority (fun () ->
              Masc_test_rbac_fixture.with_fixture ~base_path:dir
                ~operator_keepers:[ operator_keeper ] (fun fx ->
                  let previous_state =
                    Server_auth.For_testing.snapshot_server_state ()
                  in
                  Fun.protect
                    ~finally:(fun () ->
                      Server_auth.For_testing.restore_server_state previous_state)
                    (fun () ->
                      ignore (Workspace.init config ~agent_name:None);
                      let state =
                        Mcp_server_eio.For_testing.create_state ~base_path:dir ()
                      in
                      Server_auth.For_testing.restore_server_state (Some state);
                      Masc_test_rbac_fixture.create_person_keeper fx
                        ~owner:fx.worker_user_id ~keeper_id:"person"
                        ~engine_name:person_keeper;
                      let workspace =
                        (Mcp_server.workspace_config state).Workspace.base_path
                      in
                      let operator_wait =
                        { keeper = operator_keeper
                        ; approval_id = "ap-operator"
                        ; workspace = Some workspace
                        }
                      in
                      let person_wait =
                        { keeper = person_keeper
                        ; approval_id = "ap-person"
                        ; workspace = Some workspace
                        }
                      in
                      with_open_waits ~clock:(Eio.Stdenv.clock env)
                        [ operator_wait; person_wait ]
                      @@ fun () ->
                      let keepers_seen headers =
                        let response = graphql_response ~headers list_query in
                        Alcotest.(check int) "HTTP 200" 200 (status_of response);
                        let rows =
                          listed (Yojson.Safe.from_string (body_of response))
                        in
                        List.map
                          (fun row ->
                            Yojson.Safe.Util.
                              ( row |> member "keeperName" |> to_string
                              , row |> member "viewerCanAnswer" |> to_bool ))
                          rows
                      in
                      Alcotest.(check (list (pair string bool)))
                        "an Admin session reads and answers the Operator Keeper and not the person's"
                        [ operator_keeper, true ]
                        (keepers_seen (Masc_test_rbac_fixture.admin_headers fx));
                      Alcotest.(check (list (pair string bool)))
                        "the owner reads and answers their own Keeper's wait only"
                        [ person_keeper, true ]
                        (keepers_seen (Masc_test_rbac_fixture.worker_headers fx));
                      let owners_read_only_pat =
                        match
                          Authz_pat.issue fx.zone ~user_id:fx.worker_user_id
                            ~draw:(fun () -> "pat-tool-approvals-read-only")
                            ~scope:
                              { Authz_types.Authorization_scope.all with
                                allowed_effects =
                                  Authz_types.Effect_scope.only
                                    (Authz_types.Effect.Set.singleton
                                       Authz_types.Effect.Read_state)
                              }
                            ~expires_at_ms:(Some (fx.now_ms () + 3_600_000))
                        with
                        | Ok pat -> Masc_test_rbac_fixture.pat_headers pat
                        | Error error ->
                          Alcotest.fail (Authz_write.error_to_string error)
                      in
                      Alcotest.(check (list (pair string bool)))
                        "the owner's PAT that may only read is not offered the answer"
                        [ person_keeper, false ]
                        (keepers_seen owners_read_only_pat);
                      let player =
                        graphql_response
                          ~headers:(Masc_test_rbac_fixture.player_session_headers fx)
                          list_query
                      in
                      let player_rows =
                        match Yojson.Safe.from_string (body_of player) with
                        | json -> rows_of json
                        | exception _ -> []
                      in
                      Alcotest.(check int) "a Player session is shown no wait" 0
                        (List.length player_rows))))))

let () =
  Alcotest.run "graphql_keeper_tool_approvals"
    [ ( "keeperToolApprovals"
      , [ Alcotest.test_case "list follows the caller's Keeper read right"
            `Quick test_list_follows_the_callers_keeper_read_right
        ; Alcotest.test_case "list fails without a Keeper judge" `Quick
            test_list_fails_without_a_keeper_judge
        ; Alcotest.test_case "node refetch follows the same right" `Quick
            test_node_refetch_follows_the_same_right
        ; Alcotest.test_case "a wait of another workspace is not listed" `Quick
            test_a_wait_of_another_workspace_is_not_listed
        ; Alcotest.test_case "the route builds the judge from the caller" `Quick
            test_the_route_builds_the_judge_from_the_caller
        ] )
    ]
