module FC = Patchbay_first_class

type t = {
  name : FC.slug;
  runner : string option;
  harness_sha256 : Agent_core_sha256.t option;
  timeout_sec : int option;
  argv : string list;
  steps : string list;
}

let ( let* ) = Result.bind

(* The name is kept exactly: runtime.toml is the one that says which names
   exist, and it is read when the check runs. *)
let validate_runner ~table = function
  | None -> Ok None
  | Some runner when String.equal (String.trim runner) "" ->
      Error (Printf.sprintf "%s.runner must name an SSH endpoint, not a blank string" table)
  | Some _ as runner -> Ok runner

let harness_of_text ~table = function
  | None -> Ok None
  | Some text ->
      Agent_core_sha256.of_hex text
      |> Result.map Option.some
      |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
             Printf.sprintf
               "%s.harness_sha256 %S is not a SHA-256 (64 lowercase hex characters)"
               table text)

(* GraphQL [Int] is a signed 32-bit integer, and the dashboard reads the
   definition back through it: a larger limit would not survive the trip. *)
let max_timeout_sec = Int32.to_int Int32.max_int

let validate_timeout ~table = function
  | None -> Ok None
  | Some seconds when seconds < 1 ->
      Error (Printf.sprintf "%s.timeout_sec must be at least 1 second, got %d" table seconds)
  | Some seconds when seconds > max_timeout_sec ->
      Error
        (Printf.sprintf "%s.timeout_sec must be at most %d seconds, got %d" table
           max_timeout_sec seconds)
  | Some _ as timeout -> Ok timeout

let validate_argv ~table = function
  | [] -> Error (Printf.sprintf "%s.argv must not be empty" table)
  | program :: _ when String.equal (String.trim program) "" ->
      Error (Printf.sprintf "%s.argv must start with a program, not a blank word" table)
  | _ :: _ as argv -> Ok argv

(* Steps are trimmed like the file's other lists of names, so a step the
   command reports matches the one the file wrote however it was spaced. *)
let validate_steps ~table raw_steps =
  let field = table ^ ".steps" in
  let rec loop seen = function
    | [] -> (
        match List.rev seen with
        | [] -> Error (Printf.sprintf "%s must name at least one step" field)
        | steps -> Ok steps)
    | raw :: rest ->
        let step = String.trim raw in
        if String.equal step "" then
          Error (Printf.sprintf "%s entries must be non-blank strings" field)
        else if List.exists (String.equal step) seen then
          Error (Printf.sprintf "%s names step '%s' twice" field step)
        else loop (step :: seen) rest
  in
  loop [] raw_steps

let make ~name ~runner ~harness_sha256 ~timeout_sec ~argv ~steps =
  let table = Printf.sprintf "[check.%s]" name in
  let* name =
    FC.validate_slug name
    |> Result.map_error (fun reason -> Printf.sprintf "%s: %s" table reason)
  in
  let* runner = validate_runner ~table runner in
  let* harness_sha256 = harness_of_text ~table harness_sha256 in
  let* timeout_sec = validate_timeout ~table timeout_sec in
  let* argv = validate_argv ~table argv in
  let* steps = validate_steps ~table steps in
  Ok { name; runner; harness_sha256; timeout_sec; argv; steps }

let validate_list checks =
  let rec loop seen = function
    | [] -> Ok checks
    | check :: rest ->
        let name = FC.slug_to_string check.name in
        if List.exists (String.equal name) seen then
          Error (Printf.sprintf "[check.%s] is defined twice" name)
        else loop (name :: seen) rest
  in
  loop [] checks
