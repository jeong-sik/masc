(** Execution Memory (Run) - Track task runs in .masc/runs/{task_id}

    Synchronous operations, except that {!list} waits for its pool job.
    Stores:
    - run.json (metadata)
    - plan.md
*)

open Workspace_utils

(** Run metadata *)
type run_record = {
  task_id: string;
  agent_name: string option;
  plan: string;
  created_at: string;
  updated_at: string;
}

type error =
  | Invalid_task_id of { task_id : string; detail : string }
  | Missing_run of { task_id : string; path : string }
  | Invalid_run of { task_id : string; path : string }
  | Storage_failure of string

let error_to_string = function
  | Invalid_task_id { task_id; detail } ->
    Printf.sprintf "Invalid task_id %S: %s" task_id detail
  | Missing_run { task_id; path } ->
    Printf.sprintf
      "No execution run record exists yet for task %s (expected run.json at %s)."
      task_id path
  | Invalid_run { task_id; path } ->
    Printf.sprintf
      "Failed to parse run.json at %s (task %s) — file exists but \
       run_record_of_json returned None; check schema drift or truncated write"
      path task_id
  | Storage_failure detail -> detail

let validate_task_id task_id : (string, error) result =
  match Validation.Task_id.validate task_id with
  | Ok validated -> Ok (Validation.Task_id.to_string validated)
  | Error detail -> Error (Invalid_task_id { task_id; detail })

let run_record_to_json (r : run_record) : Yojson.Safe.t =
  `Assoc [
    ("task_id", `String r.task_id);
    ("agent_name", Json_util.string_opt_to_json r.agent_name);
    ("plan", `String r.plan);
    ("created_at", `String r.created_at);
    ("updated_at", `String r.updated_at);
  ]

(** What {!list} found: every run there is, and the most recently updated
    ones. *)
type run_listing = {
  total: int;
  shown: run_record list;
}

(* A plan can run to kilobytes and [get] reads it for one run, so a row of the
   listing carries the plan's length instead of its text. *)
let run_row_to_json (r : run_record) : Yojson.Safe.t =
  `Assoc [
    ("task_id", `String r.task_id);
    ("agent_name", Json_util.string_opt_to_json r.agent_name);
    ("plan_bytes", `Int (String.length r.plan));
    ("created_at", `String r.created_at);
    ("updated_at", `String r.updated_at);
  ]

let run_listing_to_json (l : run_listing) : Yojson.Safe.t =
  `Assoc [
    ("count", `Int l.total);
    ("shown", `Int (List.length l.shown));
    ("runs", `List (List.map run_row_to_json l.shown));
  ]

let run_record_of_json (json : Yojson.Safe.t) : run_record option =
  let task_id = Safe_ops.json_string_opt "task_id" json in
  let created_at = Safe_ops.json_string_opt "created_at" json in
  let updated_at = Safe_ops.json_string_opt "updated_at" json in
  match task_id, created_at, updated_at with
  | Some task_id, Some created_at, Some updated_at ->
    let agent_name = Safe_ops.json_string_opt "agent_name" json in
    let plan = Safe_ops.json_string ~default:"" "plan" json in
    Some { task_id; agent_name; plan; created_at; updated_at }
  | _ ->
    Otel_metric_store.inc_counter Otel_metric_store.metric_error_events ~labels:[("type", "parsing")] ();
    Log.Misc.error "run_of_json: missing required fields (task_id=%s created_at=%s updated_at=%s)"
      (match task_id with Some s -> s | None -> "(absent)")
      (match created_at with Some s -> s | None -> "(absent)")
      (match updated_at with Some s -> s | None -> "(absent)");
    None

let runs_dirname = "runs"

let runs_dir (config : config) =
  Filename.concat (masc_dir config) runs_dirname

let run_dir (config : config) task_id =
  Filename.concat (runs_dir config) task_id

let run_json_path config task_id =
  Filename.concat (run_dir config task_id) "run.json"

let plan_path config task_id =
  Filename.concat (run_dir config task_id) "plan.md"

let ensure_run_dir config task_id =
  let dir = run_dir config task_id in
  if not (Sys.file_exists dir) then mkdir_p dir

let read_text_file path =
  if Sys.file_exists path then
    Fs_compat.load_file path
  else
    ""

let write_text_file path content =
  mkdir_p (Filename.dirname path);
  Fs_compat.save_file path content

let write_run config (run : run_record) =
  match validate_task_id run.task_id with
  | Error _ as err -> err
  | Ok task_id ->
    let run = { run with task_id } in
    let path = run_json_path config task_id in
    match write_json_commit_result config path (run_record_to_json run) with
    | Error detail -> Error (Storage_failure detail)
    | Ok { mirror_error } ->
      Option.iter
        (fun detail -> Log.Misc.warn "run metadata committed; %s" detail)
        mirror_error;
      Ok ()

let read_run config task_id : (run_record, error) result =
  match validate_task_id task_id with
  | Error _ as err -> err
  | Ok task_id ->
    let path = run_json_path config task_id in
    if not (path_exists config path) then
      Error (Missing_run { task_id; path })
    else
      match run_record_of_json (read_json config path) with
      | Some r -> Ok r
      | None ->
        Error (Invalid_run { task_id; path })

(* Every writer of [run.json] runs inside this lock: the two that replace the
   record ([init], the bootstrap in [get]) and the one that rewrites its plan
   ([update_plan]). A replacement that ran beside a plan update could land
   between that update's read and its write, and the update then wrote back the
   record it had read, undoing the replacement. *)
let with_run_lock config ~task_id f =
  with_file_lock config (run_json_path config task_id) f

(* The caller holds the [run.json] lock. *)
let create_run_locked config ~task_id ~agent_name : (run_record, error) result =
  ensure_initialized config;
  ensure_run_dir config task_id;
  let created_at = Masc_domain.now_iso () in
  let run = {
    task_id;
    agent_name;
    plan = "";
    created_at;
    updated_at = created_at;
  } in
  (* Create default files *)
  let plan_file = plan_path config task_id in
  if not (path_exists config plan_file) then
    write_text_file plan_file "# Run Plan\n\n";
  write_run config run |> Result.map (fun () -> run)

let locked_run_result config ~task_id f : (run_record, string) result =
  try with_run_lock config ~task_id f |> Result.map_error error_to_string with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e -> Error (Printexc.to_string e)

(** Initialize run for task *)
let init config ~task_id ~agent_name : (run_record, string) result =
  match validate_task_id task_id with
  | Error err -> Error (error_to_string err)
  | Ok task_id ->
    locked_run_result config ~task_id (fun () ->
      create_run_locked config ~task_id ~agent_name)

(** Update plan.

    The read_run → modify → write_run sequence is a read-modify-write
    on [run.json]; two concurrent callers (different fibers handling
    [tool_run] MCP requests for the same task) would each read the
    same snapshot and the later writer would overwrite the earlier
    [plan] update.  Wrapped in a [with_file_lock] on [run.json] to
    serialise those writes.  The [plan.md] mirror at [plan_path] is a
    single full-content overwrite, so it does not need a separate
    lock — writing the mirror and the [run.json] record inside the
    same critical section keeps them consistent. *)
let update_plan config ~task_id ~content : (run_record, error) result =
  match validate_task_id task_id with
  | Error _ as err -> err
  | Ok task_id ->
    (try
       with_run_lock config ~task_id (fun () ->
         match read_run config task_id with
         | Error e -> Error e
         | Ok run ->
             let updated = { run with plan = content; updated_at = Masc_domain.now_iso () } in
             let path = plan_path config task_id in
             write_text_file path content;
             write_run config updated |> Result.map (fun () -> updated))
     with
     | Eio.Cancel.Cancelled _ as e -> raise e
     | e -> Error (Storage_failure (Printexc.to_string e)))

(** Get run details. Missing runs are bootstrapped so resume/read paths do
    not block autonomous keeper turns before any explicit masc_run_init call. *)
let get ?agent_name config ~task_id : (Yojson.Safe.t, string) result =
  match validate_task_id task_id with
  | Error err -> Error (error_to_string err)
  | Ok task_id ->
    (* The existence check and the creation share one critical section, so a run
       another caller creates and plans in between is read, not replaced. *)
    let read_or_create_run () =
      locked_run_result config ~task_id (fun () ->
        if path_exists config (run_json_path config task_id) then
          read_run config task_id
        else
          create_run_locked config ~task_id ~agent_name)
    in
    match read_or_create_run () with
    | Error e -> Error e
    | Ok run ->
      let plan_content =
        let text = read_text_file (plan_path config task_id) in
        if text = "" then run.plan else text
      in
      let json = `Assoc [
        ("run", run_record_to_json run);
        ("plan", `String plan_content);
      ] in
      Ok json

(* Most recently updated first. A timestamp that does not parse sorts after
   every one that does, so the run still shows and the order stays total. Equal
   instants fall back to the task id. *)
let newest_first (a, a_at) (b, b_at) =
  let by_id () = String.compare a.task_id b.task_id in
  match a_at, b_at with
  | Some x, Some y -> (match Float.compare y x with 0 -> by_id () | order -> order)
  | Some _, None -> -1
  | None, Some _ -> 1
  | None, None -> by_id ()

let rec take n = function
  | x :: rest when n > 0 -> x :: take (n - 1) rest
  | _ -> []

(** List runs: how many there are, and the [limit] most recently updated.
    One job off the main domain: every run a workspace ever had is read and
    decoded. *)
let list config ~limit : run_listing =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let dir = runs_dir config in
  if not (Sys.file_exists dir) then
    { total = 0; shown = [] }
  else
    let entries = Sys.readdir dir |> Array.to_list in
    let runs = List.filter_map (fun task_id ->
      let path = run_json_path config task_id in
      if path_exists config path then
        run_record_of_json (read_json config path)
      else None
    ) entries in
    let newest =
      runs
      |> List.map (fun run -> run, Masc_domain.parse_iso8601_opt run.updated_at)
      |> List.sort newest_first
      |> List.map fst
    in
    { total = List.length runs; shown = take limit newest }
