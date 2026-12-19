(* The Codex walk measurement against a real Codex executable
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4.4 and §7,
   layers 1b, 3a and 3b): the conditions admit a model that puts its tools
   inside [exec] and refuse one that declares a tool search. The hook is the
   one a walk runs, [masc-codex-walk-hook], asking a desk this suite starts.

   The executable is the one MASC_TEST_CODEX_CLI names. Without the variable
   the cases are skipped: no Codex is installed where the suites usually run.
   With it, an executable that cannot be started fails the case. No model is
   called and no login of the machine is read: the provider is a stand-in on
   loopback, and the one login a run uses is made up there.

   The model names are the catalog names of codex-cli 0.179.0, the version
   the test workflow installs for this suite. *)
open Alcotest

module Judge = Runtime_codex_asks_first
module Measure = Codex_asks_first_measure
module Desk = Runtime_codex_walk_hook_desk

let codex_cli_variable = "MASC_TEST_CODEX_CLI"
let code_mode_model = "gpt-6.2-sol"
let top_level_model = "gpt-5.5"

(* The global names of [exec] in codex-cli 0.179.0: the record the judgement
   compares a measurement with (RFC §3.4, §4.4 item 7). A server reads its
   record from operator configuration; this suite carries the one for the
   executable the test workflow installs. *)
let exec_globals_of_codex_cli_0_179_0 =
  [ "ALL_TOOLS"; "AggregateError"; "Array"; "ArrayBuffer"; "AsyncDisposableStack"
  ; "BigInt"; "BigInt64Array"; "BigUint64Array"; "Boolean"; "DataView"; "Date"
  ; "DisposableStack"; "Error"; "EvalError"; "FinalizationRegistry"; "Float16Array"
  ; "Float32Array"; "Float64Array"; "Function"; "Infinity"; "Int16Array"
  ; "Int32Array"; "Int8Array"; "Intl"; "Iterator"; "JSON"; "Map"; "Math"; "NaN"
  ; "Number"; "Object"; "Promise"; "Proxy"; "RangeError"; "ReferenceError"
  ; "Reflect"; "RegExp"; "Set"; "String"; "SuppressedError"; "Symbol"
  ; "SyntaxError"; "TypeError"; "URIError"; "Uint16Array"; "Uint32Array"
  ; "Uint8Array"; "Uint8ClampedArray"; "WeakMap"; "WeakRef"; "WeakSet"
  ; "as_settled"; "audio"; "clearTimeout"; "content"; "decodeURI"
  ; "decodeURIComponent"; "encodeURI"; "encodeURIComponent"; "escape"; "eval"
  ; "exit"; "generatedImage"; "globalThis"; "image"; "isFinite"; "isNaN"; "load"
  ; "notify"; "parseFloat"; "parseInt"; "setTimeout"; "store"; "stream_settled"
  ; "text"; "tools"; "undefined"; "unescape"; "yield_control"
  ]
;;

(* A directory of this test's own, entered by its user alone. Everything in
   it is removed afterwards. *)
let with_directory prefix f =
  let directory = Filename.temp_dir ~perms:0o700 prefix "" in
  (* The mode asked for is cut by the process's umask; the desk wants exactly
     this one. *)
  Unix.chmod directory 0o700;
  let rec remove path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path
    | _ -> Sys.remove path
  in
  (* A cleanup that fails must not replace what the case found. *)
  let finally () =
    match remove directory with
    | () -> ()
    | exception Sys_error detail -> prerr_endline ("could not remove " ^ directory ^ ": " ^ detail)
    | exception Unix.Unix_error (error, _, name) ->
      prerr_endline ("could not remove " ^ name ^ ": " ^ Unix.error_message error)
  in
  Fun.protect ~finally (fun () -> f directory)
;;

(* The probe is built beside this executable and the walk hook in [bin]
   ([deps] of the test stanza). Codex starts them from another directory, so
   the paths are made absolute. *)
let beside_this_executable relative =
  let own = Sys.executable_name in
  let own = if Filename.is_relative own then Filename.concat (Sys.getcwd ()) own else own in
  Filename.concat (Filename.dirname own) relative
;;

let probe_program () = beside_this_executable "codex_asks_first_probe.exe"

let hook_program () =
  Unix.realpath
    (beside_this_executable (Filename.concat "../../bin" "masc_codex_walk_hook.exe"))
;;

(* A hook that never answers takes its limit on every call, so that turn
   is given the short one. *)
let limits : Measure.limits = { turn_s = 180; hook_s = 20; unanswered_hook_s = 3 }

let judged model =
  match Sys.getenv_opt codex_cli_variable with
  | None -> skip ()
  | Some cli_path ->
    with_directory "masc-codex-asks-first-" (fun directory ->
      (* The desk has a short directory of its own: a socket path holds about
         a hundred bytes. *)
      with_directory "masc-desk-" (fun desk_directory ->
        let measured =
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              match Desk.start ~sw ~directory:desk_directory with
              | Error detail -> Error ("the walk hook desk did not start: " ^ detail)
              | Ok desk ->
                let setting : Measure.setting =
                  { probe_program = probe_program ()
                  ; hook_program = hook_program ()
                  ; desk
                  ; directory
                  ; account = Masc_test_deps.authorized_account (Masc_test_deps.codex_account ())
                  ; limits
                  }
                in
                Measure.measure ~env setting { cli_path; model }))
        in
        match measured with
        | Error detail -> fail ("the measurement did not finish: " ^ detail)
        | Ok observation ->
          Judge.admit ~recorded_exec_globals:exec_globals_of_codex_cli_0_179_0 observation))
;;

let refusals_to_string refusals =
  String.concat "\n" (List.map Judge.refusal_to_string refusals)
;;

let test_a_code_mode_model_is_admitted () =
  match judged code_mode_model with
  | Error refusals -> fail (refusals_to_string refusals)
  | Ok admitted ->
    check (list string) "the hook hears a name for the MASC tool" [ Measure.masc_tool_name ]
      (List.map (fun (heard : Judge.heard_tool) -> heard.tool) (Judge.heard_tools admitted))
;;

let test_a_model_with_a_tool_search_is_refused () =
  match judged top_level_model with
  | Ok _ -> fail (top_level_model ^ " was admitted")
  | Error refusals ->
    check bool
      ("refused for the tool search entry it declares:\n" ^ refusals_to_string refusals)
      true
      (List.mem (Judge.Unnamed_tool_declared "tool_search") refusals)
;;

let () =
  run "Codex asks first, measured"
    [ ( "a real Codex executable"
      , [ test_case "a model whose tools are inside exec is admitted" `Slow
            test_a_code_mode_model_is_admitted
        ; test_case "a model that declares a tool search is refused" `Slow
            test_a_model_with_a_tool_search_is_refused
        ] )
    ]
;;
