(** Argument parsing for masc-lane-cli-probe, split from the executable so
    tests can pin it. Every rejection returns [Error]; the executable prints
    {!usage} and exits 2 for all of them. *)

let usage =
  "masc-lane-cli-probe --lane <librarian|hitl> --runtime <id> [--trials N] [--base-path PATH]"

type args =
  { lane : string
  ; runtime : string
  ; trials : int
  ; base_path : string option
  }

let default_trials = 3

let parse_args argv =
  let rec loop lane runtime trials base_path = function
    | "--lane" :: value :: rest -> loop value runtime trials base_path rest
    | "--runtime" :: value :: rest -> loop lane value trials base_path rest
    | "--trials" :: value :: rest ->
      (match int_of_string_opt (String.trim value) with
       | Some n when n > 0 -> loop lane runtime n base_path rest
       | _ -> Error (Printf.sprintf "invalid --trials %S: expected a positive integer" value))
    | "--base-path" :: value :: rest -> loop lane runtime trials (Some value) rest
    | [] -> Ok { lane; runtime; trials; base_path }
    | other :: _ -> Error ("unexpected argument: " ^ other)
  in
  loop "" "" default_trials None argv
;;
