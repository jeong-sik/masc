(** Optional loopback measurement. This is an executable, not a test run
    by the test alias. It uses synthetic inputs, the isolated walk and a
    temporary test operator. No connector, user workspace or external URL. *)
open Masc
open Keeper_fork_workload

let route = "lab.qwen"

let code ~trial call =
  let hash = F.digest (`List [`Int trial;`String call]) in
  "KF" ^ String.uppercase_ascii (String.sub hash 0 7)
;;

let worker ~trial ~config_dir =
  let question i (r:F.input) =
    let value = code ~trial (string_of_int i) in
    { r with route; persona="방송 편집자. 확인된 정보로만 답한다."
    ; subject="방송 큐시트에 확정된 코드 한 개만 그대로 출력해. 다른 글자는 넣지 마."
    ; context="오늘 확정된 코드는 " ^ value ^ " 이다." } in
  let compute ~base_path (r:S.row) =
    let recheck () =
      match Eio_unix.run_in_systhread (fun () -> S.can_compute r.database r) with
      | Ok true -> Ok ()
      | Ok false -> Error R.Reservation_released
      | Error e -> Error (R.Reservation_unavailable (S.describe e)) in
    Keeper_fork_walk.For_testing.run ~base_path ~config_dir:(Some config_dir)
      ~recheck r.input in
  let correct (r:S.row) (answer:F.draft) =
    match r.input.source with
    | Thought t -> answer.runtime=route && String.equal answer.text (code ~trial t.call)
    | Dialogue _ | Panel _ | Panel_delivery _ -> false in
  {source=`Loopback;question;compute;correct}
;;

let () =
  if Array.length Sys.argv <> 4 then invalid_arg "expected PORT JOBS TRIALS";
  let port = int_of_string Sys.argv.(1) and jobs = int_of_string Sys.argv.(2)
  and trials = int_of_string Sys.argv.(3) in
  if port < 1 || port > 65535 || jobs < 1 || trials < 1 then invalid_arg "invalid benchmark arguments";
  let base_path = Filename.temp_dir "fork-run-" ".lab" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  Masc_test_deps.ensure_rng_initialized ();
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  let require = Result.get_ok in
  Runtime_agent_execution_runtime.initialize ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 |> require;
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Prompt_defaults.init ();
  let catalog =
    "[[models]]\nmodel_id=\"local-fork\"\nprovider_name=\"lab\"\nbase=\"openai_chat\"\nmax_context_tokens=4096\nmax_output_tokens=64\nsupports_tools=true\nsupports_native_streaming=false\n" in
  Agent_core.Llm_provider.Model_catalog.of_toml_string ~source:"fork-test" catalog
    |> require |> (fun models -> Agent_core.Llm_provider.Catalog_snapshot.publish
      (Masc_test_deps.admit_catalogs ~models:(Some models) ~providers:None));
  let path = Filename.concat base_path "runtime.toml" in
  Out_channel.with_open_bin path (fun output -> Printf.fprintf output {|[runtime]
default = "lab.qwen"
[runtime.assignments]
presenter = "lab.qwen"
[providers.lab]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:%d"
[models.qwen]
api-name = "local-fork"
max-context = 4096
tools-support = true
streaming = false
[lab.qwen]
max-concurrent = 4
is-default = true
|} port);
  (match Runtime.init_default ~config_path:path with Ok () -> () | Error why -> failwith why);
  let config_dir = Filename.concat base_path "settings" in
  Fs_compat.mkdir_p config_dir;
  print_header ();
  let errors = ref 0 and wrong = ref 0 and incomplete = ref 0 in
  for trial = 1 to trials do
    let model = worker ~trial ~config_dir in
    List.iter (fun slots ->
      let result = run ~model env ~jobs ~delay:0. ~spacing:0. ~varied:false ~trial ~slots Independent in
      errors := !errors + result.failed;
      wrong := !wrong + result.wrong;
      incomplete := !incomplete + result.missing_usage)
      (order trial)
  done;
  if !errors + !wrong + !incomplete > 0 then
    failwith (Printf.sprintf "model failures=%d, wrong answers=%d, missing usage=%d"
        !errors !wrong !incomplete)
;;
