let commands = ["pdftotext"; "pdftoppm"]
let missing () = List.filter (fun command -> not (Executable_path.command_available command)) commands

type check =
  | Missing of string
  | Started of { command : string; output : string }
  | Failed of { command : string; status : Unix.process_status; detail : string }
type t = check list

let observe () =
  List.map (fun command ->
    if not (Executable_path.command_available command) then Missing command
    else
      match Program_probe.version command ~flag:"-v" with
      | Program_probe.Answered output -> Started {command;output}
      | Program_probe.Not_answered {status;detail} -> Failed {command;status;detail}) commands

let available checks =
  List.length checks = List.length commands
  && List.for_all (function Started _ -> true | Missing _ | Failed _ -> false) checks

let to_json checks =
  let rows = List.map (function
    | Missing command -> `Assoc ["command",`String command;"status",`String "missing"]
    | Started {command;output} -> `Assoc
        ["command",`String command;"status",`String "started";"output",`String output]
    | Failed {command;status;detail} ->
      `Assoc ["command",`String command;"status",`String "failed";"process",Program_probe.process_to_json status;"detail",`String detail]) checks in
  `Assoc ["schema",`String "masc.pdf_tools_readiness.v1";
          "status",`String (if available checks then "tools_available" else "unavailable");
          "scope",`String "current_process_environment";
          "checks",`List rows;"pdf_inspection",`String "not_run"]
