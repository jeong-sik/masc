(* The server's judgement of a Codex candidate, against a real Codex
   executable (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4
   and §7, layers 1b, 3a and 3b). The judge a server asks
   ([Keeper_codex_walk_judge]) measures the executable once and keeps what
   it saw; the conditions admit a model that puts its tools inside [exec]
   and refuse one that declares a tool search. The hook is the one a walk
   runs, [masc-codex-walk-hook], asking a desk the measurement starts.

   The executable is the one MASC_TEST_CODEX_CLI names. Without the variable
   the cases that drive it are skipped: no Codex is installed where the
   suites usually run. With it, an executable that cannot be started fails
   the case. No model is called and no login of the machine is read: the
   provider is a stand-in on loopback, and the one login a run uses is made
   up there. The cases of a candidate that is never measured start no Codex
   and always run.

   The model names are the catalog names of codex-cli 0.179.0, the version
   the test workflow installs for this suite. *)
open Alcotest

module Judge = Runtime_codex_asks_first
module Server = Masc.Keeper_codex_walk_judge
module Program = Runtime_codex_walk_program

let codex_cli_variable = "MASC_TEST_CODEX_CLI"
let code_mode_model = "gpt-6.2-sol"
let top_level_model = "gpt-5.5"

(* The global names of [exec] the judgement compares a measurement with (RFC
   §3.4, §4.4 item 7): the list of the runtime.toml this build carries, which
   a server reads when its workspace's file records none. They were read from
   the Codex the test workflow installs, so a workflow that installs another
   Codex fails here until the list is read again. *)
let recorded_exec_globals () =
  match
    Runtime_toml_codex_walks.parse_exec_globals
      ~shipped:Shipped_runtime_toml.document
      (Otoml.Parser.from_string "")
  with
  | Ok names -> names
  | Error errors ->
    fail
      ("this build's exec_globals did not load: "
       ^ String.concat "; "
           (List.map (fun (error : Runtime_toml_base.parse_error) -> error.message) errors))
;;

(* The walk hook and the probe are built in [bin] ([deps] of the test
   stanza). Codex starts them from another directory, so the paths are made
   absolute. *)
let own_executable () =
  let own = Sys.executable_name in
  if Filename.is_relative own then Filename.concat (Sys.getcwd ()) own else own
;;

let built_in_bin name =
  Unix.realpath
    (Filename.concat
       (Filename.dirname (own_executable ()))
       (Filename.concat "../../bin" name))
;;

(* The ground a server stands on, except for where the two programs are: a
   server looks beside its own executable, this suite in [bin]. A
   measurement looks for the hook once, which is how the cases count
   measurements. *)
let measurements = ref 0

let ground : Server.ground =
  { locate =
      (function
        | Program.Hook ->
          incr measurements;
          Ok (built_in_bin "masc_codex_walk_hook.exe")
        | Program.Probe -> Ok (built_in_bin "masc_codex_walk_probe.exe"))
  ; recorded_exec_globals = (fun () -> Some (recorded_exec_globals ()))
  }
;;

(* The judge measures on the server's root switch and Eio environment, so
   each case installs its own for as long as it asks. *)
let on_a_server ask =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let before = Eio_context.snapshot_state () in
      Fun.protect
        ~finally:(fun () -> Eio_context.restore_state before)
        (fun () ->
          Eio_context.set_switch sw;
          Eio_context.set_env env;
          ask ())))
;;

let of_the_named_codex ask =
  match Sys.getenv_opt codex_cli_variable with
  | None -> skip ()
  | Some command ->
    on_a_server (fun () ->
      ask (fun model -> Server.judge_on ground ~command ~model:(Some model)))
;;

let judged model = of_the_named_codex (fun judge -> judge model)

(* The candidate was measured and the measurement was judged, whichever way
   the judgement went. *)
let was_judged = function
  | Ok _ | Error (Server.Refused _) -> true
  | Error
      ( Server.No_model
      | Server.Executable_not_found _
      | Server.Not_measured _
      | Server.No_recorded_exec_globals ) -> false
;;

let refusals_to_string refusals =
  String.concat "\n" (List.map Judge.refusal_to_string refusals)
;;

(* The first case of the suite to ask about this model, so its two askers
   find nothing kept. *)
let test_askers_of_one_candidate_share_one_measurement () =
  let before = !measurements in
  let first, second =
    of_the_named_codex (fun judge ->
      Eio.Fiber.pair (fun () -> judge code_mode_model) (fun () -> judge code_mode_model))
  in
  check int "two askers started one measurement" 1 (!measurements - before);
  let counted = !measurements in
  let later = judged code_mode_model in
  check int "a later judgement measures nothing" counted !measurements;
  check bool "each asker got a judgement of the measurement" true
    (List.for_all was_judged [ first; second; later ]);
  check bool "the three judgements agree" true
    (Result.is_ok first = Result.is_ok second && Result.is_ok second = Result.is_ok later)
;;

let test_a_code_mode_model_is_admitted () =
  match judged code_mode_model with
  | Error not_admitted -> fail (Server.not_admitted_to_string not_admitted)
  | Ok admitted ->
    check (list string) "the hook hears a name for the MASC tool"
      [ Codex_asks_first_measure.masc_tool_name ]
      (List.map (fun (heard : Judge.heard_tool) -> heard.tool) (Judge.heard_tools admitted))
;;

let test_a_model_with_a_tool_search_is_refused () =
  match judged top_level_model with
  | Ok _ -> fail (top_level_model ^ " was admitted")
  | Error
      (( Server.No_model
       | Server.Executable_not_found _
       | Server.Not_measured _
       | Server.No_recorded_exec_globals ) as other) ->
    fail (Server.not_admitted_to_string other)
  | Error (Server.Refused refusals) ->
    check bool
      ("refused for the tool search entry it declares:\n" ^ refusals_to_string refusals)
      true
      (List.mem (Judge.Unnamed_tool_declared "tool_search") refusals)
;;

let unexpected = function
  | Ok _ -> fail "the candidate was admitted"
  | Error not_admitted -> fail (Server.not_admitted_to_string not_admitted)
;;

let test_a_runtime_without_a_model_is_not_measured () =
  let before = !measurements in
  (match Server.judge_on ground ~command:(own_executable ()) ~model:None with
   | Error Server.No_model -> ()
   | other -> unexpected other);
  check int "no measurement started" before !measurements
;;

let test_a_command_that_names_no_file_is_not_measured () =
  let before = !measurements in
  let command =
    Filename.concat (Filename.dirname (own_executable ())) "no-codex-of-this-name"
  in
  (match Server.judge_on ground ~command ~model:(Some code_mode_model) with
   | Error (Server.Executable_not_found _) -> ()
   | other -> unexpected other);
  check int "no measurement started" before !measurements
;;

(* The candidate is a file that is no Codex. A measurement that cannot find
   its two programs stops before it would start that file, and nothing is
   kept: the second question measures again. *)
let test_a_measurement_that_was_not_set_up_keeps_nothing () =
  let attempts = ref 0 in
  let without_programs : Server.ground =
    { locate =
        (fun (Program.Hook | Program.Probe) ->
          incr attempts;
          Error "not installed, for this case")
    ; recorded_exec_globals = (fun () -> Some [])
    }
  in
  let ask () =
    Server.judge_on
      without_programs
      ~command:(own_executable ())
      ~model:(Some "the model of a measurement that is never set up")
  in
  let first, second =
    on_a_server (fun () ->
      let first = ask () in
      first, ask ())
  in
  List.iter
    (function
      | Error (Server.Not_measured _) -> ()
      | other -> unexpected other)
    [ first; second ];
  check int "each question started a measurement" 2 !attempts
;;

let () =
  run "Codex asks first, measured"
    [ ( "a real Codex executable"
      , [ test_case "askers of one candidate share one measurement" `Slow
            test_askers_of_one_candidate_share_one_measurement
        ; test_case "a model whose tools are inside exec is admitted" `Slow
            test_a_code_mode_model_is_admitted
        ; test_case "a model that declares a tool search is refused" `Slow
            test_a_model_with_a_tool_search_is_refused
        ] )
    ; ( "a candidate that is never measured"
      , [ test_case "a runtime without a model" `Quick
            test_a_runtime_without_a_model_is_not_measured
        ; test_case "a command that names no file" `Quick
            test_a_command_that_names_no_file_is_not_measured
        ; test_case "a measurement that was not set up keeps nothing" `Quick
            test_a_measurement_that_was_not_set_up_keeps_nothing
        ] )
    ]
;;
