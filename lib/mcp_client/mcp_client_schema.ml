open Result.Syntax

type header_kind = Header_string | Header_integer | Header_boolean

type header_binding = { header_name : string; kind : header_kind }

type location = Root | Property | Unreachable

type selectors =
  { header : header_binding option
  ; children : (string * selectors) list
  }

let empty = { header = None; children = [] }

type projection =
  | Ignore
  | Header of header_binding
  | Child of string * projection
  | Siblings of (string, int) Hashtbl.t * projection array

(* Index the known paths once per catalog. All mutable argument state
   belongs to an individual call. The common one-child case needs no table. *)
let rec compile selectors =
  match selectors.header, selectors.children with
  | Some binding, _ -> Header binding
  | None, [] -> Ignore
  | None, [key, child] -> Child (key, compile child)
  | None, children ->
    let indices = Hashtbl.create ~random:true (List.length children) in
    let children =
      Array.of_list children |> Array.mapi (fun i (key, child) ->
        Hashtbl.add indices key i;
        compile child)
    in
    Siblings (indices, children)

type t = { schema : Yojson.Safe.t; bindings : projection }

let valid_header_name name =
  let token_char = function
    | 'a'..'z' | 'A'..'Z' | '0'..'9'
    | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.'
    | '^' | '_' | '`' | '|' | '~' -> true
    | _ -> false
  in
  String.length name > 0 && String.for_all token_char name

(* Only a chain of [properties] reaches a header annotation. The other
   JSON Schema keywords below contain schemas too, but cannot create a
   statically addressable argument path. Literal data such as [default] or
   [examples] is not interpreted as a schema. *)
let header_bindings schema =
  let schema_fields =
    [ "items"; "contains"; "additionalProperties"; "unevaluatedProperties";
      "propertyNames"; "not"; "if"; "then"; "else"; "contentSchema";
      "unevaluatedItems"; "additionalItems" ]
  in
  let schema_arrays = [ "allOf"; "anyOf"; "oneOf"; "prefixItems" ] in
  let schema_maps = [ "$defs"; "definitions"; "patternProperties"; "dependentSchemas"; "dependencies" ] in
  let module Names = Set.Make(String) in
  let seen = ref Names.empty in
  let rec scan location bindings json =
    match json with
    | `Assoc fields ->
      let* bindings =
        match List.assoc_opt "x-mcp-header" fields with
        | None -> Ok bindings
        | Some (`String header_name) when location = Property && valid_header_name header_name ->
          let* kind =
            match List.assoc_opt "type" fields with
            | Some (`String "string") -> Ok Header_string
            | Some (`String "integer") -> Ok Header_integer
            | Some (`String "boolean") -> Ok Header_boolean
            | Some _ | None -> Error "a header parameter must have a primitive type"
          in
          let name = String.lowercase_ascii header_name in
          if Names.mem name !seen then Error "duplicate x-mcp-header name"
          else (
            seen := Names.add name !seen;
            Ok { bindings with header = Some { header_name; kind } })
        | Some _ -> Error "invalid or unreachable x-mcp-header annotation"
      in
      List.fold_left
        (fun accumulated (key, value) ->
          let* bindings = accumulated in
          if String.equal key "properties" then
            (match value with
             | `Assoc properties ->
               List.fold_left
                 (fun acc (property, child) ->
                   let* bindings = acc in
                   let next = match location with
                     | Root | Property -> Property
                     | Unreachable -> Unreachable
                   in
                   let* nested = scan next empty child in
                   if nested = empty then Ok bindings
                   else Ok { bindings with children = (property, nested) :: bindings.children })
                 (Ok bindings) properties
             | _ -> Ok bindings)
          else if List.mem key schema_fields then scan Unreachable bindings value
          else if List.mem key schema_arrays then
            (match value with
             | `List children ->
               List.fold_left (fun acc child -> let* bindings = acc in scan Unreachable bindings child)
                 (Ok bindings) children
             | _ -> Ok bindings)
          else if List.mem key schema_maps then
            (match value with
             | `Assoc children ->
               List.fold_left (fun acc (_, child) -> let* bindings = acc in scan Unreachable bindings child)
                 (Ok bindings) children
             | _ -> Ok bindings)
          else Ok bindings)
        (Ok bindings) fields
    | `List children ->
      List.fold_left
        (fun acc child -> let* bindings = acc in scan Unreachable bindings child)
        (Ok bindings) children
    | _ -> Ok bindings
  in
  scan Root empty schema

let safe_integer (value : Yojson.Safe.t) =
  let number = match value with
    | `Intlit text ->
      (match int_of_string_opt text with Some n -> `Int n | None -> value)
    | `Int _ | `Float _ | `Assoc _ | `List _ | `Bool _ | `String _ | `Null -> value
  in
  Result.to_option (Shared_types.Json_safe_integer.of_json number)

let add_header headers binding value =
  let converted =
    match binding.kind with
    | Header_string -> (match value with `String s -> Some s | _ -> None)
    | Header_boolean -> (match value with `Bool b -> Some (string_of_bool b) | _ -> None)
    | Header_integer -> Option.map string_of_int (safe_integer value)
  in
  match converted with
  | None -> Error ("invalid value for header parameter " ^ binding.header_name)
  | Some value ->
    Ok (("Mcp-Param-" ^ binding.header_name,
         Mcp_transport_protocol.encode_header_value value) :: headers)

(* Children are stored in reverse declaration order. Prepending the
   selected values restores wire order independently of argument order. *)
let rec project headers node value =
  match node, value with
  | Ignore, _ | _, `Null -> Ok headers
  | Header binding, _ -> add_header headers binding value
  | Child (key, child), `Assoc fields ->
    selected headers child (String_assoc.find key fields)
  | Siblings (indices, children), `Assoc fields ->
    let args = Array.make (Array.length children) String_assoc.Missing in
    List.iter (fun (key, arg) ->
      match Hashtbl.find_opt indices key with
      | None -> ()
      | Some i -> args.(i) <- String_assoc.observe args.(i) arg) fields;
    let rec next headers i =
      if i = Array.length args then Ok headers
      else
        let* headers = selected headers children.(i) args.(i) in
        next headers (i + 1)
    in
    next headers 0
  | (Child _ | Siblings _), _ -> Ok headers

and selected headers child = function
  | String_assoc.Missing -> Ok headers
  | Duplicate -> Error "ambiguous header parameter"
  | One value -> project headers child value

let headers { bindings; _ } arguments = project [] bindings arguments

(* Never collapse an ambiguous object into a table with one winning
   value. The temporary index is local to one object. *)
let index fields =
  let members = Hashtbl.create ~random:true (List.length fields) in
  let rec add = function
    | [] -> Some members
    | (key, value) :: rest ->
      if Hashtbl.mem members key then None
      else (Hashtbl.add members key value; add rest)
  in
  add fields

let rec unambiguous : Yojson.Safe.t -> bool = function
  | `Assoc [] -> true
  | `Assoc [_, value] -> unambiguous value
  | `Assoc fields ->
    Option.is_some (index fields) && List.for_all (fun (_, value) -> unambiguous value) fields
  | `List values -> List.for_all unambiguous values
  | `Float value -> Float.is_finite value
  | `String _ | `Int _ | `Intlit _ | `Null | `Bool _ -> true

let prepare ~modern schema =
  match schema with
  | `Assoc fields when unambiguous schema ->
    let legacy () = Some { schema; bindings = Ignore } in
    (match List.assoc_opt "type" fields with
     | Some (`String "object") ->
       if modern then
         Option.map (fun selectors -> { schema; bindings = compile selectors }) (Result.to_option (header_bindings schema))
       else legacy ()
     | None when not modern -> legacy ()
     | Some (`List (_ :: _ as types)) when not modern
          && List.for_all (function `String "object" -> true | _ -> false) types ->
       legacy ()
     | Some _ | None -> None)
  | _ -> None

(* The live schema is already unambiguous. Remove each visited key from
   the temporary offer index, so an absent or extra key cannot pass. *)
let rec same_json (live : Yojson.Safe.t) (offered : Yojson.Safe.t) =
  match live, offered with
  | `Assoc [], `Assoc fields -> fields = []
  | `Assoc [k, v], `Assoc [key, value] -> String.equal k key && same_json v value
  | `Assoc fields, `Assoc other ->
    (match index other with
     | None -> false
     | Some members ->
       List.for_all (fun (key, value) ->
         match Hashtbl.find_opt members key with
         | None -> false
         | Some peer ->
           Hashtbl.remove members key;
           same_json value peer) fields
       && Hashtbl.length members = 0)
  | `List xs, `List ys -> List.equal same_json xs ys
  | `Int integer, `Intlit literal | `Intlit literal, `Int integer ->
    Int64.of_string_opt literal = Some (Int64.of_int integer)
  | (`Int _ | `Intlit _), `Float _ | `Float _, (`Int _ | `Intlit _) ->
    (match safe_integer live, safe_integer offered with
     | Some left, Some right -> Int.equal left right
     | None, _ | Some _, None -> false)
  | (`Assoc _ | `List _), _ | _, (`Assoc _ | `List _) -> false
  | _ -> live = offered

let matches {schema; _} offered = schema == offered || same_json schema offered
