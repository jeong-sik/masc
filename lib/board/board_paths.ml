(* Board persistence path resolvers.

   Extracted from [Board_core] to shrink the godfile. Pure
   path-string + filesystem-side-effect helpers. *)

let board_base_path () = Env_config_core.base_path ()

let capture_workspace_masc_dir workspace_masc_dir =
  if String.equal workspace_masc_dir "" then
    invalid_arg "Board_paths.capture_workspace_masc_dir: workspace_masc_dir must not be empty";
  let workspace_masc_dir =
    if Filename.is_relative workspace_masc_dir then
      Filename.concat (Sys.getcwd ()) workspace_masc_dir
    else workspace_masc_dir
  in
  Fs_compat.realpath_lenient workspace_masc_dir
;;

type persisted_file = Posts | Comments | Reactions | Sub_boards | Votes | Deletion
let persisted_filename = function
  | Posts -> Masc_entry.(name Board_posts)
  | Comments -> Masc_entry.(name Board_comments)
  | Reactions -> Masc_entry.(name Board_reactions)
  | Sub_boards -> Masc_entry.(name Board_sub_boards)
  | Votes -> Masc_entry.(name Board_votes)
  | Deletion -> Masc_entry.(name Board_deletion)

let file_path ~workspace_masc_dir file =
  Filename.concat workspace_masc_dir (persisted_filename file)

let posts_file ~workspace_masc_dir = file_path ~workspace_masc_dir Posts

let workspace_masc_dir (store : Board_types.store) =
  Board_workspace_binding.workspace_masc_dir store.workspace_binding

let observe_workspace (store : Board_types.store) =
  let open Result.Syntax in
  let binding = store.workspace_binding in
  let workspace_of_history = function
    | Board_types.No_observation -> None
    | Posts_observed observation -> Some observation.Board_types.workspace_observation in
  let observed = match store.posts_source with
    | Posts_unobserved -> None
    | Posts_readable { observation; _ } -> Some observation.workspace_observation
    | Posts_refused { last_observed; _ } | Posts_unsettled { last_observed; _ } ->
      workspace_of_history last_observed
  in
  let* observation = match observed with
  | None -> Board_workspace_binding.observe binding
  | Some observation ->
    Result.map (fun () -> observation)
      (Board_workspace_binding.revalidate binding observation)
  in
  if Board_workspace_binding.workspace_directory_missing observation then Ok observation
  else
    let* retained = Board_workspace_binding.retain binding observation in
    store.workspace_binding <- retained;
    Ok observation

let store_file_path store file =
  file_path ~workspace_masc_dir:(workspace_masc_dir store) file

let persist_path store = store_file_path store Posts
let comments_path store = store_file_path store Comments
let reactions_path store = store_file_path store Reactions
let sub_boards_path store = store_file_path store Sub_boards
