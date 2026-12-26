open Keeper_approval_queue_rules_types

let string_list_member name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`List values) ->
       let rec strings acc = function
         | [] -> Some (List.rev acc)
         | `String value :: rest -> strings (value :: acc) rest
         | _ :: _ -> None
       in
       strings [] values
     | Some _ | None -> None)
  | _ -> None
;;

let execute_envelope input =
  match input with
  | `Assoc fields ->
    (match
       ( List.assoc_opt "schema" fields
       , List.assoc_opt "input" fields
       , List.assoc_opt "cwd" fields
       , List.assoc_opt "sandbox_profile" fields
       , List.assoc_opt "sandbox_target" fields )
     with
     | ( Some (`String "masc.keeper_gate.request.v1")
       , Some execute_input
       , Some (`String cwd)
       , Some (`String sandbox_profile)
       , Some (`String sandbox_target) ) ->
       Some (execute_input, cwd, sandbox_profile, sandbox_target)
     | _ -> None)
  | _ -> None
;;

let canonical_repository_id = Agent_observation.canonical_url_of_remote

(* A free argv token names a remote only when it is written as one. The
   canonicaliser alone accepts [owner/repo] with [owner] in the host slot, so
   canonicalising every token reported API endpoint paths
   ([repos/o/r/pulls/1/update-branch]), [-C] paths ([tmp/pr34356]) and gh's
   [OWNER/REPO] shorthand to the judge as unregistered repositories: 250 of
   the 480 require_human rationales in 2026-09 cite that (#34401). *)
let remote_reference_of_token token =
  if Agent_observation.remote_url_syntax token
  then canonical_repository_id token
  else None
;;

(* gh documents its [-R]/[--repo] value as [[HOST/]OWNER/REPO]
   (gh 2.87 [--help]) with the host defaulting to github.com, and also
   accepts a full URL there. A value in none of those shapes names no
   repository; the judge then sees no reference rather than a wrong one. *)
let gh_default_host = "github.com"

let gh_repo_flag_reference value =
  match remote_reference_of_token value with
  | Some canonical_id -> Some canonical_id
  | None ->
    (match String.split_on_char '/' value with
     | [ owner; repo ] when owner <> "" && repo <> "" ->
       canonical_repository_id
         (Printf.sprintf "https://%s/%s/%s" gh_default_host owner repo)
     | [ host; owner; repo ] when host <> "" && owner <> "" && repo <> "" ->
       canonical_repository_id (Printf.sprintf "https://%s/%s/%s" host owner repo)
     | _ -> None)
;;

(* Every spelling pflag accepts for gh's repo flag: [-R v], [-Rv],
   [--repo v], [--repo=v]. Each hit is the index of the token that carries
   the value, and the value as written. *)
let gh_repo_flag_values argv =
  let attached_long = "--repo=" in
  let attached_short = "-R" in
  let rec walk index acc = function
    | [] -> List.rev acc
    | ("-R" | "--repo") :: value :: rest ->
      walk (index + 2) ((index + 1, value) :: acc) rest
    | token :: rest when String.starts_with ~prefix:attached_long token ->
      let n = String.length attached_long in
      walk (index + 1) ((index, String.sub token n (String.length token - n)) :: acc) rest
    | token :: rest
      when String.length token > String.length attached_short
           && String.starts_with ~prefix:attached_short token ->
      let n = String.length attached_short in
      walk (index + 1) ((index, String.sub token n (String.length token - n)) :: acc) rest
    | _ :: rest -> walk (index + 1) acc rest
  in
  walk 0 [] argv
;;

(* gh's [repo] family names its repository positionally in the same shape
   the flag takes: [gh repo clone OWNER/REPO [dest]], [gh repo view
   OWNER/REPO]. The first token after the verb that is not a flag is that
   argument. When it is something else (the value of a preceding flag, say)
   it fails the spec shape and no reference is made; a later positional is
   never read, because for [clone] that is the destination path. *)
let gh_repo_positional argv =
  match argv with
  | "gh" :: "repo" :: _verb :: rest ->
    let rec first index = function
      | [] -> None
      | token :: _ when not (String.starts_with ~prefix:"-" token) -> Some (index, token)
      | _ :: rest -> first (index + 1) rest
    in
    first 3 rest
  | _ -> None
;;

(* Repository references in argv order: tokens written as remotes anywhere,
   plus what gh's repo flag and the [repo] family's positional name. A URL
   handed to the flag is also a remote token at the same index; the flag
   row wins there, so [raw] is the value as gh reads it and not the token
   with its [-R] prefix still attached. *)
let repository_reference_candidates argv =
  let remote_tokens =
    List.filter_mapi
      (fun argument_index argument ->
         Option.map
           (fun canonical_id -> argument_index, argument, canonical_id)
           (remote_reference_of_token argument))
      argv
  in
  match argv with
  | "gh" :: _ ->
    let named =
      List.filter_map
        (fun (argument_index, value) ->
           Option.map
             (fun canonical_id -> argument_index, value, canonical_id)
             (gh_repo_flag_reference value))
        (gh_repo_flag_values argv @ Option.to_list (gh_repo_positional argv))
    in
    let named_indices = List.map (fun (argument_index, _, _) -> argument_index) named in
    let unnamed =
      List.filter
        (fun (argument_index, _, _) -> not (List.mem argument_index named_indices))
        remote_tokens
    in
    List.sort (fun (a, _, _) (b, _, _) -> Int.compare a b) (unnamed @ named)
  | _ -> remote_tokens
;;

let repository_catalog_match repositories canonical_id =
  List.filter
    (fun (repository : Repo_manager_types.repository) ->
       match canonical_repository_id (repository.url :> string) with
       | Some candidate -> String.equal candidate canonical_id
       | None -> false)
    repositories
;;

let repository_reference_json ~catalog ~argument_index ~raw ~canonical_id =
  let unavailable detail =
    `Assoc
      [ "state", `String "catalog_unavailable"
      ; "detail", `String detail
      ]
  in
  let catalog_match =
    match catalog with
    | Error detail -> unavailable detail
    | Ok (catalog : Repo_store.catalog) ->
      (match repository_catalog_match catalog.repositories canonical_id with
       | [] ->
         (match Repo_store.all_read catalog with
          | Ok () -> `Assoc [ "state", `String "unregistered" ]
          | Error detail -> unavailable detail)
       | [ repository ] ->
         `Assoc
           [ "state", `String "registered"
           ; "repository_id", `String repository.id
           ]
       | matches ->
         `Assoc
           [ "state", `String "ambiguous"
           ; ( "repository_ids"
             , `List
                 (List.map
                    (fun (repository : Repo_manager_types.repository) ->
                       `String repository.id)
                    matches) )
           ])
  in
  `Assoc
    [ "argument_index", `Int argument_index
    ; "raw", `String raw
    ; "canonical_id", `String canonical_id
    ; "catalog_match", catalog_match
    ]
;;

let repository_references_json ~base_path argv =
  match repository_reference_candidates argv with
  | [] ->
    `Assoc
      [ "state", `String "no_references"
      ; "items", `List []
      ]
  | candidates ->
    let catalog = Repo_store.load_all ~base_path in
    let references =
      List.map
        (fun (argument_index, raw, canonical_id) ->
           repository_reference_json
             ~catalog
             ~argument_index
             ~raw
             ~canonical_id)
        candidates
    in
    `Assoc
      [ ( "state"
        , `String
            (match catalog with
             | Error _ -> "catalog_unavailable"
             | Ok _ -> "available") )
      ; "items", `List references
      ]
;;

let explicit_git_clone_destination ~cwd argv =
  match argv with
  | "git" :: "clone" :: _ ->
    let rec after_repository = function
      | [] -> None
      | argument :: rest ->
        (match canonical_repository_id argument with
         | None -> after_repository rest
         | Some _ ->
           (match rest with
            | destination :: _ when not (String.starts_with ~prefix:"-" destination) ->
              Some destination
            | _ -> None))
    in
    Option.map
      (fun destination ->
         let absolute_path =
           if Filename.is_relative destination
           then Filename.concat cwd destination
           else destination
         in
         `Assoc
           [ "argument", `String destination
           ; "absolute_path", `String absolute_path
           ; ( "state"
             , `String (if Sys.file_exists absolute_path then "present" else "absent") )
           ])
      (after_repository argv)
  | _ -> None
;;

let task_link_json (entry : pending_approval) =
  let request =
    `Assoc
      [ "source", `String "approval_request"
      ; "task_id", Json_encode.string_opt entry.task_id
      ; "goal_id", Json_encode.string_opt entry.goal_id
      ]
  in
  let config = Workspace.default_config entry.audit_base_path in
  match Workspace_backlog.read_backlog_r config with
  | Error detail ->
    `Assoc
      [ "state", `String "backlog_unavailable"
      ; "request", request
      ; "detail", `String detail
      ]
  | Ok backlog ->
    let active_task_ids =
      Workspace_task.active_owned_task_ids_for_agent
        config
        ~agent_name:entry.keeper_name
        backlog
    in
    let linked_goals =
      match Workspace_goal_index.read_task_goal_map_r config with
      | Error detail ->
        Log.Keeper.warn ~keeper_name:entry.keeper_name
          "could not read Goal links for approval evidence. See task_link.goal_links_unread";
        [ "linked_goal_ids", `Null; "goal_links_unread", `String detail ]
      | Ok goals_by_task ->
        let goal_ids =
          Option.to_list entry.task_id @ active_task_ids
          |> List.concat_map (fun task_id ->
            Workspace_goal_index.goals_for_task goals_by_task ~task_id)
          |> List.append (Option.to_list entry.goal_id)
          |> List.sort_uniq String.compare
        in
        [ "linked_goal_ids", `List (List.map (fun goal_id -> `String goal_id) goal_ids) ]
    in
    let state =
      match entry.task_id, active_task_ids with
      | None, [] -> "unbound"
      | None, _ :: _ -> "request_link_missing"
      | Some task_id, active when List.mem task_id active -> "consistent"
      | Some _, _ -> "request_link_stale"
    in
    `Assoc
      ([ "state", `String state
       ; "request", request
       ; ( "active_task_ids"
         , `List (List.map (fun task_id -> `String task_id) active_task_ids) )
       ]
       @ linked_goals)
;;

let for_approval (entry : pending_approval) =
  let execution =
    match execute_envelope entry.input with
    | None -> `Assoc [ "state", `String "not_execute" ]
    | Some (execute_input, cwd, sandbox_profile, sandbox_target) ->
      let argv = string_list_member "argv" execute_input in
      `Assoc
        ([ "state", `String "resolved"
         ; "cwd", `String cwd
         ; "cwd_scope", `String "keeper_execute_resolved"
         ; "sandbox_profile", `String sandbox_profile
         ; "sandbox_target", `String sandbox_target
         ; ( "repository_references"
           , match argv with
             | Some argv ->
               repository_references_json ~base_path:entry.audit_base_path argv
             | None ->
               `Assoc
                 [ "state", `String "not_structured_argv"
                 ; "items", `List []
                 ] )
         ]
         @ match argv with
           | Some argv ->
             Option.fold
               ~none:[]
               ~some:(fun destination -> [ "git_clone_destination", destination ])
               (explicit_git_clone_destination ~cwd argv)
           | None -> [])
  in
  `Assoc
    [ "schema", `String "masc.keeper_gate.host_context.v1"
    ; "provenance", `String "host_observed"
    ; "task_link", task_link_json entry
    ; "execution", execution
    ]
;;
