module Keeper_secret_projection = Masc.Keeper_secret_projection

let temp_dir () =
  let d = Filename.temp_file "keeper_secret_projection_" "" in
  Unix.unlink d;
  Unix.mkdir d 0o755;
  d
;;

let rec ensure_dir path =
  if path = "" || path = "." || path = "/" then ()
  else if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if parent <> path then ensure_dir parent;
    Unix.mkdir path 0o755)
;;

let cleanup_dir dir =
  let rec rm path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> rm (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
    | _ -> Unix.unlink path
    | exception Unix.Unix_error _ -> ()
  in
  try rm dir with
  | _ -> ()
;;

let write_file path content =
  ensure_dir (Filename.dirname path);
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) @@ fun () ->
  output_string oc content
;;

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in ic) @@ fun () ->
  really_input_string ic (in_channel_length ic)
;;

;;

let assoc_member name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let json_string name json =
  match assoc_member name json with
  | Some (`String value) -> value
  | _ -> Alcotest.failf "missing string field %s" name
;;

let json_int name json =
  match assoc_member name json with
  | Some (`Int value) -> value
  | _ -> Alcotest.failf "missing int field %s" name
;;

let json_bool name json =
  match assoc_member name json with
  | Some (`Bool value) -> value
  | _ -> Alcotest.failf "missing bool field %s" name
;;

let json_list name json =
  match assoc_member name json with
  | Some (`List values) -> values
  | _ -> Alcotest.failf "missing list field %s" name
;;

let json_string_list name json =
  match assoc_member name json with
  | Some (`List values) ->
    List.map
      (function
        | `String value -> value
        | _ -> Alcotest.failf "non-string value in %s" name)
      values
  | _ -> Alcotest.failf "missing string list field %s" name
;;

let rec env_file_arg = function
  | "--env-file" :: path :: _ -> Some path
  | _ :: rest -> env_file_arg rest
  | [] -> None
;;

let env_value key env =
  Array.to_list env
  |> List.find_map (fun entry ->
    match String.index_opt entry '=' with
    | None -> None
    | Some idx ->
      let entry_key = String.sub entry 0 idx in
      if String.equal entry_key key
      then
        Some
          (String.sub entry (idx + 1) (String.length entry - idx - 1))
      else None)
;;

let secret_root_default ~base ~keeper_name =
  Filename.concat
    (Filename.concat (Filename.concat base Common.masc_dirname) "secrets")
    (Workspace_utils.safe_filename keeper_name)
;;

let base_secret_root_default ~base = secret_root_default ~base ~keeper_name:"base"

let test_missing_secret_dir_is_noop () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ~container_name:"container"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok projection ->
    Alcotest.(check (list string)) "no docker args" [] projection.docker_args;
    projection.cleanup ()
;;

let test_env_and_files_project_to_docker_args () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"MinJae" in
  let token_path = Filename.concat (Filename.concat root "env") "SERVICE_TOKEN" in
  let ssh_path =
    Filename.concat
      (Filename.concat root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  write_file token_path "projected_secret\n";
  write_file ssh_path "PRIVATE KEY";
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"MinJae"
      ~container_name:"container"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok projection ->
    let args = String.concat " " projection.docker_args in
    Alcotest.(check bool) "raw secret not in argv" false
      (String_util.contains_substring args "projected_secret");
    Alcotest.(check bool) "ssh file mounted read-only" true
      (String_util.contains_substring
         args
         (ssh_path ^ ":/home/keeper/.ssh/id_ed25519:ro"));
    (match env_file_arg projection.docker_args with
     | None -> Alcotest.fail "missing --env-file"
     | Some env_file ->
       let env = read_file env_file in
       Alcotest.(check bool)
         "env file content"
         true
         (String_util.contains_substring env "SERVICE_TOKEN=projected_secret\n");
       Alcotest.(check bool) "no product-specific env synthesized" false
         (String_util.contains_substring env "GIT_CONFIG_GLOBAL=");
       projection.cleanup ();
       Alcotest.(check bool) "env file cleaned up" false (Sys.file_exists env_file))
;;

let test_base_secret_env_and_files_project_to_keeper_docker_args () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = base_secret_root_default ~base in
  let token_path = Filename.concat (Filename.concat root "env") "SERVICE_TOKEN" in
  let ssh_path =
    Filename.concat
      (Filename.concat root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  write_file token_path "base-token\n";
  write_file ssh_path "BASE PRIVATE KEY";
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"fixture-keeper"
      ~container_name:"container"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok projection ->
    (match env_file_arg projection.docker_args with
     | None -> Alcotest.fail "missing --env-file"
     | Some env_file ->
       let env = read_file env_file in
       Alcotest.(check bool) "base token projected" true
         (String_util.contains_substring env "SERVICE_TOKEN=base-token\n");
       Alcotest.(check bool) "no product-specific env projected" false
         (String_util.contains_substring env "GIT_CONFIG_GLOBAL="));
    let args = String.concat " " projection.docker_args in
    Alcotest.(check bool) "base ssh file mounted" true
      (String_util.contains_substring args (ssh_path ^ ":/home/keeper/.ssh/id_ed25519:ro"));
    Alcotest.(check bool) "no generated product config mounted" false
      (String_util.contains_substring args ":/tmp/masc-runtime/.masc/gitconfig:ro");
    projection.cleanup ()
;;

let test_keeper_secret_overrides_base_secret_entries () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let base_root = base_secret_root_default ~base in
  let keeper_root = secret_root_default ~base ~keeper_name:"fixture-keeper" in
  let base_ssh =
    Filename.concat
      (Filename.concat base_root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  let keeper_ssh =
    Filename.concat
      (Filename.concat keeper_root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  write_file (Filename.concat (Filename.concat base_root "env") "SERVICE_TOKEN") "base-token";
  write_file (Filename.concat (Filename.concat keeper_root "env") "SERVICE_TOKEN") "keeper-token";
  write_file base_ssh "BASE PRIVATE KEY";
  write_file keeper_ssh "KEEPER PRIVATE KEY";
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"fixture-keeper"
      ~container_name:"container"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok projection ->
    (match env_file_arg projection.docker_args with
     | None -> Alcotest.fail "missing --env-file"
     | Some env_file ->
       let env = read_file env_file in
       Alcotest.(check bool) "keeper token wins" true
         (String_util.contains_substring env "SERVICE_TOKEN=keeper-token\n");
       Alcotest.(check bool) "base token omitted" false
         (String_util.contains_substring env "SERVICE_TOKEN=base-token\n"));
    let args = String.concat " " projection.docker_args in
    Alcotest.(check bool) "keeper ssh mount wins" true
      (String_util.contains_substring args (keeper_ssh ^ ":/home/keeper/.ssh/id_ed25519:ro"));
    Alcotest.(check bool) "base ssh mount omitted" false
      (String_util.contains_substring args (base_ssh ^ ":/home/keeper/.ssh/id_ed25519:ro"));
    projection.cleanup ()
;;

(* One scope's entry is read without the other scope. Asked the Keeper's own
   scope first and the shared one next, the two give the value the overlay
   lists. *)
let test_one_scope_s_entry_is_read_without_the_other_scope () =
  let keeper = "entry-keeper" in
  let base = temp_dir () in
  let broken_shared = temp_dir () in
  let broken_keeper = temp_dir () in
  Fun.protect
    ~finally:(fun () -> List.iter cleanup_dir [ base; broken_shared; broken_keeper ])
    @@ fun () ->
  let module Projection = Keeper_secret_projection in
  let result = Alcotest.(result (option string) string) in
  let own ~base_path name =
    Projection.env_entry_in_scope ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret name
  in
  let shared ~base_path name =
    Projection.env_entry_in_scope ~base_path ~keeper_name:keeper ~scope:Projection.Shared_secret name
  in
  let shared_env base = Filename.concat (base_secret_root_default ~base) "env" in
  let keeper_env base = Filename.concat (secret_root_default ~base ~keeper_name:keeper) "env" in
  write_file (Filename.concat (shared_env base) "BOTH_SCOPES") "ghs_shared_both\n";
  write_file (Filename.concat (keeper_env base) "BOTH_SCOPES") "ghs_keeper_both\n";
  write_file (Filename.concat (shared_env base) "SHARED_ONLY") "ghs_shared_only\n";
  write_file (Filename.concat (keeper_env base) "KEEPER_ONLY") "ghs_keeper_only\n";
  let check = Alcotest.check in
  check result "the Keeper's own entry" (Ok (Some "ghs_keeper_both")) (own ~base_path:base "BOTH_SCOPES");
  check result "the shared entry of the same name" (Ok (Some "ghs_shared_both"))
    (shared ~base_path:base "BOTH_SCOPES");
  check result "a shared entry is not the Keeper's own" (Ok None) (own ~base_path:base "SHARED_ONLY");
  check result "nor the other way round" (Ok None) (shared ~base_path:base "KEEPER_ONLY");
  (match Projection.env_entries_for_keeper ~base_path:base ~keeper_name:keeper with
   | Error problem -> Alcotest.fail problem
   | Ok listed ->
     List.iter
       (fun name ->
          let entry =
            match own ~base_path:base name with
            | Ok None -> shared ~base_path:base name
            | (Ok (Some _) | Error _) as entry -> entry
          in
          check result (name ^ ": the value the commands receive") (Ok (List.assoc_opt name listed)) entry)
       [ "BOTH_SCOPES"; "SHARED_ONLY"; "KEEPER_ONLY"; "NEITHER" ]);
  (* The directory of the Keeper named base is the shared one, so nothing in
     it is that Keeper's alone. *)
  check result "the Keeper named base has no entry of its own" (Ok None)
    (Projection.env_entry_in_scope ~base_path:base ~keeper_name:Projection.shared_scope_dirname
       ~scope:Projection.Keeper_secret "SHARED_ONLY");
  (* [env] must be a directory of one file per name. *)
  write_file (Filename.concat (keeper_env broken_shared) "KEEPER_ONLY") "ghs_keeper_only\n";
  write_file (shared_env broken_shared) "NOT_A_DIRECTORY=1\n";
  check result "a shared store that does not read leaves the Keeper's own entry"
    (Ok (Some "ghs_keeper_only")) (own ~base_path:broken_shared "KEEPER_ONLY");
  check Alcotest.bool "and is an error where it is asked" true
    (Result.is_error (shared ~base_path:broken_shared "KEEPER_ONLY"));
  write_file (Filename.concat (shared_env broken_keeper) "SHARED_ONLY") "ghs_shared_only\n";
  write_file (keeper_env broken_keeper) "NOT_A_DIRECTORY=1\n";
  check Alcotest.bool "the Keeper's store that does not read is an error, not a missing entry" true
    (Result.is_error (own ~base_path:broken_keeper "SHARED_ONLY"))
;;

let test_strip_one_final_newline () =
  List.iter
    (fun (input, expected) ->
       Alcotest.(check string)
         (String.escaped input)
         expected
         (Keeper_secret_projection.strip_one_final_newline input))
    [ "", ""
    ; "a", "a"
    ; "a\n", "a"
    ; "a\r\n", "a"
    ; "a\r", "a"
    ; "a\n\n", "a\n"
    ; "a\r\n\r\n", "a\r\n"
    ; "a\n\r", "a\n"
    ; "\n", ""
    ; "\r\n", ""
    ; "a b \n", "a b "
    ]
;;

let test_local_env_missing_secret_dir_is_scrubbed () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let host_env =
    [| "PATH=/usr/bin"
     ; "SERVICE_TOKEN=ambient-gh"
     ; "SECOND_SERVICE_TOKEN=ambient-secondary"
     ; "SERVICE_CONFIG_DIR=/home/operator/.config/gh"
     ; "SSH_AUTH_SOCK=/tmp/operator-agent.sock"
     ; "PROMPT_MODE=1"
    |]
  in
  match
    Keeper_secret_projection.local_env_for_keeper
      ~host_env
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok None -> Alcotest.fail "expected scrubbed local env for missing secret root"
  | Ok (Some env) ->
    Alcotest.(check (option string)) "ambient service token stripped" None
      (env_value "SERVICE_TOKEN" env);
    Alcotest.(check (option string)) "second ambient token stripped" None
      (env_value "SECOND_SERVICE_TOKEN" env);
    Alcotest.(check (option string)) "ambient service config stripped" None
      (env_value "SERVICE_CONFIG_DIR" env);
    Alcotest.(check (option string)) "ambient ssh agent stripped" None
      (env_value "SSH_AUTH_SOCK" env);
    Alcotest.(check (option string)) "ambient prompt mode stripped" None
      (env_value "PROMPT_MODE" env);
    Alcotest.(check (option string)) "safe PATH preserved" (Some "/usr/bin")
      (env_value "PATH" env)
;;

let test_local_env_uses_keeper_secret_env_without_ambient_credentials () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"MinJae" in
  let env_root = Filename.concat root "env" in
  let files_root = Filename.concat root "files" in
  write_file (Filename.concat env_root "SERVICE_TOKEN") "keeper-token\n";
  write_file
    (Filename.concat env_root "TOOL_SSH_COMMAND")
    ("ssh -i " ^ Filename.concat files_root "ssh/id_ed25519");
  write_file (Filename.concat files_root "ssh/id_ed25519") "PRIVATE KEY";
  let host_env =
    [| "PATH=/usr/bin"
     ; "HOME=/home/operator"
     ; "FOO=bar"
     ; "SERVICE_TOKEN=ambient-gh"
     ; "SECOND_SERVICE_TOKEN=ambient-secondary"
     ; "SERVICE_CONFIG_DIR=/home/operator/.config/gh"
     ; "SSH_AUTH_SOCK=/tmp/operator-agent.sock"
     ; "PROMPT_MODE=1"
    |]
  in
  match
    Keeper_secret_projection.local_env_for_keeper
      ~host_env
      ~base_path:base
      ~keeper_name:"MinJae"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok None -> Alcotest.fail "expected local env projection"
  | Ok (Some env) ->
    Alcotest.(check (option string))
      "keeper token wins"
      (Some "keeper-token")
      (env_value "SERVICE_TOKEN" env);
    Alcotest.(check (option string))
      "second ambient token stripped"
      None
      (env_value "SECOND_SERVICE_TOKEN" env);
    Alcotest.(check (option string))
      "ambient service config stripped"
      None
      (env_value "SERVICE_CONFIG_DIR" env);
    Alcotest.(check (option string))
      "ambient ssh agent stripped"
      None
      (env_value "SSH_AUTH_SOCK" env);
    Alcotest.(check (option string))
      "ambient prompt mode stripped"
      None
      (env_value "PROMPT_MODE" env);
    Alcotest.(check (option string))
      "keeper ssh command projected"
      (Some ("ssh -i " ^ Filename.concat files_root "ssh/id_ed25519"))
      (env_value "TOOL_SSH_COMMAND" env);
    Alcotest.(check (option string))
      "unsafe ambient variable stripped"
      None
      (env_value "FOO" env);
    Alcotest.(check (option string))
      "safe PATH preserved"
      (Some "/usr/bin")
      (env_value "PATH" env)
;;

let test_local_env_inherits_base_secret_without_product_rewrite () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = base_secret_root_default ~base in
  write_file (Filename.concat (Filename.concat root "env") "SERVICE_TOKEN") "base-token\n";
  let host_env = [| "PATH=/usr/bin"; "HOME=/home/operator" |] in
  match
    Keeper_secret_projection.local_env_for_keeper
      ~host_env
      ~base_path:base
      ~keeper_name:"fixture-keeper"
      ()
  with
  | Error err -> Alcotest.fail err
  | Ok None -> Alcotest.fail "expected local env projection"
  | Ok (Some env) ->
    Alcotest.(check (option string))
      "base token projected"
      (Some "base-token")
      (env_value "SERVICE_TOKEN" env);
    Alcotest.(check (option string))
      "no product-specific config synthesized"
      None
      (env_value "GIT_CONFIG_GLOBAL" env)
;;

let test_invalid_env_name_rejects () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  write_file (Filename.concat (Filename.concat root "env") "BAD-NAME") "x";
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ~container_name:"container"
      ()
  with
  | Ok _ -> Alcotest.fail "expected invalid env name rejection"
  | Error err ->
    Alcotest.(check bool) "mentions invalid env name" true
      (String_util.contains_substring err "invalid keeper secret env name")
;;

(* A save writes the value beside the entry and then gives it its name. A read
   that lists the folder in between still answers with what is saved, and no
   file can be saved under such a name. *)
let test_a_value_being_saved_is_no_entry () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "saving-keeper" in
  let root = secret_root_default ~base ~keeper_name in
  let env_dir = Filename.concat root "env" in
  let ssh_dir = Filename.concat root "files/home/keeper/.ssh" in
  write_file (Filename.concat env_dir "SAVED") "kept\n";
  write_file (Filename.concat ssh_dir "id") "key";
  List.iter
    (fun name ->
      Alcotest.(check bool) (name ^ " is a name a save writes under") true
        (Fs_compat.is_unpublished_write_name name);
      write_file (Filename.concat env_dir name) "half";
      write_file (Filename.concat ssh_dir name) "half";
      match
        Keeper_secret_projection.set_file_entry ~base_path:base ~keeper_name
          ~scope:Keeper_secret_projection.Keeper_secret
          ~container_path:("/home/keeper/.ssh/" ^ name) ~value:"key"
      with
      | Ok () -> Alcotest.failf "%s was saved as a name of its own" name
      | Error reason ->
        Alcotest.(check bool) "the refusal names the component" true
          (String_util.contains_substring reason name))
    [ ".atomic_1.tmp"; ".prep_atomic_1.tmp" ];
  let entries = Alcotest.(list (pair string string)) in
  Alcotest.(check (result entries string))
    "only the saved value" (Ok [ "SAVED", "kept" ])
    (Keeper_secret_projection.env_entries_for_keeper ~base_path:base ~keeper_name);
  Alcotest.(check (result entries string))
    "only the saved file" (Ok [ "/home/keeper/.ssh/id", "key" ])
    (Keeper_secret_projection.scope_contents ~base_path:base ~keeper_name
       Keeper_secret_projection.Keeper_secret
     |> Result.map (fun (contents : Keeper_secret_projection.scope_contents) ->
       contents.files))
;;

let test_symlink_file_rejects () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  let outside = Filename.concat base "outside-secret" in
  write_file outside "x";
  let link_path =
    Filename.concat (Filename.concat root "files") "home/keeper/.ssh/id_ed25519"
  in
  ensure_dir (Filename.dirname link_path);
  Unix.symlink outside link_path;
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ~container_name:"container"
      ()
  with
  | Ok _ -> Alcotest.fail "expected symlink rejection"
  | Error err ->
    Alcotest.(check bool) "mentions symlink" true
      (String_util.contains_substring err "symlink")
;;

let test_symlink_env_dir_rejects () =
  let base = temp_dir () in
  let outside = temp_dir () in
  Fun.protect
    ~finally:(fun () ->
      cleanup_dir base;
      cleanup_dir outside)
    (fun () ->
       write_file (Filename.concat outside "SERVICE_TOKEN") "x";
       let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
       let env_root = Filename.concat root "env" in
       ensure_dir root;
       Unix.symlink outside env_root;
       match
         Keeper_secret_projection.docker_args_for_keeper
           ~base_path:base
           ~keeper_name:"acme-sandbox"
           ~container_name:"container"
           ()
       with
       | Ok _ -> Alcotest.fail "expected env directory symlink rejection"
       | Error err ->
         Alcotest.(check bool) "mentions symlink" true
           (String_util.contains_substring err "symlink"))
;;

let test_dashboard_status_absent_root () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  Alcotest.(check string) "status" "absent" (json_string "status" json);
  Alcotest.(check int) "env count" 0 (json_int "env_count" json);
  Alcotest.(check int) "file count" 0 (json_int "file_count" json);
  let roots = json_list "effective_roots" json in
  Alcotest.(check int) "base and keeper roots reported" 2 (List.length roots);
  (match roots with
   | base_root :: keeper_root :: [] ->
     Alcotest.(check string)
       "base root path"
       (base_secret_root_default ~base)
       (json_string "root" base_root);
     Alcotest.(check string)
       "keeper root path"
       (secret_root_default ~base ~keeper_name:"acme-sandbox")
       (json_string "root" keeper_root);
     Alcotest.(check string) "base root absent" "absent"
       (json_string "status" base_root);
     Alcotest.(check bool) "keeper root not configured" false
       (json_bool "configured" keeper_root)
   | _ -> Alcotest.fail "expected exactly base and keeper roots")
;;

let test_dashboard_status_redacts_values () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let base_root = base_secret_root_default ~base in
  let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  let shared_token_path = Filename.concat (Filename.concat base_root "env") "SECOND_SERVICE_TOKEN" in
  let token_path = Filename.concat (Filename.concat root "env") "SERVICE_TOKEN" in
  let ssh_path =
    Filename.concat
      (Filename.concat root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  write_file shared_token_path "ghs_shared_dashboard_secret\n";
  write_file token_path "ghs_dashboard_secret\n";
  write_file ssh_path "PRIVATE KEY";
  let json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  let raw = Yojson.Safe.to_string json in
  Alcotest.(check string) "status" "ready" (json_string "status" json);
  Alcotest.(check int) "env count" 2 (json_int "env_count" json);
  Alcotest.(check int) "file count" 1 (json_int "file_count" json);
  Alcotest.(check (list string)) "env names" [ "SECOND_SERVICE_TOKEN"; "SERVICE_TOKEN" ]
    (json_string_list "env_names" json);
  Alcotest.(check bool) "raw env value redacted" false
    (String_util.contains_substring raw "ghs_dashboard_secret");
  Alcotest.(check bool) "shared env value redacted" false
    (String_util.contains_substring raw "ghs_shared_dashboard_secret");
  let roots = json_list "effective_roots" json in
  Alcotest.(check int) "effective root count" 2 (List.length roots);
  (match roots with
   | base_projection :: keeper_projection :: [] ->
     Alcotest.(check string) "base status" "ready"
       (json_string "status" base_projection);
     Alcotest.(check int) "base env count" 1
       (json_int "env_count" base_projection);
     Alcotest.(check int) "keeper env count" 1
       (json_int "env_count" keeper_projection);
     Alcotest.(check int) "keeper file count" 1
       (json_int "file_count" keeper_projection)
   | _ -> Alcotest.fail "expected exactly base and keeper projections")
;;

let test_dashboard_status_names_what_is_saved_when_a_value_is_refused () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let shared = base_secret_root_default ~base in
  let own = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  let env root name = Filename.concat (Filename.concat root "env") name in
  write_file (env shared "SERVICE_TOKEN") "from_file";
  write_file (Filename.concat shared "refs.toml")
    "[env]\nSERVICE_TOKEN = \"op://vault/item/token\"\n";
  write_file (env own "OWN_TOKEN") "own";
  let status () =
    Keeper_secret_projection.dashboard_status_json ~base_path:base ~keeper_name:"acme-sandbox"
  in
  let saved json =
    json_list "saved_env" json
    |> List.map (fun row ->
      json_string "scope" row, json_string "name" row, json_string "source" row)
  in
  let rows = Alcotest.(list (triple string string string)) in
  let refused = status () in
  Alcotest.(check string) "one name in both places is refused" "error"
    (json_string "status" refused);
  Alcotest.check rows "every name is still listed"
    [ "shared", "SERVICE_TOKEN", "file"
    ; "shared", "SERVICE_TOKEN", "reference"
    ; "keeper", "OWN_TOKEN", "file"
    ]
    (saved refused);
  (match
     Keeper_secret_projection.delete_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Shared_secret
       ~name:"SERVICE_TOKEN"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.check rows "deleting removes the file and leaves the reference"
    [ "shared", "SERVICE_TOKEN", "reference"; "keeper", "OWN_TOKEN", "file" ]
    (saved (status ()))
;;

let test_dashboard_status_reports_projection_error () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  write_file (Filename.concat (Filename.concat root "env") "BAD-NAME") "x";
  let json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  Alcotest.(check string) "status" "error" (json_string "status" json);
  Alcotest.(check bool) "mentions invalid env name" true
    (String_util.contains_substring (Yojson.Safe.to_string json) "invalid keeper secret env name")
;;

let test_set_and_delete_env_entry_updates_projection () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let base_root = base_secret_root_default ~base in
  let keeper_root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  let shared_path = Filename.concat (Filename.concat base_root "env") "SERVICE_TOKEN" in
  let keeper_path = Filename.concat (Filename.concat keeper_root "env") "SERVICE_TOKEN" in
  (match
     Keeper_secret_projection.set_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Shared_secret
       ~name:"SERVICE_TOKEN"
       ~value:"ghs_shared_from_ui\n"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  (match
     Keeper_secret_projection.set_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~name:"SERVICE_TOKEN"
       ~value:"ghs_keeper_from_ui"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.(check string) "shared value normalized" "ghs_shared_from_ui"
    (read_file shared_path);
  Alcotest.(check string) "keeper value" "ghs_keeper_from_ui"
    (read_file keeper_path);
  let json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  Alcotest.(check string) "status" "ready" (json_string "status" json);
  Alcotest.(check int) "effective env count" 1 (json_int "env_count" json);
  Alcotest.(check bool) "shared value redacted" false
    (String_util.contains_substring (Yojson.Safe.to_string json) "ghs_shared_from_ui");
  Alcotest.(check bool) "keeper value redacted" false
    (String_util.contains_substring (Yojson.Safe.to_string json) "ghs_keeper_from_ui");
  (match
     Keeper_secret_projection.delete_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~name:"SERVICE_TOKEN"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.(check bool) "keeper file deleted" false (Sys.file_exists keeper_path);
  let inherited_json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  Alcotest.(check int) "inherits shared env" 1 (json_int "env_count" inherited_json);
  (match
     Keeper_secret_projection.delete_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Shared_secret
       ~name:"SERVICE_TOKEN"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.(check bool) "shared file deleted" false (Sys.file_exists shared_path)
;;

let test_create_keeps_what_is_there () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let env value =
    Keeper_secret_projection.create_env_entry
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ~scope:Keeper_secret_projection.Keeper_secret
      ~name:"SERVICE_TOKEN"
      ~value
  in
  let file value =
    Keeper_secret_projection.create_file_entry
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ~scope:Keeper_secret_projection.Keeper_secret
      ~container_path:"/run/key"
      ~value
  in
  let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  List.iter
    (fun (what, create, path) ->
      Alcotest.(check bool) (what ^ " is created") true (Result.is_ok (create "first"));
      Alcotest.(check bool) (what ^ " is not replaced") true (Result.is_error (create "second"));
      Alcotest.(check string) (what ^ " stays") "first" (read_file (Filename.concat root path)))
    [ "an env value", env, "env/SERVICE_TOKEN"; "a file", file, "files/run/key" ]

let test_set_env_entry_rejects_invalid_inputs () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  (match
     Keeper_secret_projection.set_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~name:"BAD-NAME"
       ~value:"secret"
   with
   | Ok () -> Alcotest.fail "expected invalid env name rejection"
   | Error msg ->
     Alcotest.(check bool) "mentions env name" true
       (String_util.contains_substring msg "invalid keeper secret env name"));
  (match
     Keeper_secret_projection.set_env_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~name:"SERVICE_TOKEN"
       ~value:"line1\nline2"
   with
   | Ok () -> Alcotest.fail "expected multiline value rejection"
   | Error msg ->
     Alcotest.(check bool) "mentions single-line" true
       (String_util.contains_substring msg "single-line"))
;;

let test_set_and_delete_file_entry_updates_projection () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let base_root = base_secret_root_default ~base in
  let keeper_root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  let container_path = "/home/keeper/.ssh/id_ed25519" in
  let shared_path =
    Filename.concat
      (Filename.concat base_root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  let keeper_path =
    Filename.concat
      (Filename.concat keeper_root "files")
      "home/keeper/.ssh/id_ed25519"
  in
  (match
     Keeper_secret_projection.set_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Shared_secret
       ~container_path
       ~value:"SHARED\nPRIVATE\nKEY\n"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  (match
     Keeper_secret_projection.set_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path
       ~value:"KEEPER\nPRIVATE\nKEY\n"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.(check string) "shared file preserves newlines" "SHARED\nPRIVATE\nKEY\n"
    (read_file shared_path);
  Alcotest.(check string) "keeper file preserves newlines" "KEEPER\nPRIVATE\nKEY\n"
    (read_file keeper_path);
  let json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  Alcotest.(check string) "status" "ready" (json_string "status" json);
  Alcotest.(check int) "effective file count" 1 (json_int "file_count" json);
  Alcotest.(check bool) "shared file value redacted" false
    (String_util.contains_substring (Yojson.Safe.to_string json) "SHARED");
  Alcotest.(check bool) "keeper file value redacted" false
    (String_util.contains_substring (Yojson.Safe.to_string json) "KEEPER");
  (match
     Keeper_secret_projection.docker_args_for_keeper
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~container_name:"container"
       ()
   with
   | Error msg -> Alcotest.fail msg
   | Ok projection ->
     let args = String.concat " " projection.docker_args in
     Alcotest.(check bool) "keeper file mount wins" true
       (String_util.contains_substring args (keeper_path ^ ":" ^ container_path ^ ":ro"));
     Alcotest.(check bool) "shared file mount omitted" false
       (String_util.contains_substring args (shared_path ^ ":" ^ container_path ^ ":ro"));
     projection.cleanup ());
  (match
     Keeper_secret_projection.delete_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.(check bool) "keeper file deleted" false (Sys.file_exists keeper_path);
  let inherited_json =
    Keeper_secret_projection.dashboard_status_json
      ~base_path:base
      ~keeper_name:"acme-sandbox"
  in
  Alcotest.(check int) "inherits shared file" 1 (json_int "file_count" inherited_json);
  (match
     Keeper_secret_projection.docker_args_for_keeper
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~container_name:"container"
       ()
   with
   | Error msg -> Alcotest.fail msg
   | Ok projection ->
     let args = String.concat " " projection.docker_args in
     Alcotest.(check bool) "shared file mount inherited" true
       (String_util.contains_substring args (shared_path ^ ":" ^ container_path ^ ":ro"));
     projection.cleanup ());
  (match
     Keeper_secret_projection.delete_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Shared_secret
       ~container_path
   with
   | Ok () -> ()
   | Error msg -> Alcotest.fail msg);
  Alcotest.(check bool) "shared file deleted" false (Sys.file_exists shared_path)
;;

let test_set_file_entry_rejects_invalid_inputs () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  (match
     Keeper_secret_projection.set_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path:"relative"
       ~value:"secret"
   with
   | Ok () -> Alcotest.fail "expected relative path rejection"
   | Error msg ->
     Alcotest.(check bool) "mentions absolute path" true
       (String_util.contains_substring msg "absolute"));
  (match
     Keeper_secret_projection.set_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path:"/home/../secret"
       ~value:"secret"
   with
   | Ok () -> Alcotest.fail "expected traversal rejection"
   | Error msg ->
     Alcotest.(check bool) "mentions path component" true
       (String_util.contains_substring msg "invalid keeper secret file path component"));
  (match
     Keeper_secret_projection.set_file_entry
       ~base_path:base
       ~keeper_name:"acme-sandbox"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path:"/home/keeper/secret"
       ~value:"abc\000def"
   with
   | Ok () -> Alcotest.fail "expected NUL value rejection"
   | Error msg ->
     Alcotest.(check bool) "mentions NUL" true (String_util.contains_substring msg "NUL"))
;;

let test_env_value_leading_hash_rejects () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let root = secret_root_default ~base ~keeper_name:"acme-sandbox" in
  write_file (Filename.concat (Filename.concat root "env") "SERVICE_TOKEN") "#starts_with_hash";
  match
    Keeper_secret_projection.docker_args_for_keeper
      ~base_path:base
      ~keeper_name:"acme-sandbox"
      ~container_name:"container"
      ()
  with
  | Ok _ -> Alcotest.fail "expected leading-hash env value rejection"
  | Error err ->
    Alcotest.(check bool) "mentions docker env-file comment" true
      (String_util.contains_substring err "docker --env-file")
;;

let test_base_keeper_scope_mutation_rejected () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  (match
     Keeper_secret_projection.set_env_entry
       ~base_path:base
       ~keeper_name:"base"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~name:"SERVICE_TOKEN"
       ~value:"secret"
   with
   | Ok () -> Alcotest.fail "expected keeper-scope set_env_entry mutation on base to be rejected"
   | Error msg ->
     Alcotest.(check string)
       "rejection message"
       "keeper-scope secret mutation is not permitted for the reserved 'base' keeper"
       msg);

  (match
     Keeper_secret_projection.delete_env_entry
       ~base_path:base
       ~keeper_name:"base"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~name:"SERVICE_TOKEN"
   with
   | Ok () -> Alcotest.fail "expected keeper-scope delete_env_entry mutation on base to be rejected"
   | Error msg ->
     Alcotest.(check string)
       "rejection message"
       "keeper-scope secret mutation is not permitted for the reserved 'base' keeper"
       msg);

  (match
     Keeper_secret_projection.set_file_entry
       ~base_path:base
       ~keeper_name:"base"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path:"/home/keeper/.ssh/id_ed25519"
       ~value:"secret"
   with
   | Ok () -> Alcotest.fail "expected keeper-scope set_file_entry mutation on base to be rejected"
   | Error msg ->
     Alcotest.(check string)
       "rejection message"
       "keeper-scope secret mutation is not permitted for the reserved 'base' keeper"
       msg);

  (match
     Keeper_secret_projection.delete_file_entry
       ~base_path:base
       ~keeper_name:"base"
       ~scope:Keeper_secret_projection.Keeper_secret
       ~container_path:"/home/keeper/.ssh/id_ed25519"
   with
   | Ok () -> Alcotest.fail "expected keeper-scope delete_file_entry mutation on base to be rejected"
   | Error msg ->
     Alcotest.(check string)
       "rejection message"
       "keeper-scope secret mutation is not permitted for the reserved 'base' keeper"
       msg);

  (match
     Keeper_secret_projection.set_env_entry
       ~base_path:base
       ~keeper_name:"base"
       ~scope:Keeper_secret_projection.Shared_secret
       ~name:"SERVICE_TOKEN"
       ~value:"secret"
   with
   | Ok () -> ()
   | Error msg -> Alcotest.failf "shared-scope set_env_entry on base should be allowed: %s" msg)
;;

(* Jobs a pool worker took to read named env values. A read run in place is
   not counted. *)
let named_reads_on_the_pool () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"env_entries_named" (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* The worker answers what a read in place answers: the named values of both
   scopes, and the refusal of a folder that holds something else. *)
let test_named_values_are_read_on_the_pool () =
  let base = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base) @@ fun () ->
  let keeper_name = "pool-keeper" in
  let named () =
    Keeper_secret_projection.env_entries_named ~base_path:base ~keeper_name
      ~names:[ "SHARED"; "OWN" ]
  in
  let set scope name value =
    match
      Keeper_secret_projection.set_env_entry ~base_path:base ~keeper_name ~scope ~name ~value
    with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  set Keeper_secret_projection.Shared_secret "SHARED" "from-base";
  set Keeper_secret_projection.Keeper_secret "OWN" "from-keeper";
  set Keeper_secret_projection.Keeper_secret "UNASKED" "stays";
  let in_place = named () in
  Alcotest.(check (result (list (pair string string)) string))
    "the named values" (Ok [ "OWN", "from-keeper"; "SHARED", "from-base" ])
    (Result.map (List.sort compare) in_place);
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  Domain_pool_ref.set
    (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  let jobs_before = named_reads_on_the_pool () in
  Alcotest.(check (result (list (pair string string)) string))
    "the same values from the pool" in_place (named ());
  Alcotest.(check int) "one job for one read" 1 (named_reads_on_the_pool () - jobs_before);
  let env_dir =
    Filename.concat
      (Keeper_secret_projection.secret_root ~base_path:base ~keeper_name)
      "env"
  in
  (* Another domain puts an entry in the folder and takes it out again while
     the worker lists and reads it. No name comes back. *)
  let outside = Filename.concat base "parked" in
  write_file outside "value";
  let stop = Atomic.make false in
  let mover =
    Domain.spawn (fun () ->
      let rec pass turn =
        if not (Atomic.get stop)
        then (
          let inside = Filename.concat env_dir (Printf.sprintf "PASSING_%d" turn) in
          Unix.rename outside inside;
          Unix.rename inside outside;
          pass (turn + 1))
      in
      pass 0)
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set stop true;
      Domain.join mover)
    (fun () ->
       for _ = 1 to 500 do
         Alcotest.(check (result (list (pair string string)) string))
           "a file removed after the listing is no entry" in_place (named ())
       done);
  write_file (Filename.concat env_dir "not a name") "value";
  Alcotest.(check bool) "a file that is no env name is refused there too" true
    (Result.is_error (named ()))
;;

let () =
  Alcotest.run
    "keeper secret projection"
    [ ( "projection"
      , [ Alcotest.test_case "missing secret dir is noop" `Quick
            test_missing_secret_dir_is_noop
        ; Alcotest.test_case "env and files project to docker args" `Quick
            test_env_and_files_project_to_docker_args
        ; Alcotest.test_case "base secret projects to keeper docker args" `Quick
            test_base_secret_env_and_files_project_to_keeper_docker_args
        ; Alcotest.test_case "keeper secret overrides base secret entries" `Quick
            test_keeper_secret_overrides_base_secret_entries
        ; Alcotest.test_case "one scope's entry is read without the other scope" `Quick
            test_one_scope_s_entry_is_read_without_the_other_scope
        ; Alcotest.test_case "one final newline is stripped" `Quick
            test_strip_one_final_newline
        ; Alcotest.test_case "local env missing secret dir is scrubbed" `Quick
            test_local_env_missing_secret_dir_is_scrubbed
        ; Alcotest.test_case "local env uses keeper env without ambient creds" `Quick
            test_local_env_uses_keeper_secret_env_without_ambient_credentials
        ; Alcotest.test_case "local env inherits base secret without product rewrite" `Quick
            test_local_env_inherits_base_secret_without_product_rewrite
        ; Alcotest.test_case "invalid env name rejects" `Quick
            test_invalid_env_name_rejects
        ; Alcotest.test_case "a value being saved is no entry" `Quick
            test_a_value_being_saved_is_no_entry
        ; Alcotest.test_case "symlink file rejects" `Quick test_symlink_file_rejects
        ; Alcotest.test_case "symlink env dir rejects" `Quick
            test_symlink_env_dir_rejects
        ; Alcotest.test_case "dashboard status absent root" `Quick
            test_dashboard_status_absent_root
        ; Alcotest.test_case "dashboard status redacts values" `Quick
            test_dashboard_status_redacts_values
        ; Alcotest.test_case "dashboard status names what is saved when a value is refused" `Quick
            test_dashboard_status_names_what_is_saved_when_a_value_is_refused
        ; Alcotest.test_case "dashboard status reports projection error" `Quick
            test_dashboard_status_reports_projection_error
        ; Alcotest.test_case "set/delete env entry updates projection" `Quick
            test_set_and_delete_env_entry_updates_projection
        ; Alcotest.test_case "a created entry keeps what is there" `Quick
            test_create_keeps_what_is_there
        ; Alcotest.test_case "set env entry rejects invalid inputs" `Quick
            test_set_env_entry_rejects_invalid_inputs
        ; Alcotest.test_case "set/delete file entry updates projection" `Quick
            test_set_and_delete_file_entry_updates_projection
        ; Alcotest.test_case "set file entry rejects invalid inputs" `Quick
            test_set_file_entry_rejects_invalid_inputs
        ; Alcotest.test_case "env value leading hash rejects" `Quick
            test_env_value_leading_hash_rejects
        ; Alcotest.test_case "named values are read on the pool" `Quick
            test_named_values_are_read_on_the_pool
        ; Alcotest.test_case "base keeper scope mutation is rejected" `Quick
            test_base_keeper_scope_mutation_rejected
        ] )
    ]
;;
