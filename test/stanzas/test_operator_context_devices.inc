; Operator context stage 1: registered devices, signals turned on and off,
; and their last values in a 0600 file that holds no coordinates.

(test
 (name test_operator_context_devices)
 (modules test_operator_context_devices)
 (libraries alcotest unix threads.posix masc.operator_context masc.fs_compat))
