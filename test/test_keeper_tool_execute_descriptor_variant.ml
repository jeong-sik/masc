(** tool_execute descriptor tests.

    Pins the single typed schema so raw [cmd] strings cannot return to the
    public tool descriptor. *)

let pp_json = Yojson.Safe.to_string

let find_execute_schema tools =
  List.find
    (fun (t : Masc_domain.tool_schema) -> String.equal t.name "tool_execute")
    tools
;;

let assoc_field_opt (json : Yojson.Safe.t) key =
  match json with
  | `Assoc kvs -> List.assoc_opt key kvs
  | _ -> None
;;

let property_names (input_schema : Yojson.Safe.t) =
  match assoc_field_opt input_schema "properties" with
  | Some (`Assoc props) -> List.map fst props
  | _ -> Alcotest.failf "properties missing or wrong shape: %s" (pp_json input_schema)
;;

let one_of_required_names (input_schema : Yojson.Safe.t) =
  match assoc_field_opt input_schema "oneOf" with
  | Some (`List branches) ->
    List.map
      (fun branch ->
         match assoc_field_opt branch "required" with
         | Some (`List names) ->
           List.map (function `String s -> s | _ -> "<non-string>") names
           |> String.concat ","
         | _ -> "<no-required>")
      branches
  | _ -> Alcotest.failf "oneOf missing or wrong shape: %s" (pp_json input_schema)
;;

let top_level_required (input_schema : Yojson.Safe.t) =
  match assoc_field_opt input_schema "required" with
  | Some (`List names) ->
    Some
      (List.map (function `String s -> s | _ -> "<non-string>") names
       |> String.concat ",")
  | _ -> None
;;

let bool_field (input_schema : Yojson.Safe.t) key =
  match assoc_field_opt input_schema key with
  | Some (`Bool value) -> Some value
  | _ -> None
;;

let test_descriptor_is_typed_only () =
  let execute_schema =
    Tool_shard_types.typed_execute_tools
    |> find_execute_schema
  in
  let props = property_names execute_schema.input_schema in
  Alcotest.(check bool)
    "cmd absent from properties"
    false
    (List.mem "cmd" props);
  Alcotest.(check bool)
    "argv present in properties"
    true
    (List.mem "argv" props);
  Alcotest.(check bool)
    "retired executable absent from properties"
    false
    (List.mem "executable" props);
  Alcotest.(check bool)
    "pipeline absent from properties"
    false
    (List.mem "pipeline" props);
  Alcotest.(check bool)
    "stages absent from properties"
    false
    (List.mem "stages" props);
  let branches = one_of_required_names execute_schema.input_schema in
  (* One branch per shape the caller can send: a single process, or a
     script handed to a shell.  Naming each one is what keeps a retired shape
     from creeping back in. *)
  Alcotest.(check int) "2 oneOf branches" 2 (List.length branches);
  Alcotest.(check bool) "argv branch present" true (List.mem "argv" branches);
  Alcotest.(check bool) "command branch present" true (List.mem "command" branches);
  Alcotest.(check bool) "cmd branch absent" false (List.mem "cmd" branches);
  Alcotest.(check bool)
    "pipeline branch absent" false (List.mem "pipeline" branches);
  Alcotest.(check (option string))
    "no top-level required; oneOf owns branch selection"
    None
    (top_level_required execute_schema.input_schema)
  ;
  Alcotest.(check (option bool))
    "unknown top-level fields rejected"
    (Some false)
    (bool_field execute_schema.input_schema "additionalProperties")
;;

let prepare input =
  match Masc.Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
          ~tool_name:"Execute" ~input with
  | None -> Alcotest.fail "Execute is not offered"
  | Some answer -> answer
;;

let query =
  "git_grep",
  `Assoc [ "commit", `String "HEAD"
         ; "pattern", `String "corridor|shelf"
         ; "paths", `List [ `String "dashboard/*.css" ]
         ]
;;

let test_exclusive_search () =
  List.iter (fun (key, value) ->
    match prepare (`Assoc [ query; key, value ]) with
    | Error _ -> ()
    | Ok _ -> Alcotest.failf "mixed git_grep and %s" key)
    [ "argv", `List [ `String "true" ]; "command", `String "true"
    ; "shell", `String "sh"; "stdin_result", `String (String.make 64 'a') ]
;;

(* Feed the process from the actual model descriptor to a local-only Git
   fixture. The source's checkout and the partial clone have different
   contents. The clone has the trees and none of their blobs. *)
let test_commit_search () =
  let module Input = Masc.Keeper_tool_execute_typed_input in
  let input =
    `Assoc [ query; "cwd", `String "project"; "intent", `String "request_effect"
           ; "endpoint", `String "builder"; "run_in_background", `Bool true ]
  in
  let prepared = match prepare input with
    | Ok (_, value) -> value
    | Error result -> Alcotest.fail (Tool_result.message result)
  in
  let args = match Input.of_json prepared with
    | Error error -> Alcotest.fail error
    | Ok ({ source = Argv process; intent = Request_effect; background = true;
            endpoint = Some "builder"; stdin_result = None; _ } as typed) ->
      let summary = Masc.Keeper_tool_execute_input.typed_input_call_summary typed in
      (match summary with
       | Some line when String.ends_with ~suffix:(pp_json (snd query)) line
                        && String_util.contains_substring line "origin" -> ()
       | _ -> Alcotest.fail "approval omitted the query or the fetch source");
      Input.argv_of_process process
    | Ok _ -> Alcotest.fail "the search changed its execution settings"
  in
  Alcotest.(check (option string)) "sandbox cwd" (Some "project")
    (Result.get_ok (Input.requested_cwd prepared));
  let fixture = {python|
import json, os, pathlib, subprocess, sys, tempfile

with tempfile.TemporaryDirectory() as tmp:
    root = pathlib.Path(tmp).resolve()
    env = dict(HOME=str(root), PATH=os.environ["PATH"], GIT_CONFIG_NOSYSTEM="1",
               GIT_ALLOW_PROTOCOL="file", GIT_TERMINAL_PROMPT="0")
    source, clone = root / "source", root / "clone"
    def git(cwd, *args):
        return subprocess.check_output(["git", *args], cwd=cwd, env=env).strip()

    git(root, "init", "-q", "-b", "main", "source")
    git(source, "config", "uploadpack.allowFilter", "true")
    git(source, "config", "uploadpack.allowAnySHA1InWant", "true")
    (source / "dashboard/sub").mkdir(parents=True)
    (source / "dashboard/shelf.css").write_text("shelf\n")
    (source / "dashboard/sub/a b.css").write_text("corridor\n")
    (source / "dashboard/other.ts").write_text("shelf()\n")
    (source / "outside.css").write_text("corridor outside\n")
    git(source, "add", ".")
    git(source, "-c", "user.name=Test", "-c", "user.email=test@example.org", "commit", "-qm", "one")
    git(root, "clone", "-q", "--no-checkout", "--filter=blob:none", source.as_uri(), "clone")
    head = git(clone, "rev-parse", "HEAD")
    refs = git(clone, "show-ref")
    fetch_head = clone / ".git/FETCH_HEAD"
    fetch_head.write_text("unchanged")
    trace = root / "trace.jsonl"
    def run(**changes):
        trace.write_text("")
        args = sys.argv[1:]
        if changes:
            args[-1] = json.dumps(dict(json.loads(args[-1]), **changes))
        result = subprocess.run(args, cwd=clone, env=dict(env, GIT_TRACE2_EVENT=str(trace)),
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        calls = [json.loads(line) for line in trace.read_text().splitlines()]
        fetches = [e for e in calls if e["event"] == "cmd_name" and e["name"] == "fetch"]
        return result, len(fetches)

    def absent():
        objects = git(clone, "rev-list", "--objects", "--missing=print", "HEAD")
        return {line[1:] for line in objects.splitlines() if line.startswith(b"?")}

    assert len(absent()) == 4
    source.rename(root / "offline")
    failed, _ = run()
    assert failed.returncode > 1 and not failed.stdout
    (root / "offline").rename(source)
    cold, fetches = run()
    assert cold.returncode == 0, cold.stderr
    assert fetches == 1, fetches
    assert cold.stdout.splitlines() == [head + b":dashboard/shelf.css:1:shelf",
                                        head + b":dashboard/sub/a b.css:1:corridor"]
    assert absent() == {git(source, "rev-parse", "HEAD:dashboard/other.ts"),
                        git(source, "rev-parse", "HEAD:outside.css")}
    source.rename(root / "offline")
    warm, fetches = run()
    assert warm.returncode == 0 and warm.stdout == cold.stdout and fetches == 0
    none, fetches = run(pattern="no such line")
    assert none.returncode == 1 and not none.stdout and fetches == 0
    bad, fetches = run(commit="--all")
    assert bad.returncode > 1 and not bad.stdout and fetches == 0
    (root / "offline").rename(source)
    more, fetches = run(paths=["*.css"])
    assert more.returncode == 0 and fetches == 1, more.stderr
    assert more.stdout == cold.stdout + head + b":outside.css:1:corridor outside\n"
    assert absent() == {git(source, "rev-parse", "HEAD:dashboard/other.ts")}
    assert git(clone, "show-ref") == refs and fetch_head.read_text() == "unchanged"
    assert not (clone / "dashboard").exists()
|python} in
  let argv = Array.of_list ([ "python3"; "-I"; "-c"; fixture ] @ args) in
  let pid = Unix.create_process argv.(0) argv Unix.stdin Unix.stdout Unix.stderr in
  match snd (Masc_test_deps.waitpid_nointr pid) with
  | Unix.WEXITED 0 -> ()
  | Unix.WEXITED code -> Alcotest.failf "Git fixture exited %d" code
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal -> Alcotest.failf "Git fixture signal %d" signal
;;

let () =
  Alcotest.run
    "tool_execute_descriptor"
    [ ( "typed_schema"
      , [ Alcotest.test_case
            "descriptor is typed only"
            `Quick
            test_descriptor_is_typed_only
        ; Alcotest.test_case "a revision search cannot replace another command" `Quick test_exclusive_search
        ; Alcotest.test_case "a cold commit search fetches only the missing paths together" `Quick test_commit_search
        ] )
    ]
;;
