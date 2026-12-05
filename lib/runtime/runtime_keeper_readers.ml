(* See the interface. *)

type operator_keepers =
  | Admins
  | Everyone
[@@deriving show, eq, enumerate]

let table = Runtime_toml_namespace.(key Keeper_readers)
let operator_keepers_key = "operator_keepers"
let operator_keepers_path = Runtime_toml_namespace.(path Keeper_readers) operator_keepers_key

let spelling = function
  | Admins -> "admins"
  | Everyone -> "everyone"
;;

let of_spelling value =
  List.find_opt
    (fun readers -> String.equal (spelling readers) value)
    all_of_operator_keepers
;;

let spellings =
  String.concat
    " or "
    (List.map (fun readers -> Printf.sprintf "%S" (spelling readers)) all_of_operator_keepers)
;;

let value_of = function
  | Otoml.TomlString value ->
    (match of_spelling value with
     | Some readers -> Ok readers
     | None -> Error (Printf.sprintf "%s is %S; it must be %s" operator_keepers_path value spellings))
  | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTable _ | Otoml.TomlInlineTable _
  | Otoml.TomlTableArray _ ->
    Error (Printf.sprintf "%s must be %s" operator_keepers_path spellings)
;;

(* [Ok None] when [toml] has no table. *)
let read toml =
  match Otoml.find_opt toml Fun.id [ table ] with
  | None -> Ok None
  | Some (Otoml.TomlTable entries | Otoml.TomlInlineTable entries) ->
    (match
       List.find_opt (fun (key, (_ : Otoml.t)) -> not (String.equal key operator_keepers_key)) entries
     with
     | Some (key, (_ : Otoml.t)) ->
       Error (Printf.sprintf "%s.%s is not a supported setting" table key)
     | None ->
       (match List.assoc_opt operator_keepers_key entries with
        | None -> Error (operator_keepers_path ^ " is missing")
        | Some value -> Result.map Option.some (value_of value)))
  | Some
      ( Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
      | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
      | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ) ->
    Error (table ^ " must be a TOML table")
;;

let read_binary_value () =
  let in_binary message = "the runtime.toml in the binary: " ^ message in
  match Embedded_config.read Config_dir_resolver.runtime_toml_filename with
  | None -> Error "the binary carries no runtime.toml"
  | Some text ->
    (match Otoml.Parser.from_string_result text with
     | Error message -> Error (in_binary message)
     | Ok toml ->
       (match read toml with
        | Ok (Some readers) -> Ok readers
        | Ok None -> Error (in_binary (operator_keepers_path ^ " is missing"))
        | Error message -> Error (in_binary message)))
;;

(* The runtime.toml the binary carries (lib/embedded_config) cannot change
   while the process runs. Its value is read the first time a file without
   the table needs it, then kept. Two fibers that race read the same text and
   keep the same value. *)
let binary_value_kept = Atomic.make None

let binary_value () =
  match Atomic.get binary_value_kept with
  | Some value -> value
  | None ->
    let value = read_binary_value () in
    Atomic.set binary_value_kept (Some value);
    value
;;

let parse toml =
  match read toml with
  | Ok (Some readers) -> Ok readers
  | Ok None -> binary_value ()
  | Error _ as error -> error
;;
