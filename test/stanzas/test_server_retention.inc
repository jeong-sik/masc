(test
 (name test_server_retention)
 (modules test_server_retention)
 (libraries masc_server masc_test_deps masc.config_dir_resolver alcotest fs_compat sqlite3 unix))
