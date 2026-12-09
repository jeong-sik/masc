; The patchbay GraphQL shows a jack's module, port and port argument from the
; grammar's parse. One row per grammar constructor is read back through a
; schema built from the module's own types.
(test
 (name test_graphql_patchbay_jack_parts)
 (modules test_graphql_patchbay_jack_parts)
 (libraries alcotest graphql graphql_parser yojson masc masc.patchbay_stage))
