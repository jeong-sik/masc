; Operator context stage 1: each tab's report numbers, a reconnected tab that
; outlives its old connection's late close, and the device's connection and
; viewing worked out from its open tabs.

(test
 (name test_operator_context_tabs)
 (modules test_operator_context_tabs)
 (libraries alcotest masc.operator_context))
