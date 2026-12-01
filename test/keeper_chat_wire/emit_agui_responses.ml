(* Writes the recorded Keeper chat responses the AG-UI 1.0 order test reads
   (apps/fixtures/keeper_chat/agui_responses/; Agui_response_cases). Each
   argument is a target path <dir>/<case>.sse.gen. The targets must name
   every case once: a case without a target, or a target that names no
   case, stops this program, so the dune rule and the case list cannot
   drift apart. *)

let ( let* ) = Result.bind
let suffix = ".sse.gen"

let case_of_target path =
  let base = Filename.basename path in
  match
    if String.ends_with ~suffix base then
      let stem = String.sub base 0 (String.length base - String.length suffix) in
      List.find_opt (fun case -> String.equal (Agui_response_cases.name case) stem)
        Agui_response_cases.all
    else None
  with
  | Some case -> Ok (path, case)
  | None -> Error (path ^ ": names no case")

let write (path, case) =
  let* response = Agui_response_cases.response case in
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel response);
  Ok ()

let run targets =
  let* targets =
    List.fold_left
      (fun acc path ->
        let* targets = acc in
        let* target = case_of_target path in
        Ok (target :: targets))
      (Ok []) targets
  in
  let missing =
    List.filter
      (fun case -> not (List.exists (fun (_, target) -> target = case) targets))
      Agui_response_cases.all
  in
  match missing with
  | _ :: _ ->
    Error
      ("no target for the cases "
       ^ String.concat ", " (List.map Agui_response_cases.name missing))
  | [] ->
    List.fold_left
      (fun acc target ->
        let* () = acc in
        write target)
      (Ok ()) (List.rev targets)

let () =
  match run (List.tl (Array.to_list Sys.argv)) with
  | Ok () -> ()
  | Error detail ->
    prerr_endline ("emit_agui_responses: " ^ detail);
    exit 1
