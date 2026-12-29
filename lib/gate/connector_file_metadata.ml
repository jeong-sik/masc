let display_name name =
  if String.trim name = "" || name = "." || name = ".."
     || String.exists (function '/' | '\\' -> true | c -> Char.Ascii.is_control c) name
  then None else Some name
;;
