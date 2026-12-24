let () =
  let here = Filename.dirname Sys.executable_name in
  let at name = Filename.quote (Filename.concat here name) in
  exit (Sys.command (Printf.sprintf "python3 %s %s %s vst-phrase" (at "vst_compare/compare.py")
    (at "vst_compare/old") (at "masc-addon-worker")))
