(test
 (name test_attachment_store)
 (modules test_attachment_store)
 (deps (env_var MASC_TEST_MEDIA_TOOLS))
 (libraries alcotest eio eio_main masc.attachment_store masc.media_format masc_compression masc_core masc.fs_compat masc_process yojson unix zipc))
