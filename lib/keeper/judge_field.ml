let explained ~told slot =
  if told
  then
    Prompt_registry.render_prompt_template slot []
    |> Result.map (fun paragraph -> "\n" ^ paragraph ^ "\n")
  else Ok ""
;;

let either ~told slot ~untold =
  Prompt_registry.render_prompt_template (if told then slot else untold) []
;;
