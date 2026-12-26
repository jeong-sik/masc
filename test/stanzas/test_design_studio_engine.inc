(library
 (name design_studio_played)
 (modules design_studio_played)
 (libraries alcotest eio masc.design_studio_worker masc.fs_compat masc.line_program yojson))

(test
 (name test_design_studio_engine)
 (modules test_design_studio_engine)
 (libraries alcotest design_studio_played eio eio.mock masc.design_studio_worker masc.line_program yojson))
