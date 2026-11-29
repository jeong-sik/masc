(* agui_schema_check SCHEMA SOURCE FRAMES

   Validates every frame in FRAMES (the fixture list the Keeper chat
   encoder writes, [{"case": ..., "frame": ...}]) against the AG-UI 1.0
   definition of its own type and against Event, the union of every event
   (RFC-agui-1-0-conformance D1). SCHEMA must hash to the sha256 SOURCE
   records, so an edited copy is refused rather than used.

   Prints each failing frame, then the violations counted by keyword and
   location. Exits 0 when every frame passes both checks, 1 when one does
   not, and 2 when an input cannot be read or FRAMES lists no frame. *)

open Agui_json_schema

let event_def = "Event"

let ( let* ) = Result.bind
let errorf fmt = Printf.ksprintf (fun message -> Error message) fmt

let map_result f items =
  List.fold_left (fun acc item ->
    let* acc = acc in
    let* value = f item in
    Ok (value :: acc))
    (Ok []) items
  |> Result.map List.rev

let read_file path =
  match In_channel.with_open_bin path In_channel.input_all with
  | contents -> Ok contents
  | exception Sys_error message -> Error message

(* SOURCE lines are "url: ...", "fetched: ..." and "sha256: ...", each once;
   blank lines and lines starting with '#' are comments. *)
let source_sha256 path =
  let* contents = read_file path in
  let* fields =
    contents |> String.split_on_char '\n'
    |> List.filter (fun line -> String.trim line <> "" && not (String.starts_with ~prefix:"#" line))
    |> map_result (fun line ->
      match String.index_opt line ':' with
      | Some i ->
        Ok (String.sub line 0 i, String.trim (String.sub line (i + 1) (String.length line - i - 1)))
      | None -> errorf "%s: %S is not a \"name: value\" line" path line)
  in
  match List.sort String.compare (List.map fst fields), List.assoc_opt "sha256" fields with
  | [ "fetched"; "sha256"; "url" ], Some sha256 -> Ok sha256
  | names, (Some _ | None) ->
    errorf "%s: needs url, fetched and sha256 once each, has [%s]" path (String.concat ", " names)

let parse_json ~path contents =
  match Yojson.Safe.from_string ~fname:path contents with
  | json -> Json_value.of_yojson json |> Result.map_error Json_value.parse_error_to_string
  | exception Yojson.Json_error message -> Error message

let member name : Json_value.t -> Json_value.t option = function
  | Object members -> List.assoc_opt name members
  | Null | Bool _ | Number _ | String _ | Array _ -> None

let ( let+ ) option f = Option.bind option f

(* The definition each frame type names, read from the schema itself: every
   Event branch is {"$ref": "#/$defs/<name>"} and that definition fixes
   properties.type to one const. *)
let definitions_by_type schema_path schema =
  let def name = let+ defs = member "$defs" schema in member name defs in
  let type_const name =
    let+ definition = def name in
    let+ properties = member "properties" definition in
    let+ type_schema = member "type" properties in
    member "const" type_schema
  in
  match (let+ event = def event_def in member "oneOf" event) with
  | Some (Array branches) ->
    map_result (fun branch ->
      match member "$ref" branch with
      | Some (String reference) ->
        (match String.split_on_char '/' reference with
         | [ "#"; "$defs"; name ] ->
           (match type_const name with
            | Some (String frame_type) -> Ok (frame_type, name)
            | Some (Null | Bool _ | Number _ | Array _ | Object _) | None ->
              errorf "%s: %s has no string properties.type.const" schema_path name)
         | [] | [ _ ] | [ _; _ ] | [ _; _; _ ] | _ :: _ :: _ :: _ :: _ ->
           errorf "%s: Event branch $ref %S is not #/$defs/<name>" schema_path reference)
      | Some (Null | Bool _ | Number _ | Array _ | Object _) | None ->
        errorf "%s: an Event branch is not a $ref" schema_path)
      branches
  | Some (Null | Bool _ | Number _ | String _ | Object _) | None ->
    errorf "%s: $defs.%s.oneOf is not a list" schema_path event_def

let frames path =
  let* contents = read_file path in
  let* cases = parse_json ~path contents in
  match cases with
  | Array [] -> errorf "%s: lists no frame" path
  | Array cases ->
    map_result (fun case ->
      match member "case" case, member "frame" case with
      | Some (String name), Some frame -> Ok (name, frame)
      | Some (Null | Bool _ | Number _ | Array _ | Object _), _ | None, _ | _, None ->
        errorf "%s: every entry needs a string \"case\" and a \"frame\"" path)
      cases
  | Null | Bool _ | Number _ | String _ | Object _ -> errorf "%s: expected a list of cases" path

let describe (violation : Json_schema.violation) =
  let detail =
    match violation.kind with
    | Type_mismatch types -> " " ^ String.concat "|" (List.map Json_schema.type_name types)
    | Missing_required name -> " " ^ name
    | Below_minimum bound | Above_maximum bound -> " " ^ Json_value.number_to_string bound
    | Too_few_items count -> " " ^ string_of_int count
    | Pattern_mismatch source -> " " ^ source
    | One_of_mismatch matched -> Printf.sprintf " (%d matched)" matched
    | Additional_properties _ | Unevaluated_properties _ | Const_mismatch | Enum_mismatch
    | Not_matched | False_schema ->
      ""
  in
  let at = match violation.at with "" -> "(frame)" | at -> at in
  Printf.sprintf "%s%s at %s" (Json_schema.kind_keyword violation.kind) detail at

let rejected_members (violation : Json_schema.violation) =
  match violation.kind with
  | Additional_properties members | Unevaluated_properties members -> members
  | Type_mismatch _ | Const_mismatch | Enum_mismatch | Below_minimum _ | Above_maximum _
  | Too_few_items _ | Pattern_mismatch _ | Missing_required _ | One_of_mismatch _ | Not_matched
  | False_schema ->
    []

type checked = {
  case : string;
  frame_type : string option;
  own : (Json_schema.violation list, string) result;
  is_event : bool;
}

let passes checked =
  match checked.own with Ok [] -> checked.is_event | Ok (_ :: _) | Error _ -> false

let tally keys =
  List.sort_uniq compare keys
  |> List.map (fun key -> (key, List.length (List.filter (( = ) key) keys)))

let report results =
  List.iter (fun checked ->
    if not (passes checked) then begin
      Printf.printf "%s:%s\n" checked.case (if checked.is_event then "" else " not an Event");
      match checked.own with
      | Error reason -> Printf.printf "  %s\n" reason
      | Ok violations ->
        List.iter (fun violation ->
          Printf.printf "  %s%s\n" (describe violation)
            (match rejected_members violation with
             | [] -> ""
             | rejected -> ": " ^ String.concat ", " rejected))
          violations
    end)
    results;
  let violations = List.concat_map (fun c -> Result.value c.own ~default:[]) results in
  Printf.printf "\nframes %d, invalid against Event %d\n" (List.length results)
    (List.length (List.filter (fun c -> not c.is_event) results));
  tally (List.map describe violations)
  |> List.sort (fun (a, n) (b, m) -> match Int.compare m n with 0 -> String.compare a b | c -> c)
  |> List.iter (fun (label, n) -> Printf.printf "  %3d  %s\n" n label);
  match
    List.concat_map (fun c ->
      let frame_type = Option.value c.frame_type ~default:"(no type)" in
      Result.value c.own ~default:[]
      |> List.concat_map (fun v -> List.map (fun m -> (frame_type, m)) (rejected_members v)))
      results
  with
  | [] -> ()
  | rejected ->
    print_endline "members additionalProperties or unevaluatedProperties rejected, by (type, member).";
    print_endline "A failing allOf branch leaves its own members unevaluated (BaseEvent's timestamp):";
    tally rejected
    |> List.iter (fun ((frame_type, m), n) -> Printf.printf "  %-26s %-22s %d\n" frame_type m n)

let run schema_path source_path frames_path =
  let* expected = source_sha256 source_path in
  let* schema_bytes = read_file schema_path in
  let actual = Agent_core_sha256.(to_hex (digest_string schema_bytes)) in
  let* () =
    if String.equal (String.lowercase_ascii expected) actual then Ok ()
    else errorf "%s hashes to %s, %s records %s" schema_path actual source_path expected
  in
  let* schema_json = parse_json ~path:schema_path schema_bytes in
  let* schema = Json_schema.compile schema_json |> Result.map_error Json_schema.compile_error_to_string in
  let* by_type = definitions_by_type schema_path schema_json in
  let* () =
    if Json_schema.has_def schema event_def then Ok ()
    else errorf "%s: $defs has no %s" schema_path event_def
  in
  let* cases = frames frames_path in
  let check (case, frame) =
    let frame_type =
      match member "type" frame with
      | Some (String t) -> Some t
      | Some (Null | Bool _ | Number _ | Array _ | Object _) | None -> None
    in
    let own =
      match frame_type with
      | None -> Error "no string type"
      | Some t ->
        (match Option.bind (List.assoc_opt t by_type) (fun def -> Json_schema.validate_def schema def frame) with
         | Some violations -> Ok violations
         | None -> Error (Printf.sprintf "type %S names no event definition" t))
    in
    let is_event =
      match Json_schema.validate_def schema event_def frame with
      | Some [] -> true
      | Some (_ :: _) | None -> false
    in
    { case; frame_type; own; is_event }
  in
  let results = List.map check cases in
  report results;
  Ok (if List.for_all passes results then 0 else 1)

let () =
  match Sys.argv with
  | [| _; schema; source; frames |] ->
    (match run schema source frames with
     | Ok code -> exit code
     | Error message ->
       prerr_endline ("agui_schema_check: " ^ message);
       exit 2)
  | _ ->
    prerr_endline "usage: agui_schema_check SCHEMA SOURCE FRAMES";
    exit 2
