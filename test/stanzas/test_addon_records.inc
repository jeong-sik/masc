(test
 (name test_addon_records)
 (modules test_addon_records old_checkpoint)
 (libraries alcotest masc.machine_checkpoint masc.masc_compression fs_compat yojson unix base64))
