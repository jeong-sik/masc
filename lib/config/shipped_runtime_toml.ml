let file = "runtime.toml"

(* Parsed on first use, not at module load. The file is about 87 KB and took
   about 16 ms to parse with otoml on an M3 Max; every masc process would pay
   that at start for values only a boot reads. Two fibers that race here both
   parse it and keep the same document. *)
let parsed : (Otoml.t, string) result option Atomic.t = Atomic.make None

let document () =
  match Atomic.get parsed with
  | Some document -> document
  | None ->
    let document =
      match Embedded_config.read file with
      | None -> Error "the file is not embedded"
      | Some text -> Otoml.Parser.from_string_result text
    in
    Atomic.set parsed (Some document);
    document
;;

let find accessor key =
  let refuse detail =
    raise
      (Env_config_core.Config_error
         (Printf.sprintf
            "config/%s in this masc build cannot supply %s: %s"
            file
            key
            detail))
  in
  match document () with
  | Error detail -> refuse detail
  | Ok document ->
    (match Otoml.find_result document accessor (String.split_on_char '.' key) with
     | Ok value -> value
     | Error detail -> refuse detail)
;;

let string key = find Otoml.get_string key
let bool key = find Otoml.get_boolean key
let int key = find Otoml.get_integer key
let float key = find Otoml.get_float key
