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
  | Panel of string * model
  | First_judge of string * model
  | Final_judge of model * int
  | Output

type t = {
  preset : FC.slug;
  role : role;
}

let panel = "fusion_panel"
let first = "fusion_judge"
let final = "fusion_final"
let input = "fusion_input"
let output = "fusion_output"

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

type kind = In | Answer | Judge | Decide | Out

let read kind entries =
  let required key =
    let* found = optional entries key text in
    Option.to_result ~none:("missing " ^ key) found
  in
  let fields extra =
    let keys = "id" :: "kind" :: "preset" :: extra in
    match List.find_opt (fun (k, _) -> not (List.mem k keys)) entries with
    | None -> Ok ()
    | Some (key, _) -> Error ("unexpected seat field " ^ key)
  in
  let model extra =
    let* () = fields ("order" :: "instructions" :: "web_tools" ::
                      "max_output_tokens" :: "timeout_s" :: extra) in
    let* order = optional entries "order" text in
    let* instructions = required "instructions" in
    let* web_tools = optional entries "web_tools" boolean in
    let* max_output_tokens = optional entries "max_output_tokens" positive in
    let+ timeout_s = optional entries "timeout_s" seconds in
    { order; instructions;
      web_tools = Option.value ~default:false web_tools; max_output_tokens; timeout_s }
  in
  let* id = required "id" in
  let* _ = required "kind" in
  let* raw = required "preset" in
  let* preset = FC.validate_slug raw in
  let+ role =
    match kind with
    | In -> let+ () = fields [] in Input
    | Out -> let+ () = fields [] in Output
    | Decide ->
      let* seat = model ["min_answered"] in
      let+ minimum = optional entries "min_answered" positive in
      Final_judge (seat, Option.value ~default:Fusion_policy.default_min_answered minimum)
    | Answer | Judge ->
      let* name = required "seat" in
      let+ seat = model ["seat"] in
      if kind = Answer then Panel (name, seat) else First_judge (name, seat)
  in
  id, { preset; role }

let parse ~kind entries =
  List.assoc_opt kind [input, In; output, Out; panel, Answer; first, Judge; final, Decide]
  |> Option.map (fun role -> read role entries)

let write buf { preset; role } =
  let line key value = Printf.bprintf buf "%s = %s\n" key value in
  let string key value = line key (Otoml_strings.quote value) in
  let int key n = line key (string_of_int n) in
  let header kind =
    string "kind" kind;
    string "preset" (FC.slug_to_string preset)
  in
  let model seat =
    Option.iter (string "order") seat.order;
    string "instructions" seat.instructions;
    if seat.web_tools then line "web_tools" "true";
    Option.iter (int "max_output_tokens") seat.max_output_tokens;
    Option.iter (fun s -> line "timeout_s" (Printf.sprintf "%.16e" s)) seat.timeout_s
  in
  match role with
  | Input -> header input
  | Output -> header output
  | Panel (name, seat) -> header panel; string "seat" name; model seat
  | First_judge (name, seat) -> header first; string "seat" name; model seat
  | Final_judge (seat, minimum) ->
      header final;
      model seat;
      int "min_answered" minimum
