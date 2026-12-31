module Reason = Agent_observation.Unattributed

open Result.Syntax

let root_prefix root = if String.equal root "/" then root else root ^ "/"

let inspect budget ~unavailable read =
  match Repo_git.Inspection_budget.remaining_timeout budget with
  | Error _ -> Error Reason.Origin_lookup_timed_out
  | Ok timeout_sec -> Result.map_error (fun _ -> unavailable) (read timeout_sec)
;;

let realpath path =
  try Ok (Unix.realpath path) with
  | Unix.Unix_error _ | Sys_error _ -> Error Reason.Checkout_unavailable
;;

type origin = Remote of string | Local of string

let parse_origin ~checkout raw =
  if Agent_observation.remote_url_syntax raw then
    match Agent_observation.canonical_url_of_remote raw with
    | Some slug -> Ok (Remote slug)
    | None -> Error (Reason.Unparseable_remote_url raw)
  else
    let uri = Uri.of_string raw in
    let* path =
      match Uri.scheme uri with
      | None -> Ok raw
      | Some "file" ->
        (match Uri.host uri with
         | None | Some "" | Some "localhost" -> Ok (Uri.pct_decode (Uri.path uri))
         | Some _ -> Error (Reason.Unparseable_remote_url raw))
      | Some _ -> Error (Reason.Unparseable_remote_url raw)
    in
    if String.equal path "" then Error Reason.Blank_remote_url
    else
      let path = if Filename.is_relative path then Filename.concat checkout path else path in
      let* path = realpath path in
      Ok (Local path)
;;

let catalog_slug (repo : Repo_manager_types.repository) =
  let url = (repo.url :> string) in
  match Agent_observation.canonical_url_of_remote url with
  | None -> Error (Reason.Unparseable_remote_url url)
  | Some slug -> Ok slug
;;

let catalog_root ~base_dir (repo : Repo_manager_types.repository) =
  let path = Repo_store.local_path ~base_path:base_dir repo in
  try Ok (Some (Unix.realpath path)) with
  | Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) -> Ok None
  | Unix.Unix_error _ | Sys_error _ -> Error Reason.Repository_catalog_unavailable
;;

let local_matches ~base_dir ~budget ~origin repositories =
  let* origin_common =
    inspect budget ~unavailable:Reason.Origin_lookup_failed
      (fun timeout_sec -> Repo_git.common_dir ~timeout_sec ~local_path:origin ())
  in
  let rec collect matches = function
    | [] -> Ok (List.rev matches)
    | repo :: rest ->
      let* root = catalog_root ~base_dir repo in
      (match root with
       | None -> collect matches rest
       | Some root ->
         (* A linked worktree may live anywhere. Compare every available
            registered checkout's physical Git identity: path ancestry is
            neither required nor sufficient for local-origin ownership.
            An unreadable candidate leaves identity unknown, even if an
            earlier candidate matched, so the inspection failure propagates. *)
         let* identity =
           inspect budget ~unavailable:Reason.Checkout_unavailable
             (fun timeout_sec -> Repo_git.checkout_identity ~timeout_sec ~local_path:root ())
         in
         if String.equal origin_common identity.Repo_git.git_common_dir
         then collect (repo :: matches) rest
         else collect matches rest)
  in
  collect [] repositories
;;

let choose_identity ~catalog matches =
  let rec slugs acc = function
    | [] -> Ok (List.sort_uniq String.compare acc)
    | repo :: rest ->
      let* slug = catalog_slug repo in
      slugs (slug :: acc) rest
  in
  let* identities = slugs [] matches in
  match identities with
  | [] ->
    (match Repo_store.all_read catalog with
     | Ok () -> Error Reason.Unregistered_origin
     | Error _ -> Error Reason.Repository_catalog_unavailable)
  | [ slug ] -> Ok slug
  | _ :: _ :: _ -> Error Reason.Ambiguous_origin
;;

let resolve_observed ~base_dir ~file_path =
  let* (catalog : Repo_store.catalog) =
    Result.map_error (fun _ -> Reason.Repository_catalog_unavailable)
      (Repo_store.load_all ~base_path:base_dir)
  in
  let abs = if Filename.is_relative file_path then Filename.concat base_dir file_path else file_path in
  (* Resolve the existing parent, not the file: a completed delete may name a
     missing leaf. This also aligns symlinked temp/base paths with Git's roots. *)
  let* parent = realpath (Filename.dirname abs) in
  let abs = Filename.concat parent (Filename.basename abs) in
  let budget = Repo_git.Inspection_budget.create () in
  let* identity =
    inspect budget ~unavailable:Reason.Checkout_unavailable
      (fun timeout_sec -> Repo_git.checkout_identity ~timeout_sec ~local_path:parent ())
  in
  let* timeout_sec =
    Result.map_error (fun _ -> Reason.Origin_lookup_timed_out)
      (Repo_git.Inspection_budget.remaining_timeout budget)
  in
  let* raw_origin =
    Result.map_error
      (function
        | Repo_git.Origin_missing -> Reason.Origin_missing
        | Repo_git.Origin_lookup_timed_out _ -> Reason.Origin_lookup_timed_out
        | Repo_git.Origin_lookup_failed _ -> Reason.Origin_lookup_failed)
      (Repo_git.get_origin_url ~timeout_sec ~local_path:identity.toplevel ())
  in
  let* origin = parse_origin ~checkout:identity.toplevel raw_origin in
  let* matches =
    match origin with
    | Remote slug ->
      Ok (List.filter (fun repo ->
        match catalog_slug repo with
        | Ok candidate -> String.equal candidate slug
        | Error _ -> false) catalog.repositories)
    | Local origin -> local_matches ~base_dir ~budget ~origin catalog.repositories
  in
  let* slug = choose_identity ~catalog matches in
  let prefix = root_prefix identity.toplevel in
  if not (String.starts_with ~prefix abs) then Error Reason.Unregistered_path
  else
    let rel = String.sub abs (String.length prefix) (String.length abs - String.length prefix) in
    let* address =
      Result.map_error (fun invalid -> Reason.Unmintable invalid)
        (Agent_observation.Code_address.v ~codebase:slug ~path:rel)
    in
    Ok { Agent_observation.address; checkout = Some identity.toplevel }
;;

let resolve ~base_dir ~file_path =
  let observed =
    try resolve_observed ~base_dir ~file_path with
    | Eio.Cancel.Cancelled _ as ex -> raise ex
    | ex ->
      Log.Keeper.warn "write attribution inspection failed: %s" (Printexc.to_string ex);
      Error Reason.Checkout_unavailable
  in
  match observed with
  | Ok addressed -> Agent_observation.Addressed addressed
  | Error reason -> Agent_observation.Unaddressed { reason; attempted_path = file_path }
;;

(* --- A Keeper whose tree its endpoint holds (#57318) ---

   A microVM or remote_ssh Keeper's files are on its endpoint. The host
   path the tool hook passes names where that tree would sit in the
   playground, and the playground holds none of it, so the host's Git above
   finds no checkout. The endpoint's own Git is asked instead, through the
   read lane the workspace routes use (#57136): it finds the checkout that
   owns the file's directory and prints that checkout's origin. *)

(* A missing origin prints the empty default and exits 0, so "no origin" is
   an answer rather than a Git failure. *)
let endpoint_origin_args = [ "config"; "--default"; ""; "--get"; "remote.origin.url" ]

(* One URL and a newline; past this the answer is not an origin. *)
let endpoint_origin_max_bytes = 4096

let rec is_prefix prefix components =
  match prefix, components with
  | [], _ -> true
  | p :: prefix, c :: components -> String.equal p c && is_prefix prefix components
  | _ :: _, [] -> false
;;

(* The file's address from the endpoint's answer: its codebase from the
   checkout's origin, its path from the directory's physical components past
   the checkout's. A local origin names a directory on the endpoint, which no
   registered checkout on this host can share Git identity with. *)
let address_of_endpoint_answer
      ~(catalog : Repo_store.catalog)
      ~host_root
      ~file_name
      (answer : Keeper_sandbox_tree_search.git_answer)
  =
  let raw = String.trim answer.git_output in
  if String.equal raw "" then Error Reason.Origin_missing
  else
    let* slug =
      if Agent_observation.remote_url_syntax raw then
        match Agent_observation.canonical_url_of_remote raw with
        | Some slug -> Ok slug
        | None -> Error (Reason.Unparseable_remote_url raw)
      else Error Reason.Unregistered_origin
    in
    let* slug =
      choose_identity
        ~catalog
        (List.filter
           (fun repo ->
              match catalog_slug repo with
              | Ok candidate -> String.equal candidate slug
              | Error _ -> false)
           catalog.repositories)
    in
    if not (is_prefix answer.git_checkout answer.git_directory) then Error Reason.Unregistered_path
    else
      let below =
        List.filteri (fun index _ -> index >= List.length answer.git_checkout) answer.git_directory
      in
      let* address =
        Result.map_error (fun invalid -> Reason.Unmintable invalid)
          (Agent_observation.Code_address.v ~codebase:slug
             ~path:(String.concat "/" (below @ [ file_name ])))
      in
      Ok
        { Agent_observation.address
        ; checkout = Some (List.fold_left Filename.concat host_root answer.git_checkout)
        }
;;

(* Why the endpoint gave no answer. Only a Git that ran and failed is a
   failed origin lookup; everything else left the checkout unobserved. *)
let endpoint_failure_reason = function
  | Keeper_sandbox_tree_read.Refused Keeper_sandbox_tree_search.Git_failed ->
    Reason.Origin_lookup_failed
  | Keeper_sandbox_tree_read.Refused
      Keeper_sandbox_tree_search.(
        ( Directory_missing | Not_a_directory | Enter_failed | Outside_root | Unresolved
        | Root_moved | Git_missing | No_repository | Repository_unreadable | Check_failed
        | File_missing ))
  | Keeper_sandbox_tree_read.(Not_running _ | Unreadable _) -> Reason.Checkout_unavailable
;;

let resolve_on_endpoint_with ~ask ~catalog ~host_root ~file_path =
  let* answer =
    Result.map_error endpoint_failure_reason (ask ~host_dir:(Filename.dirname file_path))
  in
  address_of_endpoint_answer ~catalog ~host_root ~file_name:(Filename.basename file_path)
    answer
;;

(* The question follows the tool call that named the file, over the lane that
   call has just used. When that lane did not deliver, asking would wait for
   its connection a second time, so the file stays unplaced. The Keeper's next
   use of the lane replaces the standing read here. The question goes to the
   Keeper's own endpoint, so a failure on another one a call named does not
   count. Only a remote_ssh Keeper can name one. *)
let lane_may_answer ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) =
  let is_asked endpoint =
    match meta.sandbox_profile with
    | Keeper_types_profile_sandbox.Remote_ssh ->
      Keeper_sandbox_ssh.is_own_endpoint ~base_path:config.base_path ~keeper_name:meta.name
        endpoint
    | Keeper_types_profile_sandbox.Micro_vm | Keeper_types_profile_sandbox.Docker -> true
  in
  match
    Keeper_sandbox_remote.lane_standing ~base_path:config.base_path ~keeper_name:meta.name
  with
  | Some
      ( Keeper_sandbox_remote.Lane_failed { endpoint; _ }
      | Keeper_sandbox_remote.Lane_other_build { endpoint; _ } )
    when is_asked endpoint -> Error Reason.Checkout_unavailable
  | Some
      ( Keeper_sandbox_remote.Lane_failed _
      | Keeper_sandbox_remote.Lane_other_build _
      | Keeper_sandbox_remote.Lane_answering _ )
  | None -> Ok ()
;;

let resolve_on_endpoint ~config ~meta ~base_dir ~file_path =
  let observed =
    try
      let* () = lane_may_answer ~config ~meta in
      let* catalog =
        Result.map_error (fun _ -> Reason.Repository_catalog_unavailable)
          (Repo_store.load_all ~base_path:base_dir)
      in
      let* timeout_sec =
        Result.map_error (fun _ -> Reason.Origin_lookup_timed_out)
          (Repo_git.Inspection_budget.remaining_timeout (Repo_git.Inspection_budget.create ()))
      in
      let ask ~host_dir =
        Keeper_sandbox_tree_search.git ~purpose:File_attribution ~config ~meta ~host_path:host_dir
          ~pathspec:Keeper_sandbox_tree_search.No_path ~max_bytes:endpoint_origin_max_bytes
          ~timeout_sec endpoint_origin_args
      in
      resolve_on_endpoint_with ~ask ~catalog
        ~host_root:(Keeper_sandbox.host_root_abs_of_meta ~config meta) ~file_path
    with
    | Eio.Cancel.Cancelled _ as ex -> raise ex
    | ex ->
      Log.Keeper.warn "endpoint write attribution failed: %s" (Printexc.to_string ex);
      Error Reason.Checkout_unavailable
  in
  match observed with
  | Ok addressed -> Agent_observation.Addressed addressed
  | Error reason -> Agent_observation.Unaddressed { reason; attempted_path = file_path }
;;

let resolve_for_keeper ~config ~(meta : Keeper_meta_contract.keeper_meta) ~base_dir ~file_path =
  match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Shared_mount -> resolve ~base_dir ~file_path
  | Keeper_types_profile_sandbox.Endpoint_owned -> resolve_on_endpoint ~config ~meta ~base_dir ~file_path
;;

module For_testing = struct
  let resolve_on_endpoint_with = resolve_on_endpoint_with
end
