(** [Query.toolQuality] counts the failed calls of every Keeper, and everybody who
    may read the workspace may ask it. It names the kind of a failure. The words
    of the call, which can be one person's, are not in the answer. *)

open Masc

(* What one person told a Keeper, as the failed calls below repeat it. *)
let words = "the salary review of the night shift"

let log_failed ?failure_class output_text =
  Keeper_tool_call_log.log_call ~keeper_name:"scribe" ~tool_name:"Execute"
    ~input:(`Assoc []) ~output_text ~result_bytes:(String.length output_text)
    ~duration_ms:3.0 ~wire_outcome:Tool_result.Error
    ?disposition:(Option.map (fun class_ -> Tool_result.Failed class_) failure_class)
    ()
;;

let refused = Yojson.Safe.to_string (`Assoc [ "ok", `Bool false; "error", `String words ])

(* The output of a tool that ran a process, with the status as its producer
   writes it. *)
let ran status =
  Yojson.Safe.to_string
    (`Assoc
      [ "ok", `Bool false
      ; "op", `String words
      ; "status", Exec_core.process_status_to_json status
      ; "error_detail", `String words
      ])
;;

let test_a_failed_call_is_counted_by_its_kind () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_dir "tool-quality-" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Fs_compat.remove_tree base_path)
  @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let config = Workspace_utils.default_config base_path in
  ignore (Workspace.init config ~agent_name:None);
  Keeper_tool_call_log.reset_for_testing ();
  Keeper_tool_call_log.init ~base_path ();
  log_failed ~failure_class:Tool_result.Policy_rejection words;
  log_failed ~failure_class:Tool_result.Workflow_rejection refused;
  log_failed ~failure_class:Tool_result.Runtime_failure (ran (Unix.WEXITED 2));
  log_failed ~failure_class:Tool_result.Runtime_failure (ran Process_eio.timed_out_status);
  log_failed refused;
  let caller =
    { (Masc_test_deps.operator_caller ()) with
      Auth_gate.role = Masc_domain.Worker
    ; narrowing = Auth.Unnarrowed
    }
  in
  let answer =
    Masc_test_graphql.handle_query ~config ~caller ~allow_mutations:false
      ~query:
        {|{ toolQuality(n: 50) {
              byTool { name } byKeeper { name } byRuntime { name }
              failureCategories { category count }
            } }|}
      ()
  in
  let categories =
    let open Yojson.Safe.Util in
    Yojson.Safe.from_string answer.body
    |> member "data" |> member "toolQuality" |> member "failureCategories" |> to_list
    |> List.map (fun row -> row |> member "category" |> to_string, row |> member "count" |> to_int)
  in
  let class_name = Tool_result.tool_failure_class_to_string in
  Alcotest.(check (slist (pair string int) compare)) "each failed call under its kind"
    [ class_name Tool_result.Policy_rejection, 1
    ; class_name Tool_result.Workflow_rejection, 1
    ; "exit_2", 1
    ; "timeout", 1
    ; "unclassified", 1
    ]
    categories;
  Alcotest.(check bool) "the words of a call are not in the answer" false
    (Astring.String.is_infix ~affix:words answer.body)
;;

let () =
  Alcotest.run "tool_quality_classify"
    [ ( "failure categories"
      , [ Alcotest.test_case "a failed call is counted by its kind, without its words" `Quick
            test_a_failed_call_is_counted_by_its_kind
        ] )
    ]
;;
