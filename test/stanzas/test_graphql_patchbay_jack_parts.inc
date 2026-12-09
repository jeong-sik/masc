; The patchbay GraphQL shows a jack's module, port and port argument from the
; grammar's parse: a Goal's out.completed and a schedule's out.completed come
; out as different ports.
(test
 (name test_graphql_patchbay_jack_parts)
 (modules test_graphql_patchbay_jack_parts)
 (libraries alcotest masc masc.patchbay_stage))
