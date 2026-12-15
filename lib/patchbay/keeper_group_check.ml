module FC = Patchbay_first_class

type t = {
  name : FC.slug;
  image : string;
  harness_sha256 : string option;
  argv : string list;
  steps : string list;
}

let ( let* ) = Result.bind

let validate_image ~table image =
  if Keeper_sandbox_image_version.valid_name image then Ok image
  else
    Error
      (Printf.sprintf
         "%s.image %S is not an image catalog name (lowercase letters and digits, \
          words joined by single '-', such as base or ocaml)"
         table image)

let validate_harness ~table = function
  | None -> Ok None
  | Some digest when String_util.is_lowercase_sha256_hex digest -> Ok (Some digest)
  | Some digest ->
      Error
        (Printf.sprintf
           "%s.harness_sha256 %S is not a SHA-256 (64 lowercase hex characters)"
           table digest)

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

let make ~name ~image ~harness_sha256 ~argv ~steps =
  let table = Printf.sprintf "[check.%s]" name in
  let* name =
    FC.validate_slug name
    |> Result.map_error (fun reason -> Printf.sprintf "%s: %s" table reason)
  in
  let* image = validate_image ~table image in
  let* harness_sha256 = validate_harness ~table harness_sha256 in
  let* argv = validate_argv ~table argv in
  let* steps = validate_steps ~table steps in
  Ok { name; image; harness_sha256; argv; steps }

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
