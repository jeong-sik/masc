(* Checks recorded Keeper chat responses against the AG-UI 1.0 order rules
   (Agui_order; RFC-agui-1-0-conformance D1 「순서 시험」). Each argument is
   one response as SSE. Prints the first broken rule of every file that
   breaks one, and exits 1 if any does. *)

let check_file path =
  let text = In_channel.with_open_bin path In_channel.input_all in
  match Agui_order.frames_of_sse text with
  | Error detail -> Error (Printf.sprintf "%s: %s" path detail)
  | Ok events ->
    (match Agui_order.check (List.map snd events) with
     | Ok () -> Ok (List.length events)
     | Error { index; rule } ->
       let id =
         match List.nth_opt events index with
         | Some (Some id, _) -> id
         | Some (None, _) | None -> "-"
       in
       Error
         (Printf.sprintf "%s: frame %d (id %s): %s" path (index + 1) id
            (Agui_order.rule_to_string rule)))

let () =
  match List.tl (Array.to_list Sys.argv) with
  | [] ->
    prerr_endline "usage: agui_order_check <response.sse>...";
    exit 2
  | paths ->
    let results = List.map check_file paths in
    let failures = List.filter_map (function Error e -> Some e | Ok _ -> None) results in
    List.iter prerr_endline failures;
    let frames = List.fold_left (fun n -> function Ok k -> n + k | Error _ -> n) 0 results in
    Printf.printf "responses %d, frames %d, out of order %d\n" (List.length paths) frames
      (List.length failures);
    if failures <> [] then exit 1
