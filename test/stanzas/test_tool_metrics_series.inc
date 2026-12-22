(test
 (name test_tool_metrics_series)
 (modules test_tool_metrics_series)
 (libraries masc_test_deps masc.tool_metrics_store masc.tool_types masc.sample_rank masc.sqlite_file))

(test
 (name test_measured_samples)
 (modules test_measured_samples)
 (libraries alcotest masc.sample_rank zarith))
