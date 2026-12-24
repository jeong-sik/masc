let () =
  let here = Filename.dirname Sys.executable_name in
  let at name = Filename.quote (Filename.concat here name) in
  exit (Sys.command (Printf.sprintf "WORLDS=240 python3 %s %s %s" (at "candle_compare/compare.py")
    (at "candle_compare/old") (at "masc-addon-worker")))
