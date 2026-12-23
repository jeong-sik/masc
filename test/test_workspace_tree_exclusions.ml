(** Runtime state must not appear in the workspace file tree returned by
    [/api/v1/workspace/children].

    Connector channel bindings, their audit and the poll cursors live under
    [.masc/connectors/<kind>/], so the [.masc] rule hides them with the other
    runtime state (#42809). This test pins that, alongside the other internal
    dirs. *)

open Alcotest

module W = Server_routes_http_routes_workspace

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let with_temp_dir f =
  let path = Filename.temp_file "rfc-0128-tree" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> rm_rf path) (fun () -> f path)
;;

let mkdir_p path =
  let rec loop p =
    if p = "" || p = "/" || (Sys.file_exists p && Sys.is_directory p)
    then ()
    else (
      loop (Filename.dirname p);
      try Unix.mkdir p 0o755 with
      | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  in
  loop path
;;

let touch path =
  mkdir_p (Filename.dirname path);
  let oc = open_out path in
  close_out oc
;;

let path_of_node = function
  | `Assoc fields ->
    (match List.assoc_opt "path" fields with
     | Some (`String s) -> s
     | _ -> failwith "node missing path")
  | _ -> failwith "node not an Assoc"
;;

let paths nodes = List.map path_of_node nodes

let field_of_node key = function
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None

let bool_field node key =
  match field_of_node key node with Some (`Bool b) -> b | _ -> false

let int_field node key =
  match field_of_node key node with Some (`Int n) -> n | _ -> -1

let string_field node key =
  match field_of_node key node with Some (`String s) -> s | _ -> ""

(* The files are planted where the connectors write them by default, so a
   default that leaves [.masc] would show up in the listing. *)
let test_connector_state_excluded () =
  with_temp_dir (fun base ->
    let dir = Common.connector_state_dir_of_base ~base_path:base Common.Connector_slack in
    touch (Filename.concat dir Common.connector_bindings_filename);
    touch (Filename.concat dir Common.connector_binding_audit_filename);
    touch (Filename.concat base "lib/bar.ml");
    let nodes = W.host_level ~base ~depth:0 ~max_nodes:200 base in
    check (list string) "only workspace content is listed" [ "lib" ] (paths nodes))
;;

let test_other_internal_dirs_still_excluded () =
  with_temp_dir (fun base ->
    List.iter
      (fun d -> mkdir_p (Filename.concat base d))
      [ ".git"; ".masc"; "node_modules"; "_build"; ".worktrees" ];
    touch (Filename.concat base "lib/bar.ml");
    let nodes = W.host_level ~base ~depth:0 ~max_nodes:200 base in
    let ps = paths nodes in
    List.iter
      (fun forbidden ->
        check bool (forbidden ^ " must not appear") false (List.mem forbidden ps))
      [ ".git"; ".masc"; "node_modules"; "_build"; ".worktrees" ];
    check bool "lib must appear in tree" true (List.exists (fun p -> p = "lib") ps))
;;

(* --- One level --- *)

let test_one_level () =
  with_temp_dir (fun base ->
    touch (Filename.concat base "a/b/c.ml");
    touch (Filename.concat base "a/a.ml");
    (* [a]'s own entries only, never the grandchild a/b/c.ml, each with the
       path, parent and depth it has in the whole tree, so the client merges
       them into its flat node array. *)
    let nodes = W.host_level ~base ~depth:1 ~max_nodes:200 (Filename.concat base "a") in
    check (list string) "a's entries, directories first" [ "a/b"; "a/a.ml" ] (paths nodes);
    check (list bool) "a directory can be expanded, a file cannot" [ true; false ]
      (List.map (fun node -> bool_field node "hasChildren") nodes);
    check (list string) "their parent" [ "a"; "a" ]
      (List.map (fun node -> string_field node "parent") nodes);
    check (list int) "their depth" [ 1; 1 ]
      (List.map (fun node -> int_field node "depth") nodes))
;;

let () =
  run
    "workspace_tree_exclusions"
    [ ( "RFC-0128 §4.6"
      , [ test_case "connector state is excluded from tree" `Quick test_connector_state_excluded
        ; test_case
            "other internal dirs still excluded"
            `Quick
            test_other_internal_dirs_still_excluded
        ] )
    ; ( "one level"
      , [ test_case "exactly the directory's own entries" `Quick test_one_level ] )
    ]
;;
