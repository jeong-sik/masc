open Keeper_meta_contract

let target_ref_stale_after_s = 900

(* How long the endpoint probe may run: the shim's limit on the payload
   (python start, the walk, and the git reads of every checkout reported) and
   the wait for the endpoint around it. [Repo_git.inspection_timeout_sec]
   budgets git subprocesses on this host, which is different work.
   Measured 2026-11-27 (#35039) on live endpoints, 5 runs per Keeper over 4
   Keepers per backend, uncapped, payload seconds:
                  one checkout at a time    four at a time (this probe)
     microvm      p90 19.0, max 20.5        p90  9.0, max 16.2
     remote_ssh   p90 54.8, max 57.0        p90 13.5, max 29.0
   The slow runs are Keepers at the 32-checkout cap on a cold cache. 40 s
   keeps the slowest run of this probe with room. The runner's own wall limit
   adds the connect (10 s on every endpoint configured today) and 4 s grace:
   54 s. *)
let probe_budget_sec = 40.0

(* How long one checkout's git reads may take together. The longest checkout
   in the runs above took 11.8 s (remote_ssh, cold cache, four at a time);
   20 s is that with room. It is below [probe_budget_sec], so a checkout whose
   git does not answer loses its own git fields, read as unread after 20 s,
   while the other workers finish the rest. *)
let checkout_inspection_sec = 20.0

(* Every microvm guest and the remote_ssh container configured on 2026-11-27
   has 4 CPUs ([container list]), and [git status], the bulk of the work,
   is bound by CPU and disk. *)
let inspection_workers = 4

(* Guest admission before the probe and the absence check after a failed one
   each ask the container runtime about one guest ([container inspect], then
   its inventory when inspect does not answer). Neither walks the workspace or
   runs git, so they keep a short budget instead of the probe's.
   [container inspect] on the four running Apple guests, 2026-11-27: n=20,
   median 0.09 s, max 0.20 s. 5 s is what these reads had before the probe got
   its own budget. *)
let guest_state_timeout_sec = 5.0

type remote_origin =
  | Origin_url of string
  | Origin_not_configured
  | Origin_unread

type inspected_checkout =
  { checkout : Keeper_playground_checkouts.checkout
  ; origin : remote_origin
  ; branch : (string, string) result
  ; head : (string, string) result
  ; dirty : (bool * int, string) result
  ; target_ref : string option
  ; upstream_head : string option
  ; target_ref_last_observed_at_unix : int option
  ; ahead : int option
  ; behind : int option
  }

type found_checkout =
  { place : Keeper_playground_checkouts.checkout
  ; repository : int
  ; lone_state : Repo_git.worktree_state option
  }

type layout =
  { entries : string list
  ; found : found_checkout list
  ; limit : Keeper_playground_checkouts.limit option
  }

let layout_discovery { entries = _; found; limit } : Keeper_playground_checkouts.discovery =
  let found = List.map (fun { place; repository = _; lone_state = _ } -> place) found in
  match limit with
  | None -> Keeper_playground_checkouts.Complete found
  | Some limit -> Keeper_playground_checkouts.Partial { found; limit }

let probe_script = Keeper_checkout_probe_source.program

open Result.Syntax

let json_kind : Yojson.Safe.t -> string = function
  | `Null -> "null"
  | `Bool _ -> "a boolean"
  | `Int _ | `Intlit _ -> "an integer"
  | `Float _ -> "a number"
  | `String _ -> "a string"
  | `List _ -> "a list"
  | `Assoc _ -> "an object"

let wrong_shape key expected json =
  Error (Printf.sprintf "%s: expected %s, got %s" key expected (json_kind json))

let object_fields what : Yojson.Safe.t -> ((string * Yojson.Safe.t) list, string) result
  = function
  | `Assoc fields -> Ok fields
  | other -> wrong_shape what "an object" other

let field key fields = Option.value (List.assoc_opt key fields) ~default:`Null

let string_field key fields =
  match field key fields with
  | `String s -> Ok s
  | other -> wrong_shape key "a string" other

let int_field key fields =
  match field key fields with
  | `Int i -> Ok i
  | other -> wrong_shape key "an integer" other

(* The probe prints [null] for what a git call could not answer. *)
let optional_string_field key fields =
  match field key fields with
  | `String s -> Ok (Some s)
  | `Null -> Ok None
  | other -> wrong_shape key "a string or null" other

let optional_int_field key fields =
  match field key fields with
  | `Int i -> Ok (Some i)
  | `Null -> Ok None
  | other -> wrong_shape key "an integer or null" other

let optional_bool_field key fields =
  match field key fields with
  | `Bool b -> Ok (Some b)
  | `Null -> Ok None
  | other -> wrong_shape key "a boolean or null" other

(* The two spellings the probe prints for how [.git] is linked. *)
let git_link_of_string = function
  | "directory" -> Ok Keeper_playground_checkouts.Git_directory
  | "pointer_file" -> Ok Keeper_playground_checkouts.Git_pointer_file
  | other -> Error (Printf.sprintf "git_link: unknown value %S" other)

let parse_limit : Yojson.Safe.t -> (Keeper_playground_checkouts.limit option, string) result
  = function
  | `Null -> Ok None
  | json ->
    let* fields = object_fields "limit" json in
    let* kind = string_field "kind" fields in
    (match kind with
     | "entry_budget_exhausted" ->
       let* scanned = int_field "scanned" fields in
       let* budget = int_field "budget" fields in
       Ok (Some (Keeper_playground_checkouts.Entry_budget_exhausted { scanned; budget }))
     | "checkout_budget_exhausted" ->
       let* budget = int_field "budget" fields in
       Ok (Some (Keeper_playground_checkouts.Checkout_budget_exhausted { budget }))
     | "directory_unreadable" ->
       let* relative_path = string_field "relative_path" fields in
       let* detail = string_field "detail" fields in
       Ok (Some (Keeper_playground_checkouts.Directory_unreadable { relative_path; detail }))
     | other -> Error (Printf.sprintf "limit: unknown kind %S" other))

let parse_checkout_path ~root json =
  let* fields = object_fields "checkout" json in
  let* relative_path = string_field "relative_path" fields in
  let* name = string_field "name" fields in
  let* git_link =
    let* raw = string_field "git_link" fields in
    git_link_of_string raw
  in
  let absolute_path =
    if String.equal relative_path "."
    then root
    else Filename.concat root relative_path
  in
  let checkout : Keeper_playground_checkouts.checkout =
    { relative_path; absolute_path; name; git_link }
  in
  Ok checkout

let parse_checkout ~root json =
  let* fields = object_fields "checkout" json in
  let* checkout = parse_checkout_path ~root json in
  let* origin =
    let* state = string_field "origin_state" fields in
    let* url = optional_string_field "origin" fields in
    match state, url with
    | "present", Some url -> Ok (Origin_url url)
    | "missing", None -> Ok Origin_not_configured
    | "unavailable", None -> Ok Origin_unread
    | ("present" | "missing" | "unavailable"), _ ->
      Error (Printf.sprintf "origin_state %S disagrees with origin" state)
    | other, _ -> Error (Printf.sprintf "origin_state: unknown value %S" other)
  in
  let* branch =
    let* branch = optional_string_field "branch" fields in
    Ok (Option.to_result ~none:"branch unavailable" branch)
  in
  let* head =
    let* head = optional_string_field "head" fields in
    Ok (Option.to_result ~none:"head unavailable" head)
  in
  (* Both come from the one status read, so the probe prints both or neither. *)
  let* dirty =
    let* dirty = optional_bool_field "dirty" fields in
    let* changed_files = optional_int_field "changed_files" fields in
    match dirty, changed_files with
    | Some dirty, Some changed_files -> Ok (Ok (dirty, changed_files))
    | None, None -> Ok (Error "status unavailable")
    | Some _, None | None, Some _ ->
      Error "dirty and changed_files come from one status read; only one is present"
  in
  let* target_ref = optional_string_field "target_ref" fields in
  let* upstream_head = optional_string_field "upstream_head" fields in
  let* target_ref_last_observed_at_unix =
    optional_int_field "target_ref_last_observed_at_unix" fields in
  let* ahead = optional_int_field "ahead" fields in
  let* behind = optional_int_field "behind" fields in
  Ok
    { checkout
    ; origin
    ; branch
    ; head
    ; dirty
    ; target_ref
    ; upstream_head
    ; target_ref_last_observed_at_unix
    ; ahead
    ; behind
    }

let parse_probe_json ~root raw_json =
  match Yojson.Safe.from_string raw_json with
  | exception Yojson.Json_error msg ->
    Error (Printf.sprintf "invalid probe json: %s" msg)
  | json ->
    let* fields = object_fields "probe output" json in
    let* checkouts_json =
      match field "checkouts" fields with
      | `List rows -> Ok rows
      | other -> wrong_shape "checkouts" "a list" other
    in
    let* limit = parse_limit (field "limit" fields) in
    let* inspections =
      List.fold_left
        (fun acc (index, row) ->
           let* acc = acc in
           let* inspection =
             parse_checkout ~root row
             |> Result.map_error (fun detail ->
                    Printf.sprintf "checkouts[%d]: %s" index detail)
           in
           Ok (inspection :: acc))
        (Ok [])
        (List.mapi (fun index row -> index, row) checkouts_json)
      |> Result.map List.rev
    in
    let found = List.map (fun (i : inspected_checkout) -> i.checkout) inspections in
    let discovery : Keeper_playground_checkouts.discovery =
      match limit with
      | Some l -> Keeper_playground_checkouts.Partial { found; limit = l }
      | None -> Keeper_playground_checkouts.Complete found
    in
    Ok (Ok discovery, inspections)

let parse_layout_json ~root raw_json =
  match Yojson.Safe.from_string raw_json with
  | exception Yojson.Json_error detail -> Error ("invalid probe json: " ^ detail)
  | json ->
    let* fields = object_fields "probe output" json in
    let* entries =
      match field "entries" fields with
      | `List entries ->
        List.fold_left (fun result entry ->
          let* entries = result in
          match entry with
          | `String entry -> Ok (entry :: entries)
          | other -> wrong_shape "entries[]" "a string" other)
          (Ok []) entries |> Result.map List.rev
      | other -> wrong_shape "entries" "a list" other
    in
    let* found =
      match field "checkouts" fields with
      | `List rows ->
        List.fold_left (fun result row ->
          let* found = result in
          let* place = parse_checkout_path ~root row in
          let* fields = object_fields "checkout" row in
          let* repository = int_field "repository" fields in
          let* lone_head = optional_string_field "lone_head" fields in
          let lone_state = Option.bind lone_head Repo_git.worktree_state_of_head_file in
          Ok ({ place; repository; lone_state } :: found)) (Ok []) rows |> Result.map List.rev
      | other -> wrong_shape "checkouts" "a list" other
    in
    (* Missing [limit] must not be read as a complete scan. *)
    let* limit_json =
      match List.assoc_opt "limit" fields with
      | Some limit -> Ok limit
      | None -> Error "probe output is missing limit"
    in
    let* limit = parse_limit limit_json in
    Ok { entries; found; limit }

(* The probe runs in the Keeper's sandbox, where the Keeper's programs can read
   its arguments. It compares addresses without their account, so the account
   is not sent. *)
let catalog_to_json_arg catalog =
  let catalog = Result.value catalog ~default:Repo_store.empty in
  (* The probe takes one row for an address, whichever says the branch. *)
  let default_branch_at = Repo_store.default_branch_at catalog in
  let json_repos =
    List.map
      (fun (r : Repo_manager_types.repository) ->
         `Assoc
           [ "id", `String r.id
           ; "url", `String (Url_userinfo.redact (r.url :> string))
           ; ( "default_branch"
             , match default_branch_at (r.url :> string) with
               | Some branch -> `String (branch :> string)
               | None -> `Null )
           ])
      catalog.repositories
  in
  Yojson.Safe.to_string (`List json_repos)

type budgets =
  { guest_state_sec : float
  ; payload_sec : float
  ; checkout_sec : float
  ; workers : int
  }

let budgets ~timeout_sec =
  { guest_state_sec = guest_state_timeout_sec
  ; payload_sec = timeout_sec
  ; checkout_sec = checkout_inspection_sec
  ; workers = inspection_workers
  }
;;

(* Zero-based index of the mode argument (["inspect"] / ["layout"]) inside the
   [python3 -c <probe_script> ...] [argv] built in [probe_argv] below. Inside
   [probe_script] this corresponds to [sys.argv[5]]. *)
let probe_mode_argv_index = 7

type probe_mode = Inspect | Layout

let probe_argv ~catalog_arg ~mode ~(budgets : budgets) =
  (* An inspection runs git in each checkout it reports. A layout only names
     them, so the entries it reads are all that bounds it. *)
  let checkout_budget =
    match mode with
    | Inspect -> Keeper_playground_checkouts.max_reported_checkouts
    | Layout -> Keeper_playground_checkouts.max_scanned_entries
  in
  [ "python3"
  ; "-c"
  ; probe_script
  ; catalog_arg
  ; string_of_int checkout_budget
  ; string_of_int Keeper_playground_checkouts.max_scanned_entries
  ; string_of_int target_ref_stale_after_s
  ; (match mode with Inspect -> "inspect" | Layout -> "layout")
  ; Printf.sprintf "%g" budgets.checkout_sec
  ; string_of_int budgets.workers
  ]
;;

module For_testing = struct
  let probe_script = probe_script
  let probe_mode_argv_index = probe_mode_argv_index
  let budgets = budgets

  let layout_argv ~timeout_sec =
    probe_argv ~catalog_arg:(catalog_to_json_arg (Ok Repo_store.empty)) ~mode:Layout
      ~budgets:(budgets ~timeout_sec)
end

let run_probe ?read_authority ~timeout_sec ~(config : Workspace.config)
    ~(meta : keeper_meta) ~catalog ~mode ~parse ()
  =
  let budgets = budgets ~timeout_sec in
  let root =
    match (match read_authority with None -> Keeper_sandbox_remote_lane.workspace_root ~config ~meta
      | Some authority -> Ok (Keeper_sandbox_remote_lane.read_authority_workspace_root authority)) with
    | Ok r -> r
    | Error _ -> "."
  in
  let requires_boot_marker = match mode with Inspect -> true | Layout -> false in
  if requires_boot_marker && not (Keeper_sandbox_remote_lane.is_guest_booted ~config ~meta ())
  then
    (* A microvm keeper that has not yet booted its guest in this process
       lifetime has no playground to inspect — absence, not a failure. *)
    Error (Keeper_playground_checkouts.Root_missing { root })
  else
    let execute endpoint =
      let root = Keeper_sandbox_remote.workspace_root endpoint in
      let runner = Keeper_sandbox_remote.runner ~timeout_sec:budgets.payload_sec endpoint in
      let catalog_arg = catalog_to_json_arg catalog in
      (* The probe takes both budgets from here so an inspection and the host
         walk in [Keeper_playground_checkouts] stop at the same numbers. *)
      let argv = probe_argv ~catalog_arg ~mode ~budgets in
      (* Matched rather than collapsed with [status_tuple]: that helper turns
         a transport failure into a non-zero status (the timeout status or
         [WEXITED 1]), and the non-zero-exit arm below reports
         [Root_unreadable] -- a claim about the root. A payload that exceeded
         the remote timeout never read the root at all, and its own [.mli]
         says not to collapse where a non-zero exit carries a distinct
         meaning. *)
      let outcome =
        runner
          ~on_stdout_chunk:None
          ~on_stderr_chunk:None
          ~stdin_content:None
          ~argv
          ~env:[||]
          ~cwd:(Some root)
      in
      Ok (root, outcome)
    in
    let dispatched = match read_authority with
      | None ->
        Result.bind
          (Keeper_sandbox_remote_lane.attached_guest_endpoint
             ~timeout_sec:budgets.guest_state_sec ~config ~meta ())
          execute
      | Some authority ->
        Keeper_sandbox_remote_lane.with_read_authority_endpoint
          ~timeout_sec:budgets.guest_state_sec authority ~config ~meta execute in
    let guest_absence () =
      Keeper_turn_sandbox_runtime.microvm_guest_absence_reason
        ~timeout_sec:budgets.guest_state_sec ~config ~meta ()
    in
    match dispatched with
    | Error err ->
      (match guest_absence () with
       | Some _ -> Error (Keeper_playground_checkouts.Root_missing { root })
       | None ->
         Error (Keeper_playground_checkouts.Root_unreadable { root; detail = err }))
    | Ok (root, outcome) ->
      match outcome with
      | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> (
        (* A guest that has gone away is absence, the same answer the exit
           arms give it, and the booted flag has to be dropped either way. *)
        match guest_absence () with
        | Some _ ->
          Error (Keeper_playground_checkouts.Root_missing { root })
        | None ->
          Error (Keeper_playground_checkouts.Root_probe_unreachable { root; reason }))
      | Masc_exec.Sandbox_target.Ran { status; stdout; stderr; _ } ->
      match status with
      | Unix.WEXITED 0 ->
        (match parse ~root stdout with
         | Ok result -> Ok result
         | Error err ->
           Error (Keeper_playground_checkouts.Root_unreadable { root; detail = err }))
      | Unix.WEXITED code ->
        (match guest_absence () with
         | Some _ ->
           Error (Keeper_playground_checkouts.Root_missing { root })
         | None ->
           let detail =
             Printf.sprintf "remote probe exited %d: %s" code (Exec_policy.truncate_for_log stderr)
           in
           Error (Keeper_playground_checkouts.Root_unreadable { root; detail }))
      | Unix.WSIGNALED signal ->
        (match guest_absence () with
         | Some _ ->
           Error (Keeper_playground_checkouts.Root_missing { root })
         | None ->
           let detail =
             Printf.sprintf "remote probe signaled %d: %s" signal (Exec_policy.truncate_for_log stderr)
           in
           Error (Keeper_playground_checkouts.Root_unreadable { root; detail }))
      | Unix.WSTOPPED signal ->
        let detail = Printf.sprintf "remote probe stopped %d" signal in
        Error (Keeper_playground_checkouts.Root_unreadable { root; detail })

(* A Docker Keeper's tree is a folder of this host, but its checkouts are the
   Keeper's to configure, and git starts programs that a repository names when
   it compares work-tree files. So git reads them in a container over that
   tree, as every other sandbox's git does, and never on this host.

   The walk here reads folder names only. It answers for a tree that holds no
   checkout without a container, and for a folder that is not there: Docker
   would make a missing mount source. *)
let inspect_in_container ~timeout_sec ~config ~(meta : keeper_meta) ~catalog =
  let root =
    Keeper_sandbox.host_root_abs_of_meta ~config meta
    |> Keeper_alerting_path.normalize_path_for_check_stripped
  in
  match Keeper_playground_checkouts.discover ~root with
  | Error error -> Error error
  | Ok (Keeper_playground_checkouts.Complete []) ->
    Ok (Ok (Keeper_playground_checkouts.Complete []), [])
  | Ok
      ( Keeper_playground_checkouts.Complete (_ :: _)
      | Keeper_playground_checkouts.Partial _ ) ->
    let command_argv =
      probe_argv
        ~catalog_arg:(catalog_to_json_arg catalog)
        ~mode:Inspect
        ~budgets:(budgets ~timeout_sec)
    in
    (match
       Keeper_sandbox_read_backend.run_command_bytes ~config ~meta ~command_argv
         ~timeout_sec ()
     with
     | Error failure ->
       let reason = Keeper_sandbox_read_backend.command_failure_to_string failure in
       Error (Keeper_playground_checkouts.Root_probe_unreachable { root; reason })
     | Ok ((_ : Unix.process_status), stdout) ->
       parse_probe_json ~root stdout
       |> Result.map_error (fun detail ->
         Keeper_playground_checkouts.Root_unreadable { root; detail }))
;;

let discover_and_inspect ~timeout_sec ~config ~(meta : keeper_meta) ~catalog () =
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Shared_mount ->
    inspect_in_container ~timeout_sec ~config ~meta ~catalog
  | Keeper_types_profile_sandbox.Endpoint_owned ->
    run_probe ~timeout_sec ~config ~meta ~catalog ~mode:Inspect
      ~parse:parse_probe_json ()
;;

let discover_layout ?read_authority ~timeout_sec ~config ~meta () =
  run_probe ?read_authority ~timeout_sec ~config ~meta ~catalog:(Ok Repo_store.empty) ~mode:Layout
    ~parse:parse_layout_json ()
