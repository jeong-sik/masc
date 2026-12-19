(* The server's judgement of a Codex candidate, against a real Codex
   executable (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4
   and §7, layers 1b, 3a and 3b). The judge a server asks
   ([Keeper_codex_walk_judge]) measures the executable once and keeps what
   it saw; the conditions admit a model that puts its tools inside [exec]
   and refuse one that declares a tool search. The hook is the one a walk
   runs, [masc-codex-walk-hook], asking a desk the measurement starts.

   The executable is the one MASC_TEST_CODEX_CLI names. Without the variable
   the cases are skipped: no Codex is installed where the suites usually run.
   With it, an executable that cannot be started fails the case. No model is
   called and no login of the machine is read: the provider is a stand-in on
   loopback, and the one login a run uses is made up there.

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
let built_in_bin name =
  let own = Sys.executable_name in
  let own = if Filename.is_relative own then Filename.concat (Sys.getcwd ()) own else own in
  Unix.realpath
    (Filename.concat (Filename.dirname own) (Filename.concat "../../bin" name))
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
  match Sys.getenv_opt codex_cli_variable with
  | None -> skip ()
  | Some command ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let before = Eio_context.snapshot_state () in
        Fun.protect
          ~finally:(fun () -> Eio_context.restore_state before)
          (fun () ->
            Eio_context.set_switch sw;
            Eio_context.set_env env;
            ask (fun model -> Server.judge_on ground ~command ~model:(Some model)))))
;;

let judged model = on_a_server (fun judge -> judge model)

let refusals_to_string refusals =
  String.concat "\n" (List.map Judge.refusal_to_string refusals)
;;

let test_askers_of_one_candidate_share_one_measurement () =
  let before = !measurements in
  let first, second =
    on_a_server (fun judge ->
      Eio.Fiber.pair (fun () -> judge code_mode_model) (fun () -> judge code_mode_model))
  in
  check bool "two askers started at most one measurement" true (!measurements - before <= 1);
  let counted = !measurements in
  let later = judged code_mode_model in
  check int "a later judgement measures nothing" counted !measurements;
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
  | Error ((Server.No_model | Server.Executable_not_found _ | Server.Not_measured _) as other)
    -> fail (Server.not_admitted_to_string other)
  | Error (Server.Refused refusals) ->
    check bool
      ("refused for the tool search entry it declares:\n" ^ refusals_to_string refusals)
      true
      (List.mem (Judge.Unnamed_tool_declared "tool_search") refusals)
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
    ]
;;
