(test
 (name test_coding_eval_cases)
 (modules test_coding_eval_cases)
 ;; scripts/harness_coding_eval.sh, which these cases run, calls this program.
 (deps coding_eval_report_cli.exe)
 (libraries alcotest masc_test_deps coding_eval_lib masc_keeper_operation_identity))
