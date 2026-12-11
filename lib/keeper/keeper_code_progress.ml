let ( let* ) = Result.bind

type work_ref = {
  repository_id : string; repository_url : string; head_repository_url : string;
  branch : string; head : string;
}
type pull = {
  canonical_id : string; repository_url : string; head_repository_url : string;
  head_branch : string; head : string; title : string; body : string; draft : bool;
}
type pull_reader = config:Workspace.config -> work_ref -> (pull list, string) result
let pull_reader : pull_reader Atomic.t = Atomic.make
  (fun ~config:_ _ -> Error "fresh PR reader is not installed")
let install_pull_reader read = Atomic.set pull_reader read

type output =
  | Git_output of { identity : string; revision : string }
  | Pull_work_revision of { identity : string; revision : string }
type comparison = { outputs : output list; unresolved : string list }
let empty = { outputs = []; unresolved = [] }
let unresolved detail = { empty with unresolved = [detail] }
let combine a b = {outputs = a.outputs @ b.outputs; unresolved = a.unresolved @ b.unresolved}
let digest fields =
  fields |> List.map (fun value -> string_of_int (String.length value) ^ ":" ^ value)
  |> String.concat "" |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex
let same_repository a b =
  match Agent_observation.canonical_url_of_remote a, Agent_observation.canonical_url_of_remote b with
  | Some a, Some b -> String.equal a b
  | None, Some _ | Some _, None | None, None -> false
let pull_revision (pull : pull) =
  digest [pull.canonical_id; pull.repository_url; pull.head_repository_url;
    pull.head_branch; pull.head; pull.title; pull.body; string_of_bool pull.draft]
let matches_work (work : work_ref) (pull : pull) =
  same_repository work.repository_url pull.repository_url
  && same_repository work.head_repository_url pull.head_repository_url
  && String.equal work.branch pull.head_branch && String.equal work.head pull.head
let compare_pulls ~(work : work_ref) ~before ~after =
  match before, after with
  | Error detail, _ -> unresolved ("PR baseline unavailable: " ^ detail)
  | Ok _, Error detail -> unresolved ("PR completion read unavailable: " ^ detail)
  | Ok before, Ok after ->
    List.fold_left (fun result (pull : pull) ->
      if not (matches_work work pull) then
        combine result (unresolved (pull.canonical_id ^ ": PR does not identify the admitted checkout ref"))
      else
        let revision = pull_revision pull in
        match List.find_opt (fun (old : pull) -> String.equal old.canonical_id pull.canonical_id) before with
        | Some old when String.equal (pull_revision old) revision -> result
        | Some _ | None ->
          combine result {empty with outputs = [Pull_work_revision {identity = pull.canonical_id; revision}]})
      empty after

type checkout = {
  path : string; common_dir : string; branch : string; head : string; tree : string;
  origin : (string, string) result; remotes : string list;
}
type git_reader = path:string -> string list -> (string list, string) result
let one label = function
  | [value] when value <> "" -> Ok value
  | [] | _ :: _ -> Error (label ^ " did not return exactly one value")
let read_one read path args label =
  let* values = read ~path args in one label values
let inspect (read : git_reader) path =
  let* common_dir = read_one read path ["rev-parse"; "--path-format=absolute"; "--git-common-dir"] "Git common directory" in
  let* branch = read_one read path ["rev-parse"; "--abbrev-ref"; "HEAD"] "Git branch" in
  let* object_line = read_one read path ["show"; "--no-patch"; "--no-show-signature"; "--format=%H %T"; "HEAD"] "Git head/tree" in
  let* head, tree = match String.split_on_char ' ' object_line with
    | [head; tree] when head <> "" && tree <> "" -> Ok (head, tree)
    | [] | _ :: _ -> Error "Git head/tree shape is unreadable" in
  let origin = read_one read path ["remote"; "get-url"; "origin"] "Git origin" in
  let* names = read ~path ["remote"] in
  let* remotes = List.fold_left (fun acc name ->
    let* found = acc in
    let* remote = read_one read path ["remote"; "get-url"; name] "Git remote" in
    Ok (remote :: found)) (Ok []) names in
  Ok {path;common_dir;branch;head;tree;origin;remotes}

let scan_host root : (string list, string) result =
  match Keeper_playground_checkouts.discover ~root with
  | Error error -> Error (Keeper_playground_checkouts.scan_error_to_string error)
  | Ok (Keeper_playground_checkouts.Complete checkouts) ->
    Ok (List.map (fun (checkout : Keeper_playground_checkouts.checkout) -> checkout.absolute_path) checkouts)
  | Ok (Keeper_playground_checkouts.Partial _) -> Error "checkout discovery is partial"
let host_read ~path args = Repo_git.run_git ~cwd:path args
let observe_paths read paths =
  let* paths = paths () in
  Ok (List.map (fun path -> path, inspect read path) paths)

let changed_git ~keeper_name ~read (before : checkout) (after : checkout) =
  if not (String.equal before.common_dir after.common_dir) then
    unresolved (after.path ^ ": checkout repository identity changed")
  else if String.equal before.tree after.tree then empty
  else
    let range = before.head ^ ".." ^ after.head in
    match read ~path:after.path ["log"; "--no-show-signature"; "--format=%an%x00%cn"; range; "--"] with
    | Error detail -> unresolved (after.path ^ ": commit lineage unavailable: " ^ detail)
    | Ok rows ->
      let authors = List.fold_left (fun acc row ->
        let* authors = acc in
        match String.split_on_char '\000' row with
        | [author;committer] -> Ok ((author,committer)::authors)
        | [] | _ :: _ -> Error "commit identity shape is unreadable") (Ok []) rows in
      (match authors with
       | Error detail -> unresolved (after.path ^ ": " ^ detail)
       | Ok authors ->
         if List.exists (fun (author,committer) -> String.equal author keeper_name || String.equal committer keeper_name) authors then
           {empty with outputs = [Git_output {
             identity = "git:" ^ digest [after.common_dir; after.tree];
             revision = after.tree }]}
         else unresolved (after.path ^ ": changed Git content has no commit naming this Keeper"))

type reading = (string * (checkout, string) result) list
let compare_git ~keeper_name ~read before after =
  match before, after with
  | Error detail, _ -> unresolved ("Git baseline unavailable: " ^ detail)
  | Ok _, Error detail -> unresolved ("Git completion read unavailable: " ^ detail)
  | Ok before, Ok after ->
    let compared = List.fold_left (fun result (path, current) ->
      let next = match List.assoc_opt path before, current with
        | None, _ -> unresolved (path ^ ": checkout appeared after the admitted baseline")
        | Some (Error detail), _ -> unresolved (path ^ ": baseline unavailable: " ^ detail)
        | Some (Ok _), Error detail -> unresolved (path ^ ": completion read unavailable: " ^ detail)
        | Some (Ok old), Ok current -> changed_git ~keeper_name ~read old current in
      combine result next) empty after in
    List.fold_left (fun result (path, _) ->
      if List.mem_assoc path after then result
      else combine result (unresolved (path ^ ": checkout disappeared before completion"))) compared before

let remote_read endpoint ~path args =
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:Repo_git.inspection_timeout_sec endpoint in
  let argv = ["env";"GIT_NO_LAZY_FETCH=1";"GIT_OPTIONAL_LOCKS=0";"GIT_TERMINAL_PROMPT=0";
    "git";"--no-pager";"-c";"core.fsmonitor=false";"-C";path] @ args in
  match runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None ~argv ~env:[||] ~cwd:(Some path) with
  | Masc_exec.Sandbox_target.Transport_failed {reason;_} -> Error reason
  | Ran {status=Unix.WEXITED 0;stdout;_} -> Ok (String.split_on_char '\n' stdout |> List.filter (fun line -> line <> ""))
  | Ran {status=(Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _);stderr;_} -> Error ("Git read failed: " ^ stderr)

(* The authority is captured once; an observation cannot move to another guest. *)
let readers ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  match Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta () with
  | Error detail -> Error detail
  | Ok None ->
    let root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
    Ok (host_read, fun () -> scan_host root)
  | Ok (Some authority) ->
    let read ~path args = Keeper_sandbox_remote_lane.with_read_authority_endpoint authority ~config ~meta
      (fun endpoint -> remote_read endpoint ~path args) in
    let paths () =
      match Keeper_sandbox_remote_checkouts.discover_layout ~read_authority:authority
          ~timeout_sec:Keeper_sandbox_remote_checkouts.probe_budget_sec ~config ~meta () with
      | Error error -> Error (Keeper_playground_checkouts.scan_error_to_string error)
      | Ok {discovery=Keeper_playground_checkouts.Partial _;_} -> Error "endpoint checkout discovery is partial"
      | Ok {discovery=Keeper_playground_checkouts.Complete checkouts;_} ->
        Ok (List.map (fun (checkout : Keeper_playground_checkouts.checkout) -> checkout.absolute_path) checkouts) in
    Ok (read, paths)

let work_refs ~catalog (reading : (reading, string) result) =
  match catalog,reading with
  | Error detail,_ -> Error ("repository catalog unavailable: " ^ detail)
  | Ok _,Error detail -> Error detail
  | Ok catalog,Ok reading ->
    let rows = List.filter_map (function _,Ok row -> Some row | _,Error _ -> None) reading in
    Ok (List.concat_map (fun (row : checkout) ->
      match row.origin with
      | Error _ -> []
      | Ok origin ->
        if String.equal row.branch "HEAD" then []
        else List.filter_map (fun (repo : Repo_manager_types.repository) ->
          if List.exists (same_repository repo.url) row.remotes then
            Some {repository_id=repo.id;repository_url=repo.url;head_repository_url=origin;branch=row.branch;head=row.head}
          else None) catalog) rows)


type scope_observation = {
  readers : (git_reader * (unit -> (string list,string) result),string) result;
  before : (reading,string) result;
}
type observation = {
  config : Workspace.config; keeper_name : string; started : Patchbay_runtime.started_turn;
  scopes : scope_observation list;
  pulls : (work_ref * (pull list,string) result) list;
  pull_problems : string list;
}
let protected_read f =
  try f () with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | error -> Error (Printexc.to_string error)
let capture_scope readers =
  {readers;before=protected_read (fun () -> Result.bind readers (fun (read,paths) -> observe_paths read paths))}
let native_paths ~config ~keeper_name () =
  let* roots = Keeper_native_cwd.existing_private_workspaces
      ~config_dir:(Env_config_core.masc_config_dir_opt ())
      ~base_path:config.Workspace.base_path ~keeper_name in
  List.fold_left (fun result root ->
    let* paths = result in let* found = scan_host root in Ok (found @ paths)) (Ok []) roots
let begin_turn ~config ~(meta : Keeper_meta_contract.keeper_meta) started =
  if not (Patchbay_runtime.started_by_active_cable started) then None
  else
    let scopes = [
      capture_scope (protected_read (fun () -> readers ~config ~meta));
      capture_scope (Ok (host_read,native_paths ~config ~keeper_name:meta.name))] in
    let catalog = Repo_store.load_all ~base_path:config.Workspace.base_path in
    let refs,problems = List.fold_left (fun (refs,problems) scope ->
      match work_refs ~catalog scope.before with
      | Error detail -> refs,detail::problems
      | Ok more -> more @ refs,problems) ([],[]) scopes in
    let refs = List.sort_uniq Stdlib.compare refs in
    let pulls = List.map (fun work -> work,protected_read (fun () -> (Atomic.get pull_reader) ~config work)) refs in
    Some {config;keeper_name=meta.name;started;scopes;pulls;pull_problems=problems}

let finish_turn observation =
  let comparison = List.fold_left (fun result scope ->
    let next = match scope.readers with
      | Error detail -> unresolved detail
      | Ok (read,paths) ->
        let after = protected_read (fun () -> observe_paths read paths) in
        compare_git ~keeper_name:observation.keeper_name ~read scope.before after in
    combine result next) empty observation.scopes in
  let comparison = List.fold_left (fun result (work,before) ->
    let after = protected_read (fun () -> (Atomic.get pull_reader) ~config:observation.config work) in
    combine result (compare_pulls ~work ~before ~after)) comparison observation.pulls in
  let comparison = List.fold_left (fun result detail ->
    combine result (unresolved ("PR work correlation unavailable: " ^ detail))) comparison observation.pull_problems in
  List.iter (function
    | Git_output {identity;revision} | Pull_work_revision {identity;revision} ->
      Patchbay_runtime.record_turn_progress observation.started ~event_id:identity ~revision_digest:revision)
    comparison.outputs;
  List.iter (fun detail -> Log.Keeper.warn ~keeper_name:observation.keeper_name
    "code output observation unresolved: %s" detail) comparison.unresolved

module For_testing = struct
  let observe_host ~root ~keeper_name ~before =
    let initial = observe_paths host_read (fun () -> scan_host root) in
    before ();
    let after = observe_paths host_read (fun () -> scan_host root) in
    compare_git ~keeper_name ~read:host_read initial after
end
