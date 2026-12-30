module FC = Patchbay_first_class
open Result.Syntax

type model = {
  order : string option;
  instructions : string;
  web_tools : bool;
  max_output_tokens : int option;
  timeout_s : float option;
}

type role =
  | Input
  | Model of model
  | Collect of int
  | Compare of model
  | Output

type t = {
  preset : FC.slug;
  role : role;
}

let input = "panel_input"
let call = "model"
let collect = "collect"
let comparison = "compare"
let output = "panel_output"

let optional entries key read =
  match List.filter (fun (name, _) -> String.equal name key) entries with
  | [] -> Ok None
  | [ (_, value) ] ->
      read value
      |> Result.map Option.some
      |> Result.map_error (fun why -> key ^ " " ^ why)
  | _ :: _ :: _ -> Error ("duplicate " ^ key)

let scalar get accepts why value =
  match get value with
  | v -> if accepts v then Ok v else Error why
  | exception Otoml.Type_error _ -> Error why

let text =
  scalar (Otoml.get_string ~strict:true) (fun s -> String.trim s <> "")
    "must be a non-blank string"

(* The editor reads both counts through GraphQL Int. *)
let positive =
  scalar (Otoml.get_integer ~strict:true)
    (fun n -> n > 0 && n <= Int32.to_int Int32.max_int)
    "must be a positive GraphQL Int"

(* The strict reader accepts both TOML integers and floats. *)
let seconds =
  scalar (Otoml.get_float ~strict:true)
    (fun s -> Float.is_finite s && s > 0.) "must be finite and positive"

let boolean = scalar (Otoml.get_boolean ~strict:true) (Fun.const true) "must be a boolean"

type kind = In | Call | Gather | Comparison | Out

let read kind entries =
  let required key read =
    let* found = optional entries key read in
    Option.to_result ~none:("missing " ^ key) found
  in
  let fields extra =
    let keys = "id" :: "kind" :: "preset" :: extra in
    match List.find_opt (fun (k, _) -> not (List.mem k keys)) entries with
    | None -> Ok ()
    | Some (key, _) -> Error ("unexpected utility field " ^ key)
  in
  let model () =
    let* () = fields ["order"; "instructions"; "web_tools"; "max_output_tokens"; "timeout_s"] in
    let* order = optional entries "order" text in
    let* instructions = required "instructions" text in
    let* web_tools = optional entries "web_tools" boolean in
    let* max_output_tokens = optional entries "max_output_tokens" positive in
    let+ timeout_s = optional entries "timeout_s" seconds in
    { order; instructions;
      web_tools = Option.value ~default:false web_tools; max_output_tokens; timeout_s }
  in
  let* id = required "id" text in
  let* _ = required "kind" text in
  let* raw = required "preset" text in
  let* preset = FC.validate_slug raw in
  let+ role =
    match kind with
    | In -> let+ () = fields [] in Input
    | Out -> let+ () = fields [] in Output
    | Call -> let+ settings = model () in Model settings
    | Comparison -> let+ settings = model () in Compare settings
    | Gather ->
        let* () = fields ["min_answered"] in
        let+ minimum = required "min_answered" positive in
        Collect minimum
  in
  id, { preset; role }

let parse ~kind entries =
  List.assoc_opt kind [input, In; call, Call; collect, Gather; comparison, Comparison; output, Out]
  |> Option.map (fun role -> read role entries)

let write buf { preset; role } =
  let line key value = Printf.bprintf buf "%s = %s\n" key value in
  let string key value = line key (Otoml_strings.quote value) in
  let int key n = line key (string_of_int n) in
  let header kind =
    string "kind" kind;
    string "preset" (FC.slug_to_string preset)
  in
  let model settings =
    Option.iter (string "order") settings.order;
    string "instructions" settings.instructions;
    if settings.web_tools then line "web_tools" "true";
    Option.iter (int "max_output_tokens") settings.max_output_tokens;
    Option.iter (fun s -> line "timeout_s" (Printf.sprintf "%.16e" s)) settings.timeout_s
  in
  match role with
  | Input -> header input
  | Output -> header output
  | Model settings -> header call; model settings
  | Compare settings -> header comparison; model settings
  | Collect minimum -> header collect; int "min_answered" minimum
