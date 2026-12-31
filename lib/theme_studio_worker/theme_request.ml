module Shape = Argument_shape
open Result.Syntax

type package = {
  revision : string;
  max_reply_bytes : int;
  bases : Theme_palette.bases;
  system : string;
}

let load () =
  let file name =
    Option.to_result ~none:("Theme Studio carries no " ^ name) (Theme_studio_files.read name) in
  let json name =
    let* bytes = file name in
    Addon_records.Json.of_string bytes in
  let* manifest = file "lane.toml" in
  let* { Lane_worker_manifest.revision; max_reply_bytes } = Lane_worker_manifest.read manifest in
  let* schema = json "schemas/palette.json" in
  let* groups = json "bases.json" in
  let* bases = Theme_palette.bases ~schema groups in
  let* prompt = file "prompts/palette.md" in
  let system = prompt ^ "\nBase groups by surface colour\n" ^ Yojson.Safe.to_string groups in
  Ok { revision; max_reply_bytes; bases; system }

let brief =
  Shape.at_most 400
  |> Shape.marked ("title", `String "원하는 분위기")
  |> Shape.told "색이나 분위기를 적어 주세요. 이 내용은 선택한 모델에 전달됩니다."

let digest text = Digestif.SHA256.(to_hex (digest_string text))

(* This ID belongs to the action, not to an incarnation of the worker.
   The brief is checked independently on replay. *)
let request_id action_id = "palette-" ^ digest action_id

let output_name = "palette"

let exact ~id ~system ~brief ~variation : Yojson.Safe.t =
  let text = Yojson.Safe.to_string (`Assoc ["brief", `String brief; "variation", `Int variation]) in
  `Assoc [ "kind", `String "exact_output"; "output", `String output_name;
           "request_id", `String id; "unconfigured", `String "refuse";
           "system", `String system;
           "messages", `List [`Assoc ["role", `String "user"; "text", `String text]] ]

type rejection =
  | Invalid_palette
  | Duplicate_id
  | Duplicate_palette
  | Host_refused
  | Invalid_result

let reason = function
  | Invalid_palette -> "invalid_palette"
  | Duplicate_id -> "duplicate_id"
  | Duplicate_palette -> "duplicate_palette"
  | Host_refused -> "host_refused"
  | Invalid_result -> "invalid_result"

let of_reason name =
  let all = [Invalid_palette; Duplicate_id; Duplicate_palette; Host_refused; Invalid_result] in
  List.find_opt (fun rejection -> String.equal name (reason rejection)) all
  |> Option.to_result ~none:"unknown stored palette rejection"

(* The host names what answered: the slot of a model, or a patch's walk. *)
let answerer =
  let open Shape in
  let patch_walk = closed (let+ _ = need "patch_id" text and+ _ = need "walk_id" text in ()) in
  that (function
      | Some _, None | None, Some () -> Ok ()
      | Some _, Some () | None, None -> Error "an answer names a slot or a patch walk")
    (let+ slot = may "slot" text and+ patch_walk = may "patch_walk" patch_walk in
     slot, patch_walk)

let answered =
  let open Shape in
  let usage =
    closed (let+ _ = need "input_tokens" count and+ _ = need "output_tokens" count in ()) in
  closed (
    let+ () = need "status" (one_of ["answered", ()])
    and+ () = answerer
    and+ output = need "output" anything
    and+ _ = may "usage" usage in output)

let answer bases result =
  match Json_decode_fields.member "status" result with
  | `String "answered" ->
      let* output = Shape.read answered "Exact result" result
        |> Result.map_error (Fun.const Invalid_result) in
      Theme_palette.of_json bases output |> Result.map_error (Fun.const Invalid_palette)
  | `String "invalid_output" -> Error Invalid_palette
  | `String ("input_refused" | "not_allowed" | "outcome_unknown" | "output_limit_reached"
            | "request_id_reused" | "result_exceeds_frame") -> Error Host_refused
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error Invalid_result
