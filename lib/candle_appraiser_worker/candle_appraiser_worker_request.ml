module Json = Addon_records.Json

type t = { id : string; mark : string; sent : Yojson.Safe.t; listed : Yojson.Safe.t; bytes : int }

let ( let* ) = Result.bind

let kept_text record =
  let* text = Result.map_error (fun problem -> "it cannot be kept: " ^ Json.describe problem)
      (Json.dumps ~sort_keys:true ~separators:Json.Compact ~allow_nan:false record) in
  let* _ = Result.map_error (fun problem -> "it cannot be kept: " ^ problem) (Json.of_string text) in
  Ok text

let record sent = `Assoc [ "request", sent ]

let fields ?optional context required value =
  Result.map_error Json_decode_fields.decode_error_to_string
    (Json_decode_fields.Typed.object_fields ~context ~required ?optional value)

let text given key = match List.assoc_opt key given with
  | Some (`String text) when not (Json.is_blank text) -> Ok text
  | Some _ | None -> Error (key ^ " must be non-blank text")

let object_ given key = match List.assoc_opt key given with
  | Some (`Assoc _ as value) -> Ok value
  | Some _ | None -> Error (key ^ " must be an object")

(* A relation names the task it is about. Nothing else has one. *)
let stage given =
  let* stage = text given "stage" in
  match stage, List.assoc_opt "task_id" given with
  | "relation", Some _ -> Result.map (fun (_ : string) -> stage) (text given "task_id")
  | "relation", None -> Error "a relation names its task_id"
  | ("grade" | "weights"), None -> Ok stage
  | ("grade" | "weights"), Some _ -> Error "only a relation names a task_id"
  | _, (Some _ | None) -> Error "stage must be grade, relation or weights"

let identity = [ "goal_id"; "request_id"; "verification_run_id" ]

(* The keys go in the order in which the record is written, so the host is sent
   the same bytes before and after a start. *)
let read sent =
  let sent = Yojson.Safe.sort sent in
  let* given = fields "appraisal request" ~optional:[ "task_id" ]
      [ "request_id"; "identity"; "stage"; "input"; "schema"; "prompt" ] sent in
  let* id = text given "request_id" in
  let* of_whom = object_ given "identity" in
  let* of_whom = fields "identity" identity of_whom in
  let* () = List.fold_left (fun checked key ->
      let* () = checked in
      Result.map (fun (_ : string) -> ()) (text of_whom key)) (Ok ()) identity in
  let* stage = stage given in
  let* _ = object_ given "input" in
  let* schema = object_ given "schema" in
  let* prompt = text given "prompt" in
  let* mark = Result.map_error (fun problem -> "it cannot be kept: " ^ Json.describe problem) (Json.digest sent) in
  let* (_ : string) = kept_text (record sent) in
  let listed = `Assoc [
      "kind", `String "exact_output"; "request_id", `String id; "output", `String stage;
      "messages", `List [ `Assoc [ "role", `String "user"; "text", `String prompt ] ]; "schema", schema ] in
  Ok { id; mark; sent; listed;
       bytes = String.length (Yojson.Safe.to_string listed) }
