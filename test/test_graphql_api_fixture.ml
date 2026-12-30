module Graphql_planning = Masc.Graphql_planning
module Graphql_harness_health = Masc.Graphql_harness_health
module Graphql_workspace_memory = Masc.Graphql_workspace_memory


module Workspace = Masc.Workspace
module Auth_gate = Masc.Auth_gate

let temp_dir () =
  let dir = Filename.temp_file "test_graphql_api_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let with_workspace_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      Graphql_planning.invalidate_planning_cache ~base_path ();
      Graphql_harness_health.invalidate_harness_health_cache ~base_path ();
      Graphql_workspace_memory.invalidate_workspace_memory_cache ~base_path ();
      cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~env ~base_path ~config)

let with_workspace f = with_workspace_env (fun ~env:_ -> f)

(* A pool of one worker, as the server installs one. *)
let with_worker env f =
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests f

(* The jobs handed to the pool under a name that ends with [suffix]. A job
   that starts another one runs it itself, and that one is not counted. *)
let pool_jobs_named suffix =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane ->
    lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let id_or_fail label = function
  | Ok v -> v
  | Error (err : Authz_id.error) ->
      Alcotest.failf "%s: %s" label (Authz_id.error_to_string err)

let rec mkdir_p path =
  if path = "" || path = "/" || path = "." then ()
  else if Sys.file_exists path then ()
  else begin
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

(* A case that tests who calls names its caller; the rest run as the
   operator. *)
let exec_ok ~config ?(caller = Masc_test_deps.operator_caller ())
    ?keeper_costs ?tool_series ?models_metrics
    ?allow_mutations ?reads_keeper ?board_reader ?reads_attachment ?variables_json
    ?operation_name query =
  let response =
    Masc_test_graphql.handle_query ~config ~caller ?keeper_costs
      ?tool_series ?models_metrics ?allow_mutations
      ?reads_keeper ?board_reader ?reads_attachment ?variables_json
      ?operation_name ~query ()
  in
  (match response.status with
   | `OK -> ()
   | `Bad_request ->
       Alcotest.failf "expected HTTP 200 OK, got 400 Bad Request: %s"
         response.body);
  Yojson.Safe.from_string response.body

let make_worker_caller ~narrowing () : Auth_gate.authenticated =
  let user_id = id_or_fail "user_id" (Authz_types.User_id.of_string "user-gql-1") in
  let session_id =
    id_or_fail "session_id" (Authz_types.Session_id.of_string "sess-gql-1")
  in
  {
    principal = Authz_types.Principal.Human user_id;
    binding = Auth_gate.Session session_id;
    pat_binding = Authz_types.Pat_binding.Not_pat;
    role = Masc_domain.Worker;
    narrowing;
  }

(* Goal.measurement reads the latest measurement of the current criterion and
   names its evidence as one EvidenceReference member. *)
let measurement_goal config ~id ~condition =
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label condition))
  in
  match
    Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester") ~id ~title:id
      ~measure ~procedure:"Count the rows" ~priority:1 ()
  with
  | Ok (goal, _, _) -> goal
  | Error err -> Alcotest.fail (Goal_store.write_error_to_string err)

let make_test_task ?(description = "") ?(priority = 2) ?handoff_context
    ~id ~title ~created_at task_status : Masc_domain.task =
  {
    id;
    title;
    description;
    task_status;
    priority;
    files = [];
    created_at;
    created_by = None;
    predecessor_task_id = None;
    contract = None;
    execution_links = Masc_domain.no_execution_links;
    handoff_context;
    cycle_count = 0;
    released_rejection_verification_id = None;
    flaw_rejections = [];
  }

let write_test_tasks config (tasks : Masc_domain.task list) =
  let current = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config { current with tasks }

(* Explicit Yojson.Safe.t readers for Patchbay tests (avoid open Yojson.Safe.Util). *)
let gql_member key = function
  | `Assoc fields ->
      (match List.assoc_opt key fields with Some v -> v | None -> `Null)
  | other ->
      Alcotest.failf "expected JSON object for key %S, got %s" key
        (Yojson.Safe.to_string other)

let gql_string = function
  | `String s -> s
  | other ->
      Alcotest.failf "expected JSON string, got %s"
        (Yojson.Safe.to_string other)

let gql_string_opt = function
  | `Null -> None
  | `String s -> Some s
  | other ->
      Alcotest.failf "expected JSON string or null, got %s"
        (Yojson.Safe.to_string other)

let gql_int = function
  | `Int n -> n
  | other ->
      Alcotest.failf "expected JSON int, got %s" (Yojson.Safe.to_string other)

let gql_bool = function
  | `Bool b -> b
  | other ->
      Alcotest.failf "expected JSON bool, got %s" (Yojson.Safe.to_string other)

let gql_list = function
  | `List items -> items
  | other ->
      Alcotest.failf "expected JSON list, got %s" (Yojson.Safe.to_string other)

let make_admin_caller ~narrowing () : Auth_gate.authenticated =
  { (make_worker_caller ~narrowing ()) with Auth_gate.role = Masc_domain.Admin }

(* Two official clients with an order each. The provider ids are the tests' own:
   the usage table is process-wide. *)
let runtime_accounts_toml =
  "[providers.ra_claude]\n\
   protocol = \"claude-code\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [providers.ra_codex]\n\
   protocol = \"codex-app-server\"\n\
   command = \"/usr/bin/true\"\n\
   \n\
   [runtime]\n\
   default = \"main\"\n\
   \n\
   [runtime.orders.main]\n\
   steps = [{ service = \"claude-code\", model = \"sonnet\" }]\n\
   \n\
   [runtime.orders.codex]\n\
   steps = [{ service = \"codex\", model = \"sol\" }]\n\
   \n\
   [runtime.services.claude-code.models.sonnet]\n\
   max-context = 200000\n\
   \n\
   [runtime.services.codex.models.sol]\n\
   max-context = 400000\n"
