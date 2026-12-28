(** Optional loopback measurement. This is an executable, not a test run
    by the test alias. It uses synthetic inputs, the isolated walk and a
    temporary test operator. No connector, user workspace or external URL. *)
open Masc
open Keeper_fork_workload

let route = Keeper_fork_lab.route

let code ~trial call =
  let hash = F.digest (`List [`Int trial;`String call]) in
  "KF" ^ String.uppercase_ascii (String.sub hash 0 7)
;;

let worker ~config_dir ~question ~expected =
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
    | Thought t ->
        answer.runtime = Keeper_fork_lab.runtime_id
        && matches_codes ~expected:(expected t.call) answer.text
    | Dialogue _ | Panel _ | Panel_delivery _ -> false in
  {source=`Loopback;question;compute;correct}
;;

let question ~subject ~context (input : F.input) =
  { input with route; persona = "방송 편집자. 확인된 정보로만 답한다."
  ; subject; context }
;;

let single_code value =
  question ~subject:"방송 큐시트에 확정된 코드 한 개만 그대로 출력해. 다른 글자는 넣지 마."
    ~context:("오늘 확정된 코드는 " ^ value ^ " 이다.")
;;

let run_series ~env ~config_dir ~jobs ~trials =
  print_header ();
  let errors = ref 0 and wrong = ref 0 and incomplete = ref 0 in
  for trial = 1 to trials do
    let expected call = [code ~trial call] in
    let model =
      worker ~config_dir ~expected ~question:(fun index -> single_code (code ~trial (string_of_int index)))
    in
    let result = run ~model env ~jobs ~delay:0. ~spacing:0. ~varied:false ~trial Independent in
    errors := !errors + result.failed;
    wrong := !wrong + result.wrong;
    incomplete := !incomplete + result.missing_usage
  done;
  if !errors + !wrong + !incomplete > 0 then
    failwith (Printf.sprintf "model failures=%d, wrong answers=%d, missing usage=%d"
        !errors !wrong !incomplete)
;;

let run_comparison ~env ~config_dir ~jobs ~trials =
  print_endline
    "trial,position,mode,sources,requests,status,joined,correct_requests,wrong_requests,model_failures,missing_usage,input_tokens,output_tokens,peak_active,elapsed_ms,complete";
  for trial = 1 to trials do
    let values = Array.init jobs (fun index -> code ~trial (string_of_int index)) in
    let evidence index = Printf.sprintf "자료 %d: 오늘 확정된 코드는 %s 이다." (index + 1) values.(index) in
    let model_for = function
      | Single_request ->
          let subject = "각 자료의 확정된 코드만 자료 번호 순서대로 한 줄에 하나씩 출력해. 다른 글자는 넣지 마." in
          let context = String.concat "\n" (List.init jobs evidence) in
          let expected _ = Array.to_list values in
          let question_for_batch _ = question ~subject ~context in
          worker ~config_dir ~question:question_for_batch ~expected
      | Serial_forks | Independent_forks ->
          let subject = "자료의 확정된 코드 한 개만 그대로 출력해. 다른 글자는 넣지 마." in
          let question_for_source index = question ~subject ~context:(evidence index) in
          let expected call = [ values.(int_of_string call) ] in
          worker ~config_dir ~question:question_for_source ~expected
    in
    let record ~position ~mode ~requests outcome =
      let observations =
        match outcome with
        | Measured result ->
            Printf.sprintf "measured,%d,%d,%d,%d,%d,%d,%d,%d,%.2f,%b"
              result.joined result.correct result.wrong result.failed result.missing_usage
              result.input_tokens result.output_tokens result.peak_active result.elapsed_ms
              (all_requests_correct ~requests result)
        | Deadline_expired -> "timed-out,,,,,,,,,,false"
      in
      Printf.printf "%d,%d,%s,%d,%d,%s\n%!"
        trial position (mode_name mode) jobs requests observations
    in
    compare_trial ~record ~model_for env ~sources:jobs ~trial
  done
;;

let () =
  let compare, port, jobs, trials =
    match Array.to_list Sys.argv with
    | [ _; port; jobs; trials ] -> false, port, jobs, trials
    | [ _; port; jobs; trials; "--compare" ] -> true, port, jobs, trials
    | _ -> invalid_arg "expected PORT JOBS TRIALS [--compare]"
  in
  let port = int_of_string port and jobs = int_of_string jobs and trials = int_of_string trials in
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
  Keeper_fork_lab.runtime ~base_path ~port;
  let config_dir = Filename.concat base_path "settings" in
  Fs_compat.mkdir_p config_dir;
  let run = if compare then run_comparison else run_series in
  run ~env ~config_dir ~jobs ~trials
;;
