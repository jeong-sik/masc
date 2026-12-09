(** [Query.keeperToolApprovals] and the [KeeperToolApproval] node list the open
    tool-approval waits the caller may read, one judgement per Keeper, and fail
    when the entry point supplied no judge. *)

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

type held = { keeper : string; approval_id : string }

let tool_call_id_of (h : held) = "call-" ^ h.approval_id

(* Opens one wait per [held] row, runs [body] once every wait is listed, then
   answers them so the waiting fibers end. *)
let with_open_waits ~clock (held : held list) body =
  let registry = Keeper_tool_approval_registry.shared () in
  let wait (h : held) () =
    ignore
      (Keeper_tool_approval_registry.await registry ~clock
         ~on_registered:Fun.id ~keeper_name:h.keeper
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

let list_query =
  "{ keeperToolApprovals { id approvalId keeper tool question because askedAt \
   timeoutSec } }"

let mine = { keeper = "keeper.mine"; approval_id = "ap-mine" }
let other = { keeper = "keeper.other"; approval_id = "ap-other" }
let reads_only_mine keeper = String.equal keeper mine.keeper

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
  with_open_waits ~clock [ mine; other ] @@ fun () ->
  let open Yojson.Safe.Util in
  let rows = rows_of (run_query ~config ~reads_keeper:reads_only_mine list_query) in
  Alcotest.(check (list string))
    "only the readable Keeper's wait is listed" [ mine.approval_id ]
    (List.map (fun row -> row |> member "approvalId" |> to_string) rows);
  (match rows with
   | [ row ] ->
       Alcotest.(check string)
         "the row names its Keeper" mine.keeper
         (row |> member "keeper" |> to_string);
       Alcotest.(check string)
         "the row carries why the call is held"
         "fs tools change something outside this turn"
         (row |> member "because" |> to_string);
       Alcotest.(check string)
         "the global id names the node type and the approval id"
         (Graphql_api.encode_global_id Graphql_api.Keeper_tool_approval_node
            mine.approval_id)
         (row |> member "id" |> to_string)
   | _ -> Alcotest.fail "expected exactly one row");
  let all_rows =
    rows_of (run_query ~config ~reads_keeper:(fun _ -> true) list_query)
  in
  Alcotest.(check (list string))
    "a caller who reads every Keeper sees both waits"
    [ mine.approval_id; other.approval_id ]
    (List.sort String.compare
       (List.map (fun row -> row |> member "approvalId" |> to_string) all_rows));
  let none_rows =
    rows_of (run_query ~config ~reads_keeper:(fun _ -> false) list_query)
  in
  Alcotest.(check int) "a caller who reads no Keeper sees none" 0
    (List.length none_rows)

let test_list_fails_without_a_keeper_judge () =
  with_workspace @@ fun ~config ~clock ->
  with_open_waits ~clock [ mine ] @@ fun () ->
  let json = run_query ~config list_query in
  Alcotest.(check bool)
    "no judge: the read fails instead of listing every Keeper's wait" true
    (errors_of json <> []);
  Alcotest.(check int) "no judge: no rows come back" 0
    (List.length (rows_of json))

let node_query id =
  Printf.sprintf
    "{ node(id: %S) { __typename ... on KeeperToolApproval { approvalId \
     keeper } } }"
    id

let test_node_refetch_follows_the_same_right () =
  with_workspace @@ fun ~config ~clock ->
  with_open_waits ~clock [ mine; other ] @@ fun () ->
  let open Yojson.Safe.Util in
  let id_of (h : held) =
    Graphql_api.encode_global_id Graphql_api.Keeper_tool_approval_node
      h.approval_id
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
  Alcotest.(check bool)
    "a wait of a Keeper the caller cannot read refetches as null" true
    (node
       (run_query ~config ~reads_keeper:reads_only_mine
          (node_query (id_of other)))
     = `Null);
  let no_judge = run_query ~config (node_query (id_of mine)) in
  Alcotest.(check bool)
    "no judge: the refetch fails" true
    (errors_of no_judge <> [])

let () =
  Alcotest.run "graphql_keeper_tool_approvals"
    [ ( "keeperToolApprovals"
      , [ Alcotest.test_case "list follows the caller's Keeper read right"
            `Quick test_list_follows_the_callers_keeper_read_right
        ; Alcotest.test_case "list fails without a Keeper judge" `Quick
            test_list_fails_without_a_keeper_judge
        ; Alcotest.test_case "node refetch follows the same right" `Quick
            test_node_refetch_follows_the_same_right
        ] )
    ]
