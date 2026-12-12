let ( let* ) = Result.bind

module Evidence = Patchbay_code_obligation
module D = Evidence
open D
type work_ref = D.work_ref
type pull = D.pull
type pull_reader =
  | Reader_not_declared
  | Reader_unavailable of string
  | Read_pulls of (work_ref -> (pull list, string) result)
type pull_provider = config:Workspace.config -> pull_reader
let pull_reader : pull_provider Atomic.t = Atomic.make (fun ~config:_ -> Reader_not_declared)
let install_pull_reader read = Atomic.set pull_reader read

type output =
  | Git_output of { identity : string; revision : string }
  | Pull_work_revision of { identity : string; revision : string }
type comparison = { outputs : output list; unresolved : D.unresolved list }
let empty = { outputs = []; unresolved = [] }
let unresolved detail = { empty with unresolved = [D.Source_unreadable detail] }
let unattestable detail = { empty with unresolved = [D.Baseline_unattestable detail] }
let combine a b = {outputs = a.outputs @ b.outputs; unresolved = a.unresolved @ b.unresolved}
let digest fields =
  fields |> List.map (fun value -> string_of_int (String.length value) ^ ":" ^ value)
  |> String.concat "" |> Agent_core_sha256.digest_string |> Agent_core_sha256.to_hex
let same_repository a b =
  match Agent_observation.canonical_url_of_remote a, Agent_observation.canonical_url_of_remote b with
  | Some a, Some b -> String.equal a b
  | None, Some _ | Some _, None | None, None -> false
let pull_metadata (pull : pull) =
  [pull.canonical_id; pull.repository_url; Option.value pull.head_repository_url ~default:"";
   pull.head_branch; pull.title; pull.body; string_of_bool pull.draft;
   (match pull.state with D.Open -> "open" | D.Closed -> "closed" | D.Merged -> "merged")]

let pull_revision (pull : pull) = digest (pull_metadata pull @ Option.to_list pull.head_tree)

let same_pull_content (before : pull) (after : pull) =
  if pull_metadata before <> pull_metadata after then Ok false else
  match before.head_tree, after.head_tree with
  | Some left, Some right when String.equal before.head after.head && not (String.equal left right) ->
      Error ("Conflicting trees for the same PR head on " ^ after.canonical_id)
  | Some left, Some right -> Ok (String.equal left right)
  | None, _ | Some _, None ->
      if String.equal before.head after.head then Ok true
      else Error ("The tree of the changed PR head is unavailable for " ^ after.canonical_id)

let matches_work (work : work_ref) (pull : pull) =
  same_repository work.repository_url pull.repository_url
  && Option.fold ~none:false ~some:(same_repository work.head_repository_url) pull.head_repository_url
  && String.equal work.branch pull.head_branch && String.equal work.head pull.head
let ambiguous_work (work:work_ref) (pull:pull) =
  same_repository work.repository_url pull.repository_url
  && pull.head_repository_url=None && pull.head_branch=work.branch && pull.head=work.head
let compare_pulls ~(work : work_ref) ~before ~after =
  match before, after with
  | Error detail, _ -> unattestable ("PR baseline unavailable: " ^ detail)
  | Ok _, Error detail -> unresolved ("PR completion read unavailable: " ^ detail)
  | Ok before, Ok after ->
    List.fold_left (fun result (pull : pull) ->
      if ambiguous_work work pull then
        combine result (unattestable (pull.canonical_id ^ ": provider no longer identifies the matching head repository"))
      else if not (matches_work work pull) then result
      else
        let previous = List.find_opt (fun (old : pull) -> String.equal old.canonical_id pull.canonical_id) before in
        match Option.fold ~none:(Ok false) ~some:(fun old -> same_pull_content old pull) previous with
        | Ok true -> result
        | Error detail -> combine result (unresolved detail)
        | Ok false -> combine result {empty with outputs =
            [Pull_work_revision {identity = pull.canonical_id; revision=pull_revision pull}]})
      empty after

type checkout = D.checkout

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
  let* known_heads = read ~path ["rev-list";"--all";"--no-walk"] in
  let* names = read ~path ["remote"] in
  let* origin = if List.mem "origin" names then
      Result.map Option.some (read_one read path ["remote";"get-url";"origin"] "Git origin")
    else Ok None in
  let* remotes = List.fold_left (fun acc name ->
    let* found = acc in
    let* remote = read_one read path ["remote"; "get-url"; name] "Git remote" in
    Ok (remote :: found)) (Ok []) names in
  Ok {path;common_dir;branch;head;tree;origin;remotes;known_heads}

let scan_host root : (string list, string) result =
  match Keeper_playground_checkouts.discover ~root with
  | Error (Keeper_playground_checkouts.Root_missing _) -> Ok []
  | Error ((Keeper_playground_checkouts.Root_not_directory _ | Root_unreadable _ | Root_probe_unreachable _) as error) -> Error (Keeper_playground_checkouts.scan_error_to_string error)
  | Ok (Keeper_playground_checkouts.Complete checkouts) ->
    Ok (List.map (fun (checkout : Keeper_playground_checkouts.checkout) -> checkout.absolute_path) checkouts)
  | Ok (Keeper_playground_checkouts.Partial _) -> Error "checkout discovery is partial"
let observe_paths read paths =
  let* paths = paths () in
  Ok (List.map (fun path -> path, inspect read path) paths)

let changed_git ~keeper_name ~read (before : checkout) (after : checkout) =
  if not (String.equal before.common_dir after.common_dir) then
    unresolved (after.path ^ ": checkout repository identity changed")
  else if String.equal before.tree after.tree then empty
  else

    let args = ["log"; "--no-show-signature"; "--format=%H%x00%T%x00%an%x00%cn%x00%P"; after.head; "--not"]
      @ List.sort_uniq String.compare (before.head :: before.known_heads) @ ["--"] in
    match read ~path:after.path args with
    | Error detail -> unresolved (after.path ^ ": commit lineage unavailable: " ^ detail)
    | Ok rows ->
      let commits = List.fold_left (fun acc row ->
        let* commits = acc in
        match String.split_on_char '\000' row with
        | [oid;tree;author;committer;parents] ->
          Ok ((oid,tree,author,committer,String.split_on_char ' ' parents |> List.filter ((<>) ""))::commits)
        | [] | _ :: _ -> Error "commit identity shape is unreadable") (Ok []) rows in
      let changed_by_keeper = Result.bind commits (fun commits ->
        List.fold_left (fun result (_oid,tree,author,committer,parents) ->
          let* found = result in
          (* The Keeper Git environment sets both names to the Keeper's exact
             name. A checkout may also contain a collaborator's commits. *)
          if not (String.equal author keeper_name || String.equal committer keeper_name) then Ok found
          else match parents with
          | [] ->
            let* entries = read ~path:after.path ["ls-tree";tree] in
            Ok (found || entries <> [])
          | parent :: _ ->
            (* An authored merge that changes the first-parent tree is real
               integration work, even when its input commits have other authors. *)
            let* parent_tree = read_one read after.path ["rev-parse";parent ^ "^{tree}"] "parent tree" in
            Ok (found || not (String.equal parent_tree tree))) (Ok false) commits) in
      (match changed_by_keeper with
       | Error detail -> unresolved (after.path ^ ": " ^ detail)
       | Ok true -> {empty with outputs = [Git_output {
           identity = "git:" ^ digest [after.common_dir;after.head]; revision = after.tree }]}
       | Ok false -> empty)

type reading = (string * (checkout, string) result) list
let compare_git ~keeper_name ~read before after =
  match before, after with
  | Error detail, _ -> unattestable ("Git baseline unavailable: " ^ detail)
  | Ok _, Error detail -> unresolved ("Git completion read unavailable: " ^ detail)
  | Ok before, Ok after ->
    let compared = List.fold_left (fun result (path, current) ->
      let next = match List.assoc_opt path before, current with
        | None, _ -> unattestable (path ^ ": checkout appeared after the admitted baseline")
        | Some (Error detail), _ -> unattestable (path ^ ": baseline unavailable: " ^ detail)
        | Some (Ok _), Error detail -> unresolved (path ^ ": completion read unavailable: " ^ detail)
        | Some (Ok old), Ok current -> changed_git ~keeper_name ~read old current in
      combine result next) empty after in
    List.fold_left (fun result (path, _) ->
      if List.mem_assoc path after then result
      else combine result (unattestable (path ^ ": checkout disappeared before completion"))) compared before

type raw_reader = timeout_sec:float -> path:string -> string list -> (string list,string) result
type source_reader = {
  scope : D.scope; raw_read : raw_reader; paths : unit -> (string list,string) result;
}
let protected_read f =
  try f () with
  | Eio.Cancel.Cancelled _ as error -> raise error
  | error -> Error (Printexc.to_string error)
let budgeted raw =
  let budget = Repo_git.Inspection_budget.create () in
  fun ~path args ->
    let* timeout_sec = Repo_git.Inspection_budget.remaining_timeout budget in
    protected_read (fun () -> raw ~timeout_sec ~path args)
let host_raw ~timeout_sec ~path args = Repo_git.run_git ~timeout_sec ~cwd:path args
let remote_raw authority ~config ~meta ~timeout_sec ~path args =
  Keeper_sandbox_remote_lane.with_read_authority_endpoint ~timeout_sec authority ~config ~meta
    (fun endpoint ->
      let runner = Keeper_sandbox_remote.runner ~timeout_sec endpoint in
      let argv = ["env";"GIT_NO_LAZY_FETCH=1";"GIT_OPTIONAL_LOCKS=0";"GIT_TERMINAL_PROMPT=0";
        "git";"--no-pager";"-c";"core.fsmonitor=false";"-C";path] @ args in
      match runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None ~argv ~env:[||] ~cwd:(Some path) with
      | Masc_exec.Sandbox_target.Transport_failed {reason;_} -> Error reason
      | Ran {status=Unix.WEXITED 0;stdout;_} -> Ok (String.split_on_char '\n' stdout |> List.filter ((<>) ""))
      | Ran {status=(Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _);stderr;_} ->
        Error ("Git read failed: " ^ stderr))
let native_paths ~config ~keeper_name () =
  let* roots = Keeper_native_cwd.existing_private_workspaces
      ~config_dir:(Env_config_core.masc_config_dir_opt ())
      ~base_path:config.Workspace.base_path ~keeper_name in
  List.fold_left (fun result root -> let* paths = result in let* found = scan_host root in Ok (found @ paths)) (Ok []) roots
let source_readers ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  let native = {scope=D.Native_clients;raw_read=host_raw;paths=native_paths ~config ~keeper_name:meta.name} in
  match protected_read (fun () -> Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta ()) with
  | Error detail -> [native],[detail]
  | Ok None ->
    let root = Keeper_sandbox.host_root_abs_of_meta ~config meta in
    [{scope=D.Host;raw_read=host_raw;paths=(fun () -> scan_host root)};native],[]
  | Ok (Some authority) ->
    let scope = D.Endpoint (digest [Yojson.Safe.to_string (Keeper_sandbox_remote_lane.read_authority_identity authority)]) in
    let paths () =
      match Keeper_sandbox_remote_checkouts.discover_layout ~read_authority:authority
          ~timeout_sec:Keeper_sandbox_remote_checkouts.probe_budget_sec ~config ~meta () with
      | Error (Keeper_playground_checkouts.Root_missing _) -> Ok []
      | Error ((Keeper_playground_checkouts.Root_not_directory _ | Root_unreadable _ | Root_probe_unreachable _) as error) -> Error (Keeper_playground_checkouts.scan_error_to_string error)
      | Ok {discovery=Keeper_playground_checkouts.Partial _;_} -> Error "endpoint checkout discovery is partial"
      | Ok {discovery=Keeper_playground_checkouts.Complete checkouts;_} ->
        Ok (List.map (fun (checkout : Keeper_playground_checkouts.checkout) -> checkout.absolute_path) checkouts) in
    [{scope;raw_read=remote_raw authority ~config ~meta;paths};native],[]
let read_source source =
  let* paths = protected_read source.paths in
  let read = budgeted source.raw_read in
  List.fold_left (fun result path ->
    let* rows = result in let* row = inspect read path in Ok (row::rows)) (Ok []) paths
let work_refs ~catalog checkouts =
  List.concat_map (fun (row : checkout) ->
    match row.origin with
    | None -> []
    | Some origin ->
      if String.equal row.branch "HEAD" then []
      else List.filter_map (fun (repo : Repo_manager_types.repository) ->
        if List.exists (same_repository repo.url) row.remotes then
          Some {repository_id=repo.id;repository_url=repo.url;head_repository_url=origin;branch=row.branch;head=row.head}
        else None) catalog) checkouts
let configured_reader ~config =
  match protected_read (fun () -> Ok ((Atomic.get pull_reader) ~config)) with
  | Ok reader -> reader
  | Error detail -> Reader_unavailable detail

let read_pulls reader work = match reader with
  | Reader_not_declared -> Error "the admitted PR reader is no longer declared"
  | Reader_unavailable detail -> Error detail
  | Read_pulls read -> protected_read (fun () -> read work)

type observation = {
  config : Workspace.config; started : Patchbay_runtime.started_turn;
  meta : Keeper_meta_contract.keeper_meta; mutable descriptor : D.descriptor;
  mutable emitted : Patchbay_signal.causal_root list;
  mutex : Eio.Mutex.t;
}
let capture_turn ~config ~(meta : Keeper_meta_contract.keeper_meta) started =
  if not (Patchbay_runtime.started_by_active_cable started) then None
  else
    let began_at = Time_compat.now () in
    let sources,source_errors = source_readers ~config ~meta in
    let git,unknown = List.fold_left (fun (git,unknown) source ->
      match read_source source with
      | Ok checkouts -> ({D.scope=source.scope;checkouts;ending=[]}::git),unknown
      | Error detail -> git,D.Baseline_unattestable detail::unknown)
      ([],List.map (fun detail -> D.Baseline_unattestable detail) source_errors) sources in
    let checkouts = List.concat_map (fun (g:D.git_baseline) -> g.checkouts) git in
    let pulls,unknown =
      if not (List.exists (fun (row:checkout) -> Option.is_some row.origin) checkouts) then [],unknown
      else match configured_reader ~config with
      | Reader_not_declared -> [],unknown
      | (Reader_unavailable _ | Read_pulls _) as reader ->
          match protected_read (fun () -> Repo_store.load_all ~base_path:config.Workspace.base_path) with
          | Error detail -> [],D.Baseline_unattestable ("PR repository catalog unavailable: " ^ detail)::unknown
          | Ok catalog ->
              let refs = work_refs ~catalog checkouts |> List.sort_uniq Stdlib.compare in
              List.fold_left (fun (rows,unknown) work ->
                match read_pulls reader work with
                | Ok pulls -> {D.work;end_work=work;pulls}::rows,unknown
                | Error detail -> rows,D.Baseline_unattestable ("PR baseline unavailable: " ^ detail)::unknown)
                ([],unknown) refs in
    Some {config;started;meta;emitted=[];mutex=Eio.Mutex.create ();descriptor={
      D.keeper_name=meta.name;turn_ref=(Patchbay_runtime.prepare_turn_closure ~now:began_at ~keeper_name:meta.name ~started:(Some started)).event.event_id;began_at;ended_at=began_at;baseline_unknown=unknown;git;pulls}}
let source_for sources scope =
  List.find_opt (fun source -> source.scope=scope) sources
let freeze_end observation =
  let sources,errors = source_readers ~config:observation.config ~meta:observation.meta in
  let git,unknown = List.fold_left (fun (frozen,unknown) (baseline:D.git_baseline) ->
    match source_for sources baseline.scope with
    | None -> baseline::frozen,D.Baseline_unattestable "the admitted code source route changed"::unknown
    | Some source ->
      let read = budgeted source.raw_read in
      let ending,unknown = List.fold_left (fun (refs,unknown) (old:checkout) ->
        let value =
          let* head = read_one read old.path ["rev-parse";"HEAD"] "closing Git head" in
          let* branch = read_one read old.path ["rev-parse";"--abbrev-ref";"HEAD"] "closing Git branch" in
          let* names = read ~path:old.path ["remote"] in
          let* origin = if List.mem "origin" names then
              Result.map Option.some (read_one read old.path ["remote";"get-url";"origin"] "closing Git origin")
            else Ok None in
          Ok ({D.path=old.path;head;branch;origin},origin=old.origin) in
        match value with
        | Ok (reference,true) -> reference::refs,unknown
        | Ok (reference,false) -> reference::refs,
            D.Baseline_unattestable "the owned Git work's remote identity changed during this source observation"::unknown
        | Error detail -> refs,D.Baseline_unattestable ("closing Git ref unavailable: " ^ detail)::unknown)
        ([],unknown) baseline.checkouts in
      let unknown = match protected_read source.paths with
        | Error detail -> D.Baseline_unattestable ("closing checkout inventory unavailable: " ^ detail)::unknown
        | Ok paths -> List.fold_left (fun unknown path ->
            if List.exists (fun (row:checkout) -> row.path=path) baseline.checkouts then unknown
            else D.Baseline_unattestable (path ^ ": checkout appeared without an admitted baseline")::unknown) unknown paths in
      {baseline with ending}::frozen,unknown)
    ([],observation.descriptor.baseline_unknown @ List.map (fun detail -> D.Baseline_unattestable detail) errors)
    observation.descriptor.git in
  let pulls = List.filter_map (fun (baseline:D.pull_baseline) ->
    let replacement = List.find_map (fun (git:D.git_baseline) ->
      List.find_map (fun (old:checkout) ->
        if String.equal old.branch baseline.work.branch && String.equal old.head baseline.work.head
           && Option.fold ~none:false ~some:(same_repository baseline.work.head_repository_url) old.origin
        then Option.map (fun (ending:D.end_ref) ->
          if ending.origin=old.origin then Some {baseline.work with branch=ending.branch;head=ending.head}
          else None)
          (List.find_opt (fun (ending:D.end_ref) -> ending.path=old.path) git.ending)
        else None) git.checkouts) git in
    match replacement with None -> Some baseline | Some None -> None | Some (Some end_work) -> Some {baseline with end_work})
    observation.descriptor.pulls in
  {observation.descriptor with git;pulls;ended_at=Time_compat.now ();baseline_unknown=unknown}
let freeze_end_safe observation =
  match protected_read (fun () -> Ok (freeze_end observation)) with
  | Ok descriptor -> descriptor
  | Error detail ->
    {observation.descriptor with ended_at=Time_compat.now ();
      baseline_unknown=D.Baseline_unattestable ("source boundary unavailable: " ^ detail)
        ::observation.descriptor.baseline_unknown}
let inspect_frozen read (old:checkout) (ending:D.end_ref) =
  let* common_dir = read_one read old.path ["rev-parse";"--path-format=absolute";"--git-common-dir"] "Git repository" in
  if common_dir <> old.common_dir then Error "Git repository identity changed"
  else
    let* tree = read_one read old.path ["rev-parse";ending.head ^ "^{tree}"] "immutable closing tree" in
    Ok {old with head=ending.head;branch=ending.branch;origin=ending.origin;tree}
let compare_pull_window (descriptor:D.descriptor) (baseline:D.pull_baseline) after =
  match after with
  | Error detail -> unresolved ("PR closing read unavailable: " ^ detail)
  | Ok after ->
    let relevant = List.filter (fun pull -> matches_work baseline.end_work pull || ambiguous_work baseline.end_work pull) after in
    let in_window,unknown = List.partition (fun (pull:pull) ->
      pull.updated_at <= descriptor.ended_at
      || List.exists (fun (old:pull) -> old.canonical_id=pull.canonical_id
           && same_pull_content old pull = Ok true) baseline.pulls) relevant in
    let result = compare_pulls ~work:baseline.end_work ~before:(Ok baseline.pulls) ~after:(Ok in_window) in
    let result = List.fold_left (fun result (pull:pull) ->
      combine result (unattestable (pull.canonical_id ^ ": provider content changed after this turn's boundary"))) result unknown in
    if baseline.work.branch=baseline.end_work.branch then result
    else
      let outputs,rejected = List.partition (function
        | Git_output _ -> true
        | Pull_work_revision {identity;_} ->
          List.exists (fun (pull:pull) -> pull.canonical_id=identity
            && (List.exists (fun (old:pull) -> old.canonical_id=identity) baseline.pulls
                || pull.created_at >= descriptor.began_at)) in_window) result.outputs in
      if rejected=[] then {result with outputs}
      else combine {result with outputs}
          (unattestable "PR on the new branch predates the admitted source baseline")

let evaluate_details ~config (descriptor:D.descriptor) =
  match Keeper_meta_store.read_effective_meta_presence config descriptor.keeper_name with
  | Error detail -> unresolved ("Keeper source metadata unreadable: " ^ detail),descriptor
  | Ok Keeper_meta_store.Meta_absent -> unattestable "the source Keeper no longer exists",descriptor
  | Ok (Meta_not_current detail) -> unresolved ("Keeper source metadata cannot be decoded: " ^ detail),descriptor
  | Ok (Meta_present meta) ->
    let sources,errors = source_readers ~config ~meta in
    let initial = {empty with unresolved=descriptor.baseline_unknown} in
    let result,git = List.fold_left (fun (result,frozen) (baseline:D.git_baseline) ->
      if baseline.checkouts=[] then result,baseline::frozen
      else match source_for sources baseline.scope with
      | None ->
        let detail = match errors with [] -> "code source route changed" | values -> String.concat "; " values in
        combine result (unresolved detail),baseline::frozen
      | Some source ->
        let owned_paths = protected_read source.paths in
        let read = budgeted source.raw_read in
        let result,checkouts = List.fold_left (fun (result,checkouts) (old:checkout) ->
          match owned_paths with
          | Error detail -> combine result (unresolved detail),old::checkouts
          | Ok paths when not (List.mem old.path paths) ->
            combine result (unresolved (old.path ^ ": admitted checkout is not currently observable in its owned source")),old::checkouts
          | Ok _ ->
          match List.find_opt (fun (ending:D.end_ref) -> ending.path=old.path) baseline.ending with
          | None -> combine result (unattestable (old.path ^ ": no immutable closing ref")),old::checkouts
          | Some ending ->
            match inspect_frozen read old ending with
            | Error detail -> combine result (unresolved (old.path ^ ": " ^ detail)),old::checkouts
            | Ok after ->
              let next = changed_git ~keeper_name:descriptor.keeper_name ~read old after in
              let after = {after with known_heads=List.sort_uniq String.compare (old.head::after.head::old.known_heads)} in
              combine result next,after::checkouts) (result,[]) baseline.checkouts in
        result,{baseline with checkouts;ending=[]}::frozen) (initial,[]) descriptor.git in
    let result,pulls = List.fold_left (fun (result,next) (baseline:D.pull_baseline) ->
      match read_pulls (configured_reader ~config) baseline.end_work with
      | Error detail -> combine result (unresolved ("PR closing read unavailable: " ^ detail)),baseline::next
      | Ok after ->
        combine result (compare_pull_window descriptor baseline (Ok after)),
        {D.work=baseline.end_work;end_work=baseline.end_work;pulls=after}::next)
      (result,[]) descriptor.pulls in
    result,{descriptor with git;pulls;began_at=descriptor.ended_at;baseline_unknown=[]}
let evaluate_details_safe ~config descriptor =
  match protected_read (fun () -> Ok (evaluate_details ~config descriptor)) with
  | Ok result -> result
  | Error detail -> unresolved ("code source read failed: " ^ detail),descriptor
let evaluate_safe ~config descriptor = fst (evaluate_details_safe ~config descriptor)

let roots outputs =
  List.map (function Git_output {identity;revision} | Pull_work_revision {identity;revision} ->
    {Patchbay_signal.root_event_id=identity;revision_digest=revision;visits=[]}) outputs
let resolution comparison =
  match comparison.outputs with
  | _::_ -> Patchbay_runtime.Code_produced (roots comparison.outputs)
  | [] ->
    match comparison.unresolved with
    | [] -> Patchbay_runtime.Code_proven_empty
    | reasons ->
      if List.exists (function D.Source_unreadable _ -> true | D.Baseline_unattestable _ -> false) reasons
      then Patchbay_runtime.Code_waiting reasons
      else Patchbay_runtime.Code_unattestable reasons
let report error = Log.Keeper.warn "code source state unavailable: %s" (Patchbay_runtime.emit_error_to_string error)
let admit ~config ?code_turn_ref closed =
  match Patchbay_runtime.admit_turn_closure ~config ?code_turn_ref closed with
  | Ok () -> Patchbay_runtime.Closure_admitted closed
  | Error error -> report error; Patchbay_runtime.Closure_awaiting_source
let close_turn_unlocked ~config observation (closed:Patchbay_runtime.closed_turn) =
  match observation with
  | None -> admit ~config closed
  | Some observation when Patchbay_runtime.turn_has_committed_progress observation.started ->
    admit ~config ~code_turn_ref:observation.descriptor.turn_ref {closed with event={closed.event with
      causes=Patchbay_signal.merge_causal_roots (closed.event.causes @ observation.emitted)}}
  | Some observation ->
    let closed = {closed with event={closed.event with
      causes=Patchbay_signal.merge_causal_roots (closed.event.causes @ observation.emitted)}} in
    let descriptor = freeze_end_safe observation in
    let comparison = evaluate_safe ~config descriptor in
    match resolution comparison with
    | Patchbay_runtime.Code_proven_empty -> admit ~config ~code_turn_ref:observation.descriptor.turn_ref closed
    | Code_produced causes -> admit ~config ~code_turn_ref:observation.descriptor.turn_ref {closed with event={closed.event with causes=Patchbay_signal.merge_causal_roots (closed.event.causes @ causes)}}
    | (Code_waiting reasons | Code_unattestable reasons) as decision ->
      let status = match decision with
        | Code_waiting _ -> D.Waiting_on_source reasons
        | Code_unattestable _ -> D.Unattestable reasons
        | Code_proven_empty | Code_produced _ -> D.Unattestable reasons in
      (match Patchbay_runtime.park_code_source ~config closed {D.descriptor;status} with
       | Ok () -> () | Error error -> report error);
      Patchbay_runtime.Closure_awaiting_source
let sample_tool_unlocked observation ~observed_at (event:Patchbay_signal.trigger_envelope) =
  let descriptor = freeze_end_safe observation in
  let comparison,next = evaluate_details_safe ~config:observation.config descriptor in
  if comparison.unresolved=[] then observation.descriptor <- next;
  let event = {event with causes=Patchbay_signal.merge_causal_roots (event.causes @ observation.emitted)} in
  match resolution comparison with
  | Patchbay_runtime.Code_proven_empty -> Patchbay_runtime.Admit_code_tool_source {turn_ref=observation.descriptor.turn_ref;event}
  | Code_produced fresh ->
    (* A later sample or turn close can see the same output after cancellation.
       Merging by event and revision preserves its visits exactly once. *)
    observation.emitted <- Patchbay_signal.merge_causal_roots (observation.emitted @ fresh);
    Admit_code_tool_source {turn_ref=observation.descriptor.turn_ref;event={event with causes=Patchbay_signal.merge_causal_roots (event.causes @ fresh)}}
  | (Code_waiting reasons | Code_unattestable reasons) as decision ->
    let status = match decision with
      | Code_waiting _ -> D.Waiting_on_source reasons
      | Code_unattestable _ -> D.Unattestable reasons
      | Code_proven_empty | Code_produced _ -> D.Unattestable reasons in
    (match Patchbay_runtime.park_code_source ~config:observation.config {observed_at;event;profile_group=None;required_task=Patchbay_runtime.required_task_revision observation.started;required_board=Patchbay_runtime.required_board_work observation.started;required_measurements=Patchbay_runtime.required_measurement_work observation.started} {D.descriptor;status} with
     | Ok () -> () | Error error -> report error);
    Tool_source_awaiting_evidence

let close_turn ~config observation closed =
  match observation with
  | None -> close_turn_unlocked ~config None closed
  | Some value -> Eio.Mutex.use_ro value.mutex (fun () -> close_turn_unlocked ~config observation closed)
let sample_tool observation ~observed_at event =
  Eio.Mutex.use_ro observation.mutex (fun () -> sample_tool_unlocked observation ~observed_at event)

let begin_turn ~config ~meta started =
  let observed = capture_turn ~config ~meta started in
  Option.iter (fun observation ->
    Patchbay_runtime.set_tool_source_observer started (sample_tool observation)) observed;
  observed

let recovery_running = Atomic.make []
let acquire_recovery base =
  let rec take () =
    let before=Atomic.get recovery_running in
    if List.mem base before then false
    else if Atomic.compare_and_set recovery_running before (base::before) then true else take () in take ()
let release_recovery base =
  let rec release () =
    let before=Atomic.get recovery_running in
    if not (Atomic.compare_and_set recovery_running before (List.filter ((<>) base) before)) then release () in release ()
let recover ~config =
  match Patchbay_runtime.pending_code_sources ~config with
  | Error error -> report error
  | Ok rows ->
    List.iter (fun (row:Patchbay_engine.pending_code_source) ->
      match row.source.status with
      | D.Unattestable _ -> ()
      | Waiting_on_source _ ->
        let result = evaluate_safe ~config row.source.descriptor |> resolution in
        match Patchbay_runtime.resolve_code_source ~config ~expected:row result with
        | Ok () -> () | Error error -> report error) rows
let install_recovery () =
  Patchbay_runtime.install_code_source_recovery (fun ~config ->
    let schedule sw spawn =
      Eio.Switch.check sw;
      if acquire_recovery config.Workspace.base_path then
        try
          Eio.Switch.check sw;
          spawn (fun () ->
            Fun.protect ~finally:(fun () -> release_recovery config.base_path) (fun () ->
              Eio.Fiber.yield (); recover ~config))
        with
        | Eio.Cancel.Cancelled _ as error -> release_recovery config.base_path; raise error
        | error -> release_recovery config.base_path;
          Log.Keeper.warn "code source recovery could not start: %s" (Printexc.to_string error) in
    match Eio_context.get_owner_root_switch_opt () with
    | Some sw -> schedule sw (fun work -> Eio.Fiber.fork ~sw work)
    | None ->
      match Eio_context.get_root_switch_opt (),Eio_context.owner_post () with
      | Some sw,Some post -> schedule sw post
      | Some _,None | None,_ -> ())
module For_testing = struct
  let observe_host ~root ~keeper_name ~before =
    let initial = observe_paths (budgeted host_raw) (fun () -> scan_host root) in
    before ();
    let read = budgeted host_raw in
    let after = observe_paths read (fun () -> scan_host root) in
    compare_git ~keeper_name ~read initial after
end
