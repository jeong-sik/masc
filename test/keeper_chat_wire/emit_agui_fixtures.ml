(* Writes the AG-UI frame fixtures native clients decode
   (apps/fixtures/keeper_chat/). Each frame is the server encoder's output
   for one case, with object keys sorted, so the fixture compares JSON
   values: an encoder that writes the same keys in another order leaves it
   unchanged.

   The cases are Agui_frame_cases' option combinations, then one projected
   frame per CUSTOM name and an attachment before any run
   (Custom_name_cases). The names and frame types come from the wire ATD,
   read as atd-native-gen reads it: a name with no source
   fails Custom_name_cases' match, and a frame type no case writes stops this
   program, so the fixtures hold one or more of each (RFC-agui-1-0-conformance
   D1).

   agui_frames.json lists {case, frame}. agui_frames.sse carries the same
   frames as one SSE stream framed by the server's Sse_wire. Each frame's id
   is a chat frame position <n>:0, n counting the cases from 1. *)

let ( let* ) = Result.bind
let frame_json event = Agui_frame_cases.normalize (Ag_ui.event_to_json event)

(* The CUSTOM names' and frame types' JSON names, in ATD order. *)
let wire_names atd_path =
  let* defs = Atd_native.Native_ir.of_module (Atd.Util.load_file atd_path) in
  let custom_names =
    List.find_map
      (fun (def : Atd_native.Native_ir.def) ->
        match def with
        | Enum { name = "custom_name"; cases; _ } ->
          Some (List.map (fun (case : Atd_native.Native_ir.enum_case) -> case.case_json) cases)
        | Record _ | Enum _ | Tagged _ -> None)
      defs
  in
  let frame_types =
    List.find_map
      (fun (def : Atd_native.Native_ir.def) ->
        match def with
        | Tagged { name = "frame"; cases; _ } ->
          Some (List.map (fun (case : Atd_native.Native_ir.tagged_case) -> case.tag_json) cases)
        | Record _ | Enum _ | Tagged _ -> None)
      defs
  in
  match custom_names, frame_types with
  | Some custom_names, Some frame_types -> Ok (custom_names, frame_types)
  | None, _ -> Error (atd_path ^ ": no custom_name enum")
  | _, None -> Error (atd_path ^ ": no frame sum")

let custom_name_of_json json_name =
  match
    Keeper_chat_wire.Keeper_chat_wire_j.custom_name_of_string
      (Yojson.Safe.to_string (`String json_name))
  with
  | name -> Ok name
  | exception Atdgen_runtime.Oj_run.Error detail ->
    Error (Printf.sprintf "%s: the wire reader refuses it: %s" json_name detail)

let frame_type event =
  match Ag_ui.event_to_json event with
  | `Assoc fields ->
    (match List.assoc_opt "type" fields with
     | Some (`String kind) -> Some kind
     | Some _ | None -> None)
  | _ -> None

let cases atd_path =
  let* custom_names, frame_types = wire_names atd_path in
  let* projected =
    Custom_name_cases.with_base_path (fun base_path ->
      let* projected =
        List.fold_left
          (fun acc json_name ->
            let* cases = acc in
            let* name = custom_name_of_json json_name in
            let* case = Custom_name_cases.case ~base_path ~json_name name in
            Ok (case :: cases))
          (Ok []) custom_names
      in
      let* outside = Custom_name_cases.before_run_started ~base_path in
      Ok (List.rev (outside :: projected)))
  in
  let cases = Agui_frame_cases.cases @ projected in
  let written = List.filter_map (fun (_, event) -> frame_type event) cases in
  match List.filter (fun kind -> not (List.mem kind written)) frame_types with
  | [] -> Ok cases
  | missing -> Error ("no case writes the frame types " ^ String.concat ", " missing)

let json cases =
  `List
    (List.map
       (fun (name, event) -> `Assoc [ "case", `String name; "frame", frame_json event ])
       cases)
  |> Yojson.Safe.pretty_to_string
  |> print_endline

let sse cases =
  List.iteri
    (fun index (_, event) ->
      print_string
        (Sse_wire.format_chat_frame_yojson
           ~position:(Chat_frame_position.first ~seq:(index + 1))
           (frame_json event)))
    cases

let () =
  match Sys.argv with
  | [| _; format; atd_path |] when String.equal format "json" || String.equal format "sse" ->
    (match cases atd_path with
     | Error detail ->
       prerr_endline ("emit_agui_fixtures: " ^ detail);
       exit 1
     | Ok cases -> if String.equal format "json" then json cases else sse cases)
  | _ ->
    prerr_endline "usage: emit_agui_fixtures (json|sse) <keeper_chat_wire.atd>";
    exit 2
