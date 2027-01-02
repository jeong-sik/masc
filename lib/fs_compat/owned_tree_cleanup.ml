type directory =
  { path : string; device : int; inode : int; owner_uid : int; permissions : int }

type removal = Removed | Already_absent

external remove_bound_tree : directory array -> bool = "caml_masc_owned_tree_remove_observed"
external remove_temporary_tree : directory array -> bool = "caml_masc_owned_tree_remove_temporary"

let remove_with remove_tree chain =
  let valid_directory directory =
    not (Filename.is_relative directory.path)
    && not (String.contains directory.path '\000')
    && directory.owner_uid = Unix.getuid ()
    && directory.permissions land 0o022 = 0
  in
  let rec valid_children parent = function
    | [] -> true
    | child :: rest ->
      Filename.dirname child.path = parent.path
      && Capability_leaf.is_valid (Filename.basename child.path)
      && valid_directory child && valid_children child rest
  in
  match chain with
  | [] | [_] -> Error "cleanup requires a retained root and strict descendant"
  | root :: children ->
    let canonical_spelling = match String.split_on_char '/' root.path with
      | "" :: parts -> List.for_all Capability_leaf.is_valid parts
      | _ -> false in
    if not (canonical_spelling && valid_directory root && valid_children root children)
    then Error "cleanup directory chain is not a private owned descendant"
    else
      try Ok (if remove_tree (Array.of_list chain) then Removed else Already_absent) with
      | Unix.Unix_error (error, operation, path) ->
        Error (Printf.sprintf "%s(%s): %s" operation path (Unix.error_message error))


let remove_observed chain = remove_with remove_bound_tree chain
let remove chain = Result.map (fun _ -> ()) (remove_observed chain)

let remove_temporary ~parent ~target =
  if parent.permissions <> 0o700 || target.permissions <> 0o700 || parent.device <> target.device
  then Error "temporary cleanup requires private directories on the same device"
  else Result.map (fun _ -> ()) (remove_with remove_temporary_tree [ parent; target ])
;;
