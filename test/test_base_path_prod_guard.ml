(* test/test_base_path_prod_guard.ml

   #9903: production-path safeguard for test executables.

   A test that adopts a workspace can point [base_path()] at the
   operator HOME tree. When that happens, the test can write fixture
   data to the production ledger under the operator workspace — the
   exact corruption observed in #9903's evidence record.

   The guard closes the fallback path for test executables: if
   [base_path()] would return a HOME-prefixed string under a
   test binary, raise [Config_error] so the test crashes loud
   instead of clobbering prod. *)

module EC = Env_config_core

let test_guard_raises_on_explicit_home_path () =
  let home = Option.value ~default:"/tmp" (Sys.getenv_opt "HOME") in
  Adopted_workspace.with_adopted (Some home) @@ fun () ->
  Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" "";
  (* test_base_path_prod_guard executable has basename "test_...",
     so [running_under_test_executable] returns true. HOME-prefixed
     paths should raise. *)
  try
    let path = EC.base_path () in
    Alcotest.failf
      "expected Config_error, got path=%S (HOME=%S)"
      path (Option.value ~default:"<unset>" (Sys.getenv_opt "HOME"))
  with EC.Config_error msg ->
    let contains_9903 =
      let m = String.lowercase_ascii msg in
      let rec scan i =
        if i + 5 > String.length m then false
        else if String.sub m i 5 = "#9903" then true
        else scan (i + 1)
      in
      scan 0 ||
      (* tolerate case where the phrase appears without the # *)
      (let rec f i =
         if i + 4 > String.length m then false
         else if String.sub m i 4 = "9903" then true
         else f (i + 1)
       in f 0)
    in
    Alcotest.(check bool)
      "Config_error message references #9903"
      true contains_9903

let test_guard_honors_explicit_tmp_override () =
  (* A test that adopts a workspace under the temp dir must NOT trigger
     the guard. *)
  let tmp_base =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-base-path-guard-%d" (Unix.getpid ()))
  in
  Adopted_workspace.with_adopted (Some tmp_base) @@ fun () ->
  Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" "";
  let path = EC.base_path () in
  let is_tmp =
    let tmp = Filename.get_temp_dir_name () in
    String.length path >= String.length tmp
    && String.sub path 0 (String.length tmp) = tmp
  in
  Alcotest.(check bool)
    "an adopted temp workspace is returned unchanged"
    true is_tmp

let test_guard_bypass_escape_hatch () =
  let home = Option.value ~default:"/tmp" (Sys.getenv_opt "HOME") in
  Adopted_workspace.with_adopted (Some home) @@ fun () ->
  Fun.protect
    ~finally:(fun () -> Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" "")
    (fun () ->
       List.iter
         (fun flag ->
            Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" flag;
            let path = EC.base_path () in
            Alcotest.(check bool)
              (Printf.sprintf "escape hatch %S returns a non-empty path" flag)
              true
              (String.length path > 0))
         [ "1"; "true"; "TRUE"; "yes"; " YES " ])

let test_guard_allows_sibling_prefix_and_strips_multi_slash_home () =
  let prev_home = Sys.getenv_opt "HOME" in
  let synthetic_home =
    EC.normalize_masc_base_path_input
      (Filename.concat
         (Filename.get_temp_dir_name ())
         (Printf.sprintf "masc-test-home-%d" (Unix.getpid ())))
  in
  let sibling = synthetic_home ^ "-sibling" in
  let child = Filename.concat synthetic_home "workspace" in
  Unix.putenv "HOME" (synthetic_home ^ "///");
  Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" "";
  Fun.protect
    ~finally:(fun () ->
      (match prev_home with
       | Some h -> Unix.putenv "HOME" h
       | None -> Unix.unsetenv "HOME");
      Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" "")
    (fun () ->
       Adopted_workspace.with_adopted (Some sibling) (fun () ->
         Alcotest.(check string)
           "sibling prefix outside HOME is allowed"
           sibling
           (EC.base_path ()));
       Adopted_workspace.with_adopted (Some child) (fun () ->
         match EC.base_path () with
         | path ->
           Alcotest.failf "expected Config_error for %S under %S, got %S" child synthetic_home path
         | exception EC.Config_error _ -> ()))

let () =
  Alcotest.run "base_path_prod_guard"
    [
      ( "#9903 safeguard",
        [
          Alcotest.test_case "HOME path raises Config_error"
            `Quick test_guard_raises_on_explicit_home_path;
          Alcotest.test_case "an adopted temp workspace is allowed"
            `Quick test_guard_honors_explicit_tmp_override;
          Alcotest.test_case "MASC_TEST_ALLOW_HOME_BASE_PATH bypass"
            `Quick test_guard_bypass_escape_hatch;
          Alcotest.test_case "sibling prefix allowed and multi-slash HOME stripped"
            `Quick test_guard_allows_sibling_prefix_and_strips_multi_slash_home;
        ] );
    ]
