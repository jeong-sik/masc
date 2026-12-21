(test
 (name test_attachments_http_and_gc)
 (modules test_attachments_http_and_gc)
 (deps (env_var MASC_TEST_MEDIA_TOOLS))
 (libraries masc_test_deps masc.attachment_store masc_compression base64))
