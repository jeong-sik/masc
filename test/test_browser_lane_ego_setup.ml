(* The [browser.live.ego] table that [masc browser-lane-setup --mode ego]
   writes. What these tests fix: the ego-browser written answers with ego
   lite's and Chromium's versions, no Space is written, a table that is there
   keeps the Spaces the operator declared, what is refused leaves the file as
   it was, and what is written is the table the server's loader reads back.
   Every case works in a scratch directory that holds its own runtime.toml. *)
open Alcotest

module E = Masc.Browser_lane_ego_setup
module R = Masc.Browser_runtime_dependencies
module C = Browser_configuration

(* Every commit validates the whole file, so a write needs a runtime.toml that
   loads: [runtime].default is required, and a named provider keeps the
   capability gate satisfied. The same rows test_browser_lane_bidi_setup uses. *)
let runtime_base =
  {|# Operator notes: kept as they are.
[providers."deepseek"]
display-name = "Fixture HTTP (deepseek)"
protocol = "openai-compatible-http"
endpoint = "https://fixture.invalid/v1"
[providers."deepseek".credentials]
type = "inline"
value = "previous-fixture-key"
[runtime]
default = "main" # the default stays
[runtime.orders.main]
steps = [{ service = "deepseek", model = "deepseek-v4-pro" }]
|}

let with_directory f =
  let dir = Filename.temp_file "ego-setup" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let rec remove path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun entry -> remove (Filename.concat path entry)) (Sys.readdir path);
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    | _ -> (try Sys.remove path with Sys_error _ -> ())
    | exception Unix.Unix_error _ -> ()
  in
  Fun.protect ~finally:(fun () -> remove dir) (fun () -> f (Unix.realpath dir))

let write ?(mode = 0o644) path contents =
  Out_channel.with_open_bin path (fun out -> output_string out contents);
  Unix.chmod path mode

let read path = In_channel.with_open_bin path In_channel.input_all

(* What ego lite 0.6.0.16 prints for --version once its onboarding is done. *)
let version_lines = "ego-browser 0.6.0.16\n  chromium 154.0.8037.44\n  node v24.21.0"

type fixture =
  { root : string
  ; runtime : string
  ; ego : string  (** answers --version with both versions *)
  ; started : string  (** each fixture ego-browser appends its first argument here when it runs *)
  }

(* A fixture ego-browser that leaves a mark when it runs, so a case can say
   whether a plan started it, and how. *)
let fake_ego ~started ~path ~script =
  write ~mode:0o755 path (Printf.sprintf
    "#!/bin/sh\nprintf '%%s\\n' \"$1\" >> '%s'\n%s\n"
    started script)

let runs fixture =
  if Sys.file_exists fixture.started
  then List.filter (fun line -> line <> "") (String.split_on_char '\n' (read fixture.started))
  else []

let versions_answer =
  Printf.sprintf "printf '%%s\\n' '%s'" (String.concat "' '" (String.split_on_char '\n' version_lines))

let operator_table ~command =
  Printf.sprintf
    {|
# 2026-10-23: the ego lite space the Keepers work in.
[browser.live.ego]
command   =   "%s"   # the operator's own link

[browser.live.ego.space]
name = "slack"
profile = "p0"
|}
    command

let declared_space = Some (C.Profiled_space { name = "slack"; profile_id = "p0" })

let with_fixture ?(with_table = false) ?config f =
  with_directory (fun root ->
    let started = Filename.concat root "started" in
    let ego = Filename.concat root "ego-browser" in
    fake_ego ~started ~path:ego ~script:versions_answer;
    let config =
      match config with
      | Some config -> config
      | None -> if with_table then runtime_base ^ operator_table ~command:ego else runtime_base
    in
    let runtime = Filename.concat root "runtime.toml" in
    write runtime config;
    f { root; runtime; ego; started })

let request ?command ?(source = Browser_lane.Backend.Ego) fixture =
  { E.store = Masc.Runtime_table_edit.file_store ~runtime_config_path:fixture.runtime; source; command }

let found fixture () = R.probe_program R.Ego_browser fixture.ego

let never_asked () : R.check = fail "ego-browser was looked for, and nothing needed one"

let plan_ok ?(find = never_asked) request =
  match E.plan ~find:find request with
  | Ok plan -> plan
  | Error error -> fail (E.error_message ~source:Ego error)

let apply_ok plan =
  match E.apply plan with
  | Ok () -> ()
  | Error error -> fail (E.error_message ~source:Ego error)

let configured fixture =
  match C.of_file fixture.runtime with
  | Ok { C.live_ego = Some table; _ } -> table
  | Ok _ -> fail "runtime.toml loads with no [browser.live.ego]"
  | Error reason -> fail ("runtime.toml does not load: " ^ reason)

let contains = String_util.contains_substring

let refused label expected fixture request ?(find = never_asked) () =
  let before = read fixture.runtime in
  (match E.plan ~find:find request with
   | Error error when expected error -> ()
   | Error error -> failf "%s was refused for another reason: %s" label (E.error_message ~source:Ego error)
   | Ok _ -> failf "%s was planned" label);
  check string (label ^ " leaves the file as it was") before (read fixture.runtime)

(* --- a new table ------------------------------------------------------- *)

let test_the_ego_found_and_no_space_written () =
  with_fixture (fun fixture ->
    let plan = plan_ok ~find:(found fixture) (request fixture) in
    check bool "a new table" true (E.change plan = E.Created);
    check (option (pair string string)) "the versions it answered"
      (Some ("0.6.0.16", "154.0.8037.44")) (E.versions plan);
    apply_ok plan;
    let table = configured fixture in
    check string "the command found" fixture.ego table.command;
    check bool "no Space is declared for the operator" true (table.space = None);
    let text = read fixture.runtime in
    check bool "no Space table is written" false (contains text "browser.live.ego.space");
    check bool "the operator's notes stay" true (contains text "# Operator notes: kept as they are.");
    check bool "the default stays" true (contains text "default = \"main\" # the default stays");
    let once = read fixture.runtime in
    apply_ok (plan_ok ~find:(found fixture) (request fixture));
    check string "applying again writes the same file" once (read fixture.runtime))

let test_a_named_command () =
  with_fixture (fun fixture ->
    let plan = plan_ok (request ~command:fixture.ego fixture) in
    apply_ok plan;
    check string "as named" fixture.ego (configured fixture).command)

(* masc's own browser has one Profile and nobody's Spaces, so its table starts
   as it is written. The operator's ego table beside it is not touched, and an
   ego-browser is not taken for a masc-browser. *)
let test_mascs_own_browser_is_written_ready_to_start () =
  with_fixture ~with_table:true (fun fixture ->
    refused "an ego-browser named as masc's own" (function E.Program_unusable _ -> true | _ -> false) fixture
      (request ~source:Masc ~command:fixture.ego fixture) ();
    let own = Filename.concat fixture.root "masc-browser" in
    fake_ego ~started:fixture.started ~path:own
      ~script:"echo 'masc-browser 0.1.0'; echo '  chromium 159.0.8154.59'";
    let ego = configured fixture in
    let plan = plan_ok (request ~source:Masc ~command:own fixture) in
    check (option (pair string string)) "the versions it answered" (Some ("0.1.0", "159.0.8154.59")) (E.versions plan);
    apply_ok plan;
    (match C.of_file fixture.runtime with
     | Ok { C.live_masc = Some table; live_ego = Some kept } ->
       check string "the command named" own table.command;
       check bool "a Space in its one Profile" true
         (table.space = Some (C.Profiled_space { name = "masc"; profile_id = "Default" }));
       check bool "the ego table is as it was" true (C.equal_live_ego ego kept)
     | Ok _ -> fail "runtime.toml does not hold both tables"
     | Error reason -> fail ("runtime.toml does not load: " ^ reason));
    let once = read fixture.runtime in
    apply_ok (plan_ok (request ~source:Masc fixture));
    check string "applying again writes the same file" once (read fixture.runtime))

(* --- a table that is there ---------------------------------------------- *)

let test_a_table_that_is_there_keeps_its_values () =
  with_fixture ~with_table:true (fun fixture ->
    let before = read fixture.runtime in
    let plan = plan_ok (request fixture) in
    check bool "unchanged" true (E.change plan = E.Unchanged);
    check (list string) "its command is not asked its versions" [] (runs fixture);
    apply_ok plan;
    check string "the file is not rewritten" before (read fixture.runtime);
    check bool "the Space the operator declared is read as declared" true
      ((configured fixture).space = declared_space))

let test_a_named_command_changes_the_command_and_no_declared_space () =
  with_fixture ~with_table:true (fun fixture ->
    let other = Filename.concat fixture.root "other-ego" in
    fake_ego ~started:fixture.started ~path:other ~script:versions_answer;
    let plan = plan_ok (request ~command:other fixture) in
    check bool "only the command" true (E.change plan = E.Updated [ E.Command ]);
    check (list string) "the command written is asked its versions once" [ "--version" ] (runs fixture);
    apply_ok plan;
    let table = configured fixture in
    check string "the command changed" other table.command;
    check bool "the Space the operator declared is kept" true (table.space = declared_space);
    check bool "the operator's note above the table stays" true
      (contains (read fixture.runtime) "# 2026-10-23: the ego lite space the Keepers work in."))

(* --- refused before any write ------------------------------------------ *)

let test_no_ego_to_name_is_refused () =
  with_fixture (fun fixture ->
    refused "no ego-browser" (function E.Program_not_found -> true | _ -> false) fixture (request fixture)
      ~find:(fun () -> R.Missing "ego-browser") ())

(* An ego lite whose onboarding is not finished answers without its versions;
   the worker could not open a space with it, and would not start. *)
let test_an_ego_that_names_no_versions_is_refused () =
  with_fixture (fun fixture ->
    let unfinished = Filename.concat fixture.root "unfinished" in
    fake_ego ~started:fixture.started ~path:unfinished ~script:"echo 'ego-browser: not signed in'; exit 3";
    refused "an ego-browser that fails --version" (function E.Program_unusable _ -> true | _ -> false) fixture
      (request ~command:unfinished fixture) ();
    let silent = Filename.concat fixture.root "silent" in
    fake_ego ~started:fixture.started ~path:silent ~script:"echo 'ego-browser 0.6.0.16'";
    refused "an ego-browser that names no Chromium" (function E.Program_unusable _ -> true | _ -> false) fixture
      (request ~command:silent fixture) ();
    refused "a discovered ego-browser that names no versions"
      (function E.Program_unusable { detail; _ } -> contains detail "named no version of its own" | _ -> false) fixture
      (request fixture) ~find:(fun () -> R.probe_program R.Ego_browser silent) ())

let test_a_named_command_must_be_an_absolute_file_that_runs () =
  with_fixture (fun fixture ->
    List.iter (fun (label, command) ->
      refused label (function E.Program_not_executable _ -> true | _ -> false) fixture (request ~command fixture) ())
      [ "a relative path", "ego-browser";
        "a missing file", Filename.concat fixture.root "missing";
        "a space around it", " " ^ fixture.ego ];
    let directory = Filename.concat fixture.root "a directory" in
    Unix.mkdir directory 0o700;
    refused "a directory" (function E.Program_not_executable _ -> true | _ -> false) fixture (request ~command:directory fixture) ())

let test_a_missing_runtime_toml_is_refused () =
  with_fixture (fun fixture ->
    let path = Filename.concat fixture.root "absent.toml" in
    match E.plan ~find:never_asked { E.store = Masc.Runtime_table_edit.file_store ~runtime_config_path:path; source = Ego; command = None } with
    | Error (E.Configuration_missing named) -> check string "names the file" path named
    | Error error -> fail (E.error_message ~source:Ego error)
    | Ok _ -> fail "a missing runtime.toml was planned")

(* The retired single-Space key no longer loads, so a runtime.toml that still
   holds it is refused with the loader's sentence and left as it was. *)
let test_a_runtime_toml_with_the_retired_space_key_is_refused () =
  let retired ego = runtime_base ^ Printf.sprintf "\n[browser.live.ego]\ncommand = \"%s\"\nspace = \"masc-keepers\"\n" ego in
  with_fixture (fun fixture ->
    write fixture.runtime (retired fixture.ego);
    refused "a table that still names its Space with `space`"
      (function E.Configuration_refused reason -> contains reason "browser.live.ego.space" | _ -> false)
      fixture (request fixture) ())

(* --- after the plan ------------------------------------------------------ *)

let test_a_change_after_the_plan_is_refused_and_not_overwritten () =
  with_fixture (fun fixture ->
    let plan = plan_ok ~find:(found fixture) (request fixture) in
    let changed = runtime_base ^ "# another editor wrote this\n" in
    write fixture.runtime changed;
    (match E.apply plan with
     | Error E.Configuration_changed -> ()
     | Ok () | Error _ -> fail "a file that changed after the plan is refused as changed");
    check string "the other writer's file is kept" changed (read fixture.runtime))

let () =
  run "browser_lane_ego_setup"
    [ ( "a new table"
      , [ test_case "the ego found and no space written" `Quick test_the_ego_found_and_no_space_written
        ; test_case "a named command" `Quick test_a_named_command
        ; test_case "masc's own browser" `Quick test_mascs_own_browser_is_written_ready_to_start ] )
    ; ( "a table that is there"
      , [ test_case "keeps its values and its declared Space" `Quick test_a_table_that_is_there_keeps_its_values
        ; test_case "a named command changes that key and no declared Space" `Quick
            test_a_named_command_changes_the_command_and_no_declared_space ] )
    ; ( "refused"
      , [ test_case "no ego-browser to name" `Quick test_no_ego_to_name_is_refused
        ; test_case "an ego that names no versions" `Quick test_an_ego_that_names_no_versions_is_refused
        ; test_case "a named command must be an absolute file that runs" `Quick
            test_a_named_command_must_be_an_absolute_file_that_runs
        ; test_case "a missing runtime.toml" `Quick test_a_missing_runtime_toml_is_refused
        ; test_case "the retired space key" `Quick test_a_runtime_toml_with_the_retired_space_key_is_refused ] )
    ; ( "after the plan"
      , [ test_case "a change after the plan" `Quick test_a_change_after_the_plan_is_refused_and_not_overwritten ] )
    ]
