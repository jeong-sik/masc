(* The part of an ATD file that atd-native-gen writes as Swift and Kotlin.

   [of_module] refuses every ATD shape and annotation the emitters do not
   write (RFC-native-keeper-chat-clients D2). An emitter only ever meets the
   shapes below, so it never has to guess what JSON a shape means. *)

module A = Atd.Ast

type scalar =
  | String
  | Int
  | Float
  | Bool
  | Json  (** an abstract type the OCaml side reads as Yojson.Safe.t *)

type ty =
  | Scalar of scalar
  | Ref of string  (** a record or sum defined in the same file *)
  | List of ty

type field =
  { name : string
  ; json_name : string
  ; ty : ty
  ; optional : bool  (** [?x : t option]: absent on the wire when None *)
  }

(* Open: the native type gets an unrecognized case for names this client
   does not know (<native open>). *)
type openness =
  | Closed
  | Open

type enum_case =
  { case_name : string
  ; case_json : string
  }

type tagged_case =
  { tag_name : string
  ; tag_json : string
  ; payload : string  (** the record this kind carries *)
  }

type def =
  | Record of { name : string; fields : field list }
  | Enum of { name : string; cases : enum_case list; openness : openness }
  | Tagged of { name : string; cases : tagged_case list; openness : openness }
      (** one flat object whose "type" names the kind
          (Atdgen_runtime.Json_adapter.Type_field) *)

let type_field_adapter = "Atdgen_runtime.Json_adapter.Type_field"
let type_field_wire_name = Atdgen_runtime.Json_adapter.Type_field.Default_param.type_field_name

let ( let* ) = Result.bind

let fail ((start, _) : Atd.Loc.t) fmt =
  Printf.ksprintf
    (fun message ->
      Error (Printf.sprintf "%s:%d: %s" start.Lexing.pos_fname start.pos_lnum message))
    fmt

let rec all = function
  | [] -> Ok []
  | Ok x :: rest ->
    let* rest = all rest in
    Ok (x :: rest)
  | (Error _ as error) :: _ -> error

(* Every annotation field must be in [allowed]. Doc comments never change
   the JSON, so they pass everywhere. *)
let check_annot loc ~allowed (annot : A.annot) =
  let refused =
    List.concat_map
      (fun (section, (_, fields)) ->
        if String.equal section "doc"
        then []
        else
          List.filter_map
            (fun (field, _) ->
              if List.mem (section, field) allowed then None else Some (section, field))
            fields)
      annot
  in
  match refused with
  | [] -> Ok ()
  | (section, field) :: _ -> fail loc "atd-native-gen does not write <%s %s>" section field

let string_field ~section ~field annot =
  Atd.Annot.get_opt_field ~parse:Option.some ~sections:[ section ] ~field annot

(* Wire names go into Swift and Kotlin string literals as they are, so they
   must need no escape there. [.] is allowed for the [masc.] prefix of
   CUSTOM names (RFC-agui-1-0-conformance D2); it needs no escape in either
   language and never reaches an identifier, which comes from the ATD name. *)
let plain_name name =
  name <> ""
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '.' -> true
         | _ -> false)
       name

let json_name loc name annot =
  let json = Option.value (string_field ~section:"json" ~field:"name" annot) ~default:name in
  if plain_name json then Ok json else fail loc "wire name %S must be ASCII letters, digits, _ and ." json

let openness annot =
  if Atd.Annot.get_flag ~sections:[ "native" ] ~field:"open" annot then Open else Closed

let local_name loc (A.TN path) =
  match path with
  | [ name ] -> Ok name
  | _ -> fail loc "imported type %s is not written" (String.concat "." path)

let rec ty ~json_aliases (expr : A.type_expr) =
  match expr with
  | Name (loc, (_, type_name, args), annot) ->
    let* () = check_annot loc ~allowed:[] annot in
    let* name = local_name loc type_name in
    (match name, args with
     | _, _ :: _ -> fail loc "type parameters are not written: %s" name
     | "string", [] -> Ok (Scalar String)
     | "int", [] -> Ok (Scalar Int)
     | "float", [] -> Ok (Scalar Float)
     | "bool", [] -> Ok (Scalar Bool)
     | ("unit" | "abstract"), [] -> fail loc "%s is not written; name an abstract json type" name
     | _, [] -> if List.mem name json_aliases then Ok (Scalar Json) else Ok (Ref name))
  | List (loc, item, annot) ->
    let* () = check_annot loc ~allowed:[] annot in
    let* item = ty ~json_aliases item in
    Ok (List item)
  | Option (loc, _, _) -> fail loc "option is written only as an optional field (?x : t option)"
  | Sum (loc, _, _) | Record (loc, _, _) -> fail loc "inline sums and records are not written; name them"
  | Tuple (loc, _, _) -> fail loc "tuples are not written"
  | Nullable (loc, _, _) -> fail loc "nullable is not written"
  | Shared (loc, _, _) | Wrap (loc, _, _) -> fail loc "shared and wrap are not written"
  | Tvar (loc, name) -> fail loc "type variable '%s is not written" name

let field ~json_aliases (field : A.field) =
  match field with
  | Inherit (loc, _) -> fail loc "inherit must be expanded before Native_ir reads a definition"
  | Field (loc, (name, kind, annot), expr) ->
    let* () = check_annot loc ~allowed:[ "json", "name" ] annot in
    let* json_name = json_name loc name annot in
    (match kind with
     | Required ->
       let* ty = ty ~json_aliases expr in
       Ok { name; json_name; ty; optional = false }
     | Optional ->
       (match expr with
        | Option (option_loc, inner, option_annot) ->
          let* () = check_annot option_loc ~allowed:[] option_annot in
          let* ty = ty ~json_aliases inner in
          Ok { name; json_name; ty; optional = true }
        | Name _ | Sum _ | Record _ | Tuple _ | List _ | Nullable _ | Shared _ | Wrap _ | Tvar _ ->
          fail loc "optional field %s must have type t option" name)
     | With_default -> fail loc "default field ~%s is not written" name)

let variant (variant : A.variant) =
  match variant with
  | Inherit (loc, _) -> fail loc "inherit must be expanded before Native_ir reads a definition"
  | Variant (loc, (name, annot), payload) ->
    let* () = check_annot loc ~allowed:[ "json", "name" ] annot in
    let* json = json_name loc name annot in
    Ok (loc, name, json, payload)

let enum_case (loc, name, json, payload) =
  match payload with
  | None -> Ok { case_name = name; case_json = json }
  | Some _ ->
    fail loc "%s has a payload; a sum with payloads needs <json adapter.ocaml=%S>" name
      type_field_adapter

let tagged_case (loc, name, json, payload) =
  let refuse () = fail loc "%s must carry a named record under %s" name type_field_adapter in
  match payload with
  | None -> refuse ()
  | Some (A.Name (_, (_, type_name, args), annot)) ->
    (match args, annot with
     | [], [] ->
       let* record = local_name loc type_name in
       Ok { tag_name = name; tag_json = json; payload = record }
     | _ :: _, _ | [], _ :: _ -> refuse ())
  | Some (Sum _ | Record _ | Tuple _ | List _ | Option _ | Nullable _ | Shared _ | Wrap _ | Tvar _) ->
    refuse ()

let sum ~name loc variants annot =
  let* () =
    check_annot loc
      ~allowed:[ "ocaml", "repr"; "json", "adapter.ocaml"; "native", "open" ]
      annot
  in
  let* variants = all (List.map variant variants) in
  let openness = openness annot in
  match string_field ~section:"json" ~field:"adapter.ocaml" annot with
  | None ->
    let* cases = all (List.map enum_case variants) in
    Ok (Enum { name; cases; openness })
  | Some adapter when String.equal adapter type_field_adapter ->
    let* cases = all (List.map tagged_case variants) in
    Ok (Tagged { name; cases; openness })
  | Some adapter -> fail loc "adapter %s is not written; only %s" adapter type_field_adapter

(* [type json <ocaml module="Yojson.Safe" t="t"> = abstract]: any JSON value. *)
let is_json_alias (def : A.type_def) =
  match def.value with
  | Name (_, (_, TN path, args), _) ->
    path = [ "abstract" ] && args = []
    && string_field ~section:"ocaml" ~field:"module" def.annot = Some "Yojson.Safe"
    && string_field ~section:"ocaml" ~field:"t" def.annot = Some "t"
  | Sum _ | Record _ | Tuple _ | List _ | Option _ | Nullable _ | Shared _ | Wrap _ | Tvar _ ->
    false

let def ~json_aliases (def : A.type_def) =
  let* name = local_name def.loc def.name in
  let* () = if def.param = [] then Ok () else fail def.loc "parametric type %s is not written" name in
  let* () = check_annot def.loc ~allowed:[] def.annot in
  match def.value with
  | Record (loc, fields, annot) ->
    let* () = check_annot loc ~allowed:[] annot in
    let* fields = all (List.map (field ~json_aliases) fields) in
    Ok (Record { name; fields })
  | Sum (loc, variants, annot) -> sum ~name loc variants annot
  | Name _ | Tuple _ | List _ | Option _ | Nullable _ | Shared _ | Wrap _ | Tvar _ ->
    fail def.loc "%s must be a record or a sum" name

let records defs =
  List.filter_map
    (function
      | Record { name; fields } -> Some (name, fields)
      | Enum _ | Tagged _ -> None)
    defs

(* A tagged sum is read from a whole JSON value ("type" first), so the
   emitters write it as a top-level type only. A field that holds one is
   refused rather than written as something that does not decode. *)
let check_fields defs =
  let tagged =
    List.filter_map
      (function
        | Tagged { name; _ } -> Some name
        | Record _ | Enum _ -> None)
      defs
  in
  let rec holds = function
    | Scalar _ -> None
    | Ref name -> if List.mem name tagged then Some name else None
    | List item -> holds item
  in
  all
    (List.concat_map
       (function
         | Record { name; fields } ->
           List.map
             (fun (field : field) ->
               match holds field.ty with
               | None -> Ok ()
               | Some sum ->
                 Error
                   (Printf.sprintf "%s.%s holds %s, a tagged sum; only a top-level value is written"
                      name field.name sum))
             fields
         | Enum _ | Tagged _ -> [])
       defs)

let check_payloads defs =
  let records = records defs in
  all
    (List.concat_map
       (function
         | Tagged { name; cases; _ } ->
           List.map
             (fun case ->
               match List.assoc_opt case.payload records with
               | None ->
                 Error
                   (Printf.sprintf "%s.%s carries %s, which is not a record" name case.tag_name
                      case.payload)
               | Some fields ->
                 (match List.find_opt (fun field -> String.equal field.json_name type_field_wire_name) fields with
                  | None -> Ok ()
                  | Some field ->
                    Error
                      (Printf.sprintf "%s.%s carries %s.%s, which uses the reserved wire tag %S"
                         name case.tag_name case.payload field.name type_field_wire_name)))
             cases
         | Record _ | Enum _ -> [])
       defs)

(* Words swiftc 6.4.2 refuses both as a property name and as an enum case
   name (swiftc -typecheck, one file per word, 2026-11-28). Contextual
   keywords such as open, await and some compile and are not here. *)
let swift_keywords =
  [ "associatedtype"; "class"; "deinit"; "enum"; "extension"; "fileprivate"; "func"; "import"
  ; "init"; "inout"; "internal"; "let"; "operator"; "private"; "precedencegroup"; "protocol"
  ; "public"; "rethrows"; "static"; "struct"; "subscript"; "typealias"; "var"; "break"; "case"
  ; "catch"; "continue"; "default"; "defer"; "do"; "else"; "fallthrough"; "for"; "guard"; "if"
  ; "in"; "repeat"; "return"; "throw"; "switch"; "where"; "while"; "as"; "false"; "is"; "nil"
  ; "self"; "super"; "throws"; "true"; "try"
  ]

(* Words kotlinc 2.4.21 refuses as a property name (one data class per
   word, 2026-11-28): the hard keywords. Soft and modifier keywords such as
   value, data and open compile and are not here. Kotlin case and type
   names are UpperCamelCase and never meet these words. *)
let kotlin_keywords =
  [ "as"; "break"; "class"; "continue"; "do"; "else"; "false"; "for"; "fun"; "if"; "in"
  ; "interface"; "is"; "null"; "object"; "package"; "return"; "super"; "this"; "throw"; "true"
  ; "try"; "typealias"; "typeof"; "val"; "var"; "when"; "while"
  ]

(* Type names the generated Swift already uses, plus Self and Any, which
   swiftc refuses as type names. A definition with one of these names would
   shadow or break the generated code. *)
let swift_taken_types =
  [ "String"; "Int"; "Double"; "Bool"; "JSONValue"; "Decodable"; "Equatable"; "Sendable"
  ; "Decoder"; "CodingKey"; "CodingKeys"; "DecodingError"; "TagKey"; "Self"; "Any"
  ]

(* Type names the generated Kotlin already uses. *)
let kotlin_taken_types =
  [ "String"; "Long"; "Double"; "Boolean"; "List"; "Json"; "JsonElement"; "JsonObject"
  ; "JsonPrimitive"; "JsonDecoder"; "Serializable"; "SerialName"; "KSerializer"
  ; "DeserializationStrategy"; "SerializationException"; "SerialDescriptor"; "PrimitiveKind"
  ; "PrimitiveSerialDescriptor"; "Decoder"; "Encoder"; "WireJson"
  ]

let def_name = function
  | Record { name; _ } | Enum { name; _ } | Tagged { name; _ } -> name

(* Top-level names the Kotlin emitter adds for a definition. *)
let kotlin_helpers = function
  | Enum { name; openness = Open; _ } -> [ Naming.upper_camel name ^ "Serializer" ]
  | Tagged { name; _ } -> [ Naming.upper_camel name ^ "Deserializer" ]
  | Enum { openness = Closed; _ } | Record _ -> []

(* [atd_names] become [native] names; two ATD names must not become one. *)
let distinct ~what pairs =
  let rec go seen = function
    | [] -> Ok ()
    | (atd, native) :: rest ->
      (match List.assoc_opt native seen with
       | Some other -> Error (Printf.sprintf "%s %s and %s both become %s" what other atd native)
       | None -> go ((native, atd) :: seen) rest)
  in
  go [] pairs

(* Fields are lowerCamelCase in both languages; cases only in Swift. *)
let not_keyword ~what ~kotlin (atd, native) =
  let language =
    if List.mem native swift_keywords
    then Some "Swift"
    else if kotlin && List.mem native kotlin_keywords
    then Some "Kotlin"
    else None
  in
  match language with
  | Some language -> Error (Printf.sprintf "%s %s becomes %s, a %s keyword" what atd native language)
  | None -> Ok ()

let not_taken (atd, native) =
  let language =
    if List.mem native swift_taken_types
    then Some "Swift"
    else if List.mem native kotlin_taken_types
    then Some "Kotlin"
    else None
  in
  match language with
  | Some language ->
    Error (Printf.sprintf "type %s becomes %s, which the generated %s already names" atd native language)
  | None -> Ok ()

let case_names ~owner ~openness names =
  let what = "case of " ^ owner in
  let pairs = List.map (fun name -> name, Naming.lower_camel name) names in
  let* () = distinct ~what pairs in
  let* _ = all (List.map (not_keyword ~what ~kotlin:false) pairs) in
  match openness, List.find_opt (fun (_, native) -> native = "unrecognized") pairs with
  | Open, Some (atd, _) ->
    Error (Printf.sprintf "%s %s becomes unrecognized, the case <native open> adds" what atd)
  | Open, None | Closed, _ -> Ok ()

let check_names defs =
  let types = List.map (fun def -> def_name def, Naming.upper_camel (def_name def)) defs in
  let helpers =
    List.concat_map
      (fun def -> List.map (fun helper -> def_name def ^ " (Kotlin helper)", helper) (kotlin_helpers def))
      defs
  in
  let* () = distinct ~what:"type" (types @ helpers) in
  let* _ = all (List.map not_taken types) in
  let* _ =
    all
      (List.map
         (function
           | Record { name; fields } ->
             let what = "field of " ^ name in
             let* () =
               distinct ~what:("wire " ^ what)
                 (List.map (fun (field : field) -> field.name, field.json_name) fields)
             in
             let pairs = List.map (fun (field : field) -> field.name, Naming.lower_camel field.name) fields in
             let* () = distinct ~what pairs in
             let* _ = all (List.map (not_keyword ~what ~kotlin:true) pairs) in
             Ok ()
           | Enum { name; cases; openness } ->
             let* () =
               distinct ~what:("wire case of " ^ name)
                 (List.map (fun case -> case.case_name, case.case_json) cases)
             in
             case_names ~owner:name ~openness (List.map (fun case -> case.case_name) cases)
           | Tagged { name; cases; openness } ->
             let* () =
               distinct ~what:("wire tag of " ^ name)
                 (List.map (fun case -> case.tag_name, case.tag_json) cases)
             in
             case_names ~owner:name ~openness (List.map (fun case -> case.tag_name) cases))
         defs)
  in
  Ok ()

(* Names that appear after [inherit] in some record or sum. *)
let inherited (type_defs : A.type_def list) =
  let target (expr : A.type_expr) =
    match expr with
    | Name (_, (_, TN path, _), _) ->
      (match path with
       | [ name ] -> [ name ]
       | [] | _ :: _ :: _ -> [])
    | Sum _ | Record _ | Tuple _ | List _ | Option _ | Nullable _ | Shared _ | Wrap _ | Tvar _ -> []
  in
  let of_field (field : A.field) =
    match field with
    | Inherit (_, expr) -> target expr
    | Field _ -> []
  in
  let of_variant (variant : A.variant) =
    match variant with
    | Inherit (_, expr) -> target expr
    | Variant _ -> []
  in
  List.concat_map
    (fun (def : A.type_def) ->
      match def.value with
      | Record (_, fields, _) -> List.concat_map of_field fields
      | Sum (_, variants, _) -> List.concat_map of_variant variants
      | Name _ | Tuple _ | List _ | Option _ | Nullable _ | Shared _ | Wrap _ | Tvar _ -> [])
    type_defs

(* Names a written definition refers to as a type. *)
let referenced defs =
  let rec refs = function
    | Scalar _ -> []
    | Ref name -> [ name ]
    | List item -> refs item
  in
  List.concat_map
    (function
      | Record { fields; _ } -> List.concat_map (fun (field : field) -> refs field.ty) fields
      | Enum _ -> []
      | Tagged { cases; _ } -> List.map (fun case -> case.payload) cases)
    defs

(* [atd] is the file as loaded, before inherit is expanded. A definition
   that other definitions only inherit, and that no field or kind refers
   to, is not written: the wire never carries it alone (frame_base). *)
let of_module (atd : A.module_) =
  let* () =
    match atd.imports with
    | [] -> Ok ()
    | import :: _ -> fail import.loc "imports are not written"
  in
  let inherited = inherited atd.type_defs in
  let type_defs =
    Atd.Inherit.expand_module_body ~inherit_fields:true ~inherit_variants:true atd.imports
      atd.type_defs
  in
  let json_defs, other_defs = List.partition is_json_alias type_defs in
  let* json_aliases =
    all (List.map (fun (d : A.type_def) -> local_name d.loc d.name) json_defs)
  in
  let* defs = all (List.map (def ~json_aliases) other_defs) in
  let* _ = check_payloads defs in
  let* _ = check_fields defs in
  let referenced = referenced defs in
  let defs =
    List.filter
      (fun def ->
        let name = def_name def in
        (not (List.mem name inherited)) || List.mem name referenced)
      defs
  in
  let* () = check_names defs in
  Ok defs

let uses_json defs =
  let rec ty_uses = function
    | Scalar Json -> true
    | Scalar (String | Int | Float | Bool) | Ref _ -> false
    | List item -> ty_uses item
  in
  List.exists
    (function
      | Record { fields; _ } -> List.exists (fun field -> ty_uses field.ty) fields
      | Tagged { openness = Open; _ } -> true
      | Tagged { openness = Closed; _ } | Enum _ -> false)
    defs
