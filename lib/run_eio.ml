(** Execution Memory (Run) - Track task runs in .masc/runs/{task_id}

    Synchronous operations, except that {!list} waits for its pool job.
    Stores:
    - run.json (committed plan and metadata)
    - revisions/<number>.json (earlier records)
    - plan.md (local projection)
*)

open Workspace_utils
open Result.Syntax

(** Run metadata *)
type run_record = {
  task_id: string;
  agent_name: string option;
  plan: string;
  previous_revision: int option;
  created_at: string;
  updated_at: string;
}

type error =
  | Invalid_task_id of { task_id : string; detail : string }
  | Invalid_text of string
  | Missing_run of { task_id : string; path : string }
  | Missing_revision of { task_id : string; revision : int }
  | Invalid_run of { task_id : string; path : string }
  | Unreadable_run of string
  | Publication_refused of lease_commit_refusal
  | Storage_failure of string

let error_to_string = function
  | Invalid_task_id { task_id; detail } ->
    Printf.sprintf "Invalid task_id %S: %s" task_id detail
  | Invalid_text field ->
    Printf.sprintf "%s must be UTF-8 text without control characters other than newline, return or tab" field
  | Missing_run { task_id; path } ->
    Printf.sprintf
      "No execution run record exists yet for task %s (expected run.json at %s)."
      task_id path
  | Missing_revision { task_id; revision } ->
    Printf.sprintf "Task %s has no plan revision %d." task_id revision
  | Invalid_run { task_id; path } ->
    Printf.sprintf "Invalid run record for task %s at %s" task_id path
  | Publication_refused refusal -> lease_commit_refusal_to_string refusal
  | Unreadable_run detail | Storage_failure detail -> detail

(* A committed plan must be byte-for-byte the text that was accepted.
   Reject anything the workspace JSON encoder would change. *)
let preserves_text s = String.equal s (Safe_ops.sanitize_text_utf8 s)

let validate_task_id task_id : (string, error) result =
  match Validation.Task_id.validate task_id with
  | Ok validated -> Ok (Validation.Task_id.to_string validated)
  | Error detail -> Error (Invalid_task_id { task_id; detail })

let revision run = Option.fold ~none:0 ~some:succ run.previous_revision

let record_fields (r : run_record) = [
    ("task_id", `String r.task_id);
    ("agent_name", Json_encode.string_opt r.agent_name);
    ("plan", `String r.plan);
    ("created_at", `String r.created_at);
    ("updated_at", `String r.updated_at);
  ]

(* The initial record has no predecessor. Each later commit names the
   archived record it replaced. The public number is derived from that link. *)
let document run =
  let fields = record_fields run in
  match run.previous_revision with
  | None -> `Assoc fields
  | Some n -> `Assoc (("previous_revision", `Int n) :: fields)

let run_record_to_json run =
  `Assoc (("revision", `Int (revision run)) :: record_fields run)

type run_listing = {
  total: int;
  shown: run_record list;
  unreadable_count: int;
  unreadable_task_ids: string list;
}

(* A plan can run to kilobytes and [get] reads it for one run, so a row of the
   listing carries the plan's length instead of its text. *)
let run_row_to_json (r : run_record) : Yojson.Safe.t =
  `Assoc [
    ("task_id", `String r.task_id);
    ("agent_name", Json_encode.string_opt r.agent_name);
    ("revision", `Int (revision r));
    ("plan_bytes", `Int (String.length r.plan));
    ("created_at", `String r.created_at);
    ("updated_at", `String r.updated_at);
  ]

let run_listing_to_json (l : run_listing) : Yojson.Safe.t =
  `Assoc [
    ("count", `Int l.total);
    ("shown", `Int (List.length l.shown));
    ("runs", `List (List.map run_row_to_json l.shown));
    ("unreadable_count", `Int l.unreadable_count);
    ("unreadable_task_ids", `List (List.map (fun id -> `String id) l.unreadable_task_ids));
  ]

let run_record_of_json (json : Yojson.Safe.t) : run_record option =
  let ( let* ) = Option.bind in
  let* fields = Json_decode_fields.object_fields ~context:"task run"
      ~required:["task_id"; "created_at"; "updated_at"; "agent_name"; "plan"]
      ~optional:["previous_revision"] json |> Result.to_option in
  let* task_id = Safe_ops.json_string_opt "task_id" json in
  let* created_at = Safe_ops.json_string_opt "created_at" json in
  let* updated_at = Safe_ops.json_string_opt "updated_at" json in
  let* plan = Safe_ops.json_string_opt "plan" json in
  let* agent_name = match List.assoc_opt "agent_name" fields with
    | Some `Null -> Some None
    | Some (`String name) -> Some (Some name)
    | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) | None -> None in
  let* previous_revision = match List.assoc_opt "previous_revision" fields with
    | None -> Some None
    | Some (`Int n) when n >= 0 && n < max_int -> Some (Some n)
    | Some _ -> None in
  if List.for_all preserves_text [task_id; plan; created_at; updated_at]
     && Option.for_all preserves_text agent_name then
    Some { task_id; agent_name; plan; created_at; updated_at; previous_revision }
  else None

let runs_dirname = Masc_entry.(name Runs)

let runs_dir (config : config) =
  Filename.concat (masc_dir config) runs_dirname

(* Backend keys use ':' between path components. '~' is outside the task
   alphabet, so each namespace separator can be encoded in one byte. *)
let task_component = String.map (function ':' -> '~' | c -> c)

let task_of_component entry =
  let task_id = String.map (function '~' -> ':' | c -> c) entry in
  if String.equal (task_component task_id) entry
  then Result.to_option (validate_task_id task_id)
  else None

let run_dir (config : config) task_id =
  Filename.concat (runs_dir config) (task_component task_id)

let run_json_path config task_id =
  Filename.concat (run_dir config task_id) "run.json"

let plan_path config task_id =
  Filename.concat (run_dir config task_id) "plan.md"

let revisions_dir config task_id = Filename.concat (run_dir config task_id) "revisions"

let revision_path config task_id n =
  Filename.concat (revisions_dir config task_id) (string_of_int n ^ ".json")

let save config path run =
  match write_json_commit_result config path (document run) with
  | Error detail -> Error (Storage_failure detail)
  | Ok { mirror_error } ->
    Option.iter (fun detail -> Log.Misc.warn "run metadata committed; %s" detail) mirror_error;
    Ok ()

let read_record config ~task_id path =
  let invalid = Invalid_run { task_id; path } in
  match read_json_doc config path with
  | Error (Json_doc_unreadable detail) -> Error (Unreadable_run detail)
  | Error (Json_doc_unparsable _ | Json_doc_blank) -> Error invalid
  | Ok None -> Ok None
  | Ok (Some json) ->
    match run_record_of_json json with
    | Some run when String.equal run.task_id task_id -> Ok (Some run)
    | Some _ | None -> Error invalid

let current config task_id =
  let* head = read_record config ~task_id (run_json_path config task_id) in
  match head with
  | Some _ -> Ok head
  | None ->
      (* A server that still wrote plan.md first could leave it alone, and
         plan.md is never read as a revision. Only a
         committed run can have an archive. Starting again at zero would
         let the next save overwrite that history. *)
      match list_dir_result config (revisions_dir config task_id) with
      | Ok [] -> Ok None
      | Error detail -> Error (Unreadable_run detail)
      | Ok (_ :: _) ->
          Error (Unreadable_run
            (Printf.sprintf "Task %s has archived revisions but no current run.json" task_id))

let read_run config task_id =
  let* task_id = validate_task_id task_id in
  let* found = current config task_id in
  Option.to_result ~none:(Missing_run {task_id; path = run_json_path config task_id}) found

let with_run_lock config ~task_id f =
  try with_file_lock config (run_json_path config task_id) f with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | e -> Error (Storage_failure (Printexc.to_string e))

(* Only run.json publishes a new revision, so commit it before atomically
   updating the plan.md projection. A failed run.json commit leaves plan.md
   at the previously committed plan, while a failed plan.md write reports a
   storage failure after run.json committed. Until run.json succeeds, the
   archived copy has the same number as the head so a retry can replace it
   without hiding any earlier revision. Never read the Markdown projection
   to decide what committed. *)
let publish config ~previous run =
  let* previous_revision = match previous with
    | None -> Ok None
    | Some prior ->
      let n = revision prior in
      if n = max_int then Error (Storage_failure "run revision number exhausted")
      else
        let+ () = save config (revision_path config prior.task_id n) prior in
        Some n in
  let next = { run with previous_revision } in
  let* () = save config (run_json_path config next.task_id) next in
  let+ () =
    Fs_compat.save_file_atomic (plan_path config next.task_id) next.plan
    |> Result.map_error (fun detail -> Storage_failure detail)
  in
  next

let commit_locked config ~previous run =
  let path = run_json_path config run.task_id in
  match commit_under_held_lease config path (fun () -> publish config ~previous run) with
  | Error refusal -> Error (Publication_refused refusal)
  | Ok result -> result

let create_run_locked config ~task_id ~agent_name ~previous =
  let* () =
    if Option.for_all preserves_text agent_name then Ok () else Error (Invalid_text "agent_name") in
  ensure_initialized config;
  mkdir_p (run_dir config task_id);
  let created_at = Masc_domain.now_iso () in
  commit_locked config ~previous
    { task_id; agent_name; plan = ""; previous_revision = None; created_at; updated_at = created_at }

let init config ~task_id ~agent_name =
  let* task_id = validate_task_id task_id in
  with_run_lock config ~task_id (fun () ->
    let* previous = current config task_id in
    create_run_locked config ~task_id ~agent_name ~previous)

let update_plan config ~task_id ~revise =
  let* task_id = validate_task_id task_id in
  with_run_lock config ~task_id (fun () ->
    let* run = read_run config task_id in
    let plan = revise run in
    if not (preserves_text plan) then Error (Invalid_text "plan")
    else commit_locked config ~previous:(Some run)
      { run with plan; updated_at = Masc_domain.now_iso () })

(* Selecting an explicit revision never creates a run. Capture the head
   once: older records cannot be replaced once that head is committed. *)
let read_revision config ~task_id ~revision:number =
  let* task_id = validate_task_id task_id in
  let* head = current config task_id in
  match head with
  | None -> Error (Missing_revision { task_id; revision = number })
  | Some run when number < 0 || number > revision run ->
    Error (Missing_revision { task_id; revision = number })
  | Some run when number = revision run -> Ok run
  | Some _ ->
    let path = revision_path config task_id number in
    let* saved = read_record config ~task_id path in
    match saved with
    | Some run when revision run = number -> Ok run
    | Some _ | None -> Error (Invalid_run { task_id; path })

let get ?agent_name ?revision config ~task_id =
  let+ run = match revision with
    | Some number -> read_revision config ~task_id ~revision:number
    | None ->
      let* task_id = validate_task_id task_id in
      with_run_lock config ~task_id (fun () ->
        let* found = current config task_id in
        match found with
        | Some run -> Ok run
        | None -> create_run_locked config ~task_id ~agent_name ~previous:None)
  in
  `Assoc [("run", run_record_to_json run); ("plan", `String run.plan)]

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

(* Memory has no directory keys. Enumerate task components from its own
   records, including archives, even if the local mirror was never written. *)
let run_names config =
  let dir = runs_dir config in
  match config.backend with
  | FileSystem _ -> list_dir_result config dir
  | Memory _ ->
      let* root =
        Option.to_result ~none:"Run directory outside the workspace" (key_of_path config dir)
      in
      let prefix = root ^ ":" in
      let+ keys = backend_list_keys config ~prefix |> Result.map_error Backend_types.show_error in
      keys
      |> List.filter_map (fun key ->
          let relative = strip_prefix prefix key in
          Option.map (String.sub relative 0) (String.index_opt relative ':'))
      |> List.sort_uniq String.compare

(** One job off the main domain. An unreadable record has no trustworthy
    timestamp, so it cannot take a place in the newest-first list. *)
let list config ~limit : (run_listing, error) result =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ @@ fun () ->
  let* names = run_names config |> Result.map_error (fun detail -> Unreadable_run detail) in
  let runs, unreadable =
    List.filter_map task_of_component names
    |> List.fold_left (fun (runs, unreadable) task_id ->
      match current config task_id with
      | Ok (Some run) -> run :: runs, unreadable
      | Ok None -> runs, unreadable
      | Error error ->
          Log.Misc.warn "cannot list task run %s: %s" task_id (error_to_string error);
          runs, task_id :: unreadable) ([], [])
  in
  let shown =
    runs
    |> List.map (fun run -> run, Masc_domain.parse_iso8601_opt run.updated_at)
    |> List.sort newest_first
    |> List.take limit
    |> List.map fst
  in
  Ok { total = List.length runs; shown;
       unreadable_count = List.length unreadable;
       unreadable_task_ids = List.sort String.compare unreadable |> List.take limit }
