(test
 (name test_attachment_store)
 (modules test_attachment_store)
 (deps fixtures/attachment-mime-names.json)
 (libraries alcotest attachment_files eio eio_main masc.agent_core.digest masc.attachment_store masc.media_format masc_compression masc_core masc.fs_compat masc_process yojson unix zipc))
