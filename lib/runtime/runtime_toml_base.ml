type parse_error =
  { path : string
  ; message : string
  }
[@@deriving show]

(* --- Error accumulation --- *)

let error path message = [ { path; message } ]

let text_of_errors errors =
  String.concat "; " (List.map (fun { path; message } -> path ^ ": " ^ message) errors)
;;

let unknown_table_keys ~(path : string) ~(expected : string list) (entries : (string * Otoml.t) list) =
  List.concat_map
    (fun (key, _) ->
       if List.mem key expected
       then []
       else
         error
           (path ^ "." ^ key)
           (Printf.sprintf
              "unknown [%s] key %S; expected %s"
              path
              key
              (String.concat ", " expected)))
    entries
;;

(** [typed_find kind path tbl key getter] wraps [Otoml.find_opt] so that a
    type mismatch produces a structured [parse_error] instead of raising
    [Otoml.Type_error] past the parser boundary. *)
let typed_find (kind : string) (path : string) (tbl : Otoml.t) (key : string) getter
  : ('a option, parse_error list) result
  =
  try Ok (Otoml.find_opt tbl getter [ key ]) with
  | Otoml.Type_error msg ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf "%s must be %s; got %s" key kind msg))
;;

(** [typed_find_or kind path tbl key getter ~default] is {!typed_find} for a
    key whose absence means [default]. *)
let typed_find_or
      (kind : string)
      (path : string)
      (tbl : Otoml.t)
      (key : string)
      getter
      ~default
  : ('a, parse_error list) result
  =
  Result.map (Option.value ~default) (typed_find kind path tbl key getter)
;;

let strict_float_find (path : string) (tbl : Otoml.t) (key : string)
  : (float option, parse_error list) result
  =
  match Otoml.find_opt tbl Fun.id [ key ] with
  | None -> Ok None
  | Some (Otoml.TomlFloat value) -> Ok (Some value)
  | Some (Otoml.TomlString _) | Some (Otoml.TomlInteger _) | Some (Otoml.TomlBoolean _)
  | Some (Otoml.TomlOffsetDateTime _) | Some (Otoml.TomlLocalDateTime _)
  | Some (Otoml.TomlLocalDate _) | Some (Otoml.TomlLocalTime _) | Some (Otoml.TomlArray _)
  | Some (Otoml.TomlTable _) | Some (Otoml.TomlInlineTable _) | Some (Otoml.TomlTableArray _) -> Error (error (path ^ "." ^ key) (key ^ " must be a float"))
;;

let positive_finite_float_opt_field
      ~(path : string)
      ~(key : string)
      (value_result : (float option, parse_error list) result)
  : (float option, parse_error list) result
  =
  match value_result with
  | Error _ as error -> error
  | Ok None -> Ok None
  | Ok (Some value) when value > 0.0 && Float.is_finite value -> Ok (Some value)
  | Ok (Some value) ->
    Error
      (error
         (path ^ "." ^ key)
         (Printf.sprintf
            "%s must be a positive finite float; got %g"
            key
            value))
;;

let required_non_empty_string
      ?(trim_result = false)
      (tbl : Otoml.t)
      ~(path : string)
      ~(key : string)
      ~(message : string)
  : (string, parse_error list) result
  =
  match typed_find "a string" path tbl key Otoml.get_string with
  | Error errors -> Error errors
  | Ok (Some value) when String.trim value <> "" ->
    Ok (if trim_result then String.trim value else value)
  | Ok (Some _ | None) -> Error (error (path ^ "." ^ key) message)
;;

(* Partition a list of per-entry parse results into a single
   collected result. Either every entry parsed (return [Ok all]),
   or at least one entry failed (return [Error] with every error
   concatenated). Removes the historical two-pass pattern where the
   success branch carried a dead [Error _ -> None] arm guarded by a
   prior [if errs <> []]: with this helper the dead arm cannot be
   written, so a future caller cannot accidentally re-introduce a
   silent drop. *)
let partition_results
  (results : ('a, parse_error list) result list)
  : ('a list, parse_error list) result
  =
  let oks, errs =
    List.partition_map
      (function
        | Ok x -> Either.Left x
        | Error e -> Either.Right e)
      results
  in
  if errs <> [] then Error (List.concat errs) else Ok oks
;;

let dotted parts = String.concat "." parts

let no_errors = function
  | [] -> Ok ()
  | errors -> Error errors
;;

let fields_or ~otherwise ~path = function
  | Otoml.TomlTable fields | Otoml.TomlInlineTable fields -> Ok fields
  | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
  | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
  | Otoml.TomlLocalTime _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ ->
    Error (error path otherwise)
;;

let table_fields ~path ~what = fields_or ~otherwise:(what ^ " must be a table") ~path

let only_keys ~path expected fields = no_errors (unknown_table_keys ~path ~expected fields)

let single_row ~path = function
  | [ row ] -> Ok row
  | [] | _ :: _ :: _ -> Error (error path "states one row")
;;

(* --- Protocol string -> Runtime_schema.api_format --- *)

type editor_transport = Runtime_protocol.editor_transport = Endpoint | Command

type editor_semantics = Runtime_protocol.editor_semantics = Http_provider | Official_client

type editor_credential_policy = Runtime_protocol.editor_credential_policy =
  | Credentials_optional
  | Credentials_forbidden

type editor_protocol = Runtime_protocol.editor_protocol =
  { protocol : string
  ; transport : editor_transport
  ; semantics : editor_semantics
  ; credential_policy : editor_credential_policy
  ; provider_fields : string list
  ; required_provider_fields : string list
  }

let editor_protocols = Runtime_protocol.editor_protocols

(* --- Transport extraction --- *)

let transport_of_provider ~(path : string) (tbl : Otoml.t) (id : string)
  : (Runtime_schema.transport, parse_error list) result
  =
  match
    ( typed_find "a string" path tbl "endpoint" Otoml.get_string
    , typed_find "a string" path tbl "command" Otoml.get_string )
  with
  | Error endpoint_errors, Error command_errors -> Error (endpoint_errors @ command_errors)
  | Error errors, Ok _ | Ok _, Error errors -> Error errors
  | Ok (Some url), Ok None -> Ok (Runtime_schema.Http url)
  | Ok None, Ok (Some cmd) -> Ok (Runtime_schema.Cli cmd)
  | Ok (Some _), Ok (Some _) ->
    Error
      (error
         path
         (Printf.sprintf "provider %s: cannot specify both 'endpoint' and 'command'" id))
  | Ok None, Ok None ->
    Error
      (error
         path
         (Printf.sprintf "provider %s: must specify either 'endpoint' or 'command'" id))
;;

module Ns = Runtime_toml_namespace

(* An account's id stays dot-free: a runtime id is the literal string
   "<account>.<model>", so a dot inside the account's half would make that
   compound ambiguous. *)
let valid_runtime_id_component value =
  let length = String.length value in
  length > 0
  &&
  let rec loop index =
    if index = length
    then true
    else (
      match value.[index] with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> loop (index + 1)
      | _ -> false)
  in
  loop 0
;;

let validate_runtime_id_component ~kind ~path value =
  if valid_runtime_id_component value
  then Ok ()
  else Error (error path (Printf.sprintf "%s id must match [A-Za-z0-9_-]+" kind))
;;

(* Everything at the top of the file has a reader, and {!Runtime_toml_namespace}
   lists them. A name that is not in the list would be read by nobody, so what
   it states would be lost without a word. *)
let unread_names toml =
  let holds_settings = function
    | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlTableArray _ -> true
    | Otoml.TomlString _ | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _ | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _ | Otoml.TomlArray _ -> false
  in
  let tables, keys =
    Otoml.get_table toml
    |> List.filter (fun (name, _) -> Option.is_none (Ns.of_key name))
    |> List.partition (fun (_, value) -> holds_settings value)
  in
  let refused message = function
    | [] -> []
    | unread -> error (String.concat ", " (List.map fst unread)) message
  in
  let decision_tables, others =
    List.partition (fun (name, _) -> String.equal name "typesafeai") tables
  in
  refused
    "Move [typesafeai] and its destinations to [system_one] before starting MASC. Keep all \
     switches and excluded_keepers together with the servers."
    decision_tables
  @ refused
    "MASC reads no such table, so remove it. If it holds an account or a model, write that where \
     MASC reads it: an account at [providers.<account>], a model that answers as a step of \
     [runtime.orders.<order>], and a model its service does not describe at \
     [runtime.services.<service>.models.<model>]"
    others
  @ refused "MASC reads no such key. A setting is written in a table" keys
;;
