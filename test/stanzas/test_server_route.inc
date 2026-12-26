; Typed route registration: the kind each route records and the wrapper it gets.

(test
 (name test_server_route)
 (modules test_server_route)
 (action (run %{test}))
 (libraries masc_test_deps masc.server masc.model_inference_metrics alcotest yojson base64 masc.string_util bigstringaf httpun eio eio_main eio.mock
  random_font masc.skill_reference masc.soundfont_instrument masc.soundfont_reading_laws))
