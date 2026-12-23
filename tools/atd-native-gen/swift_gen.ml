(* The Swift types read and write the ATD schema, including the lossless
   JSON values carried by CUSTOM and future frames. *)

open Native_ir
open Result.Syntax

let scalar = function
  | String -> "String"
  | Int -> "Int"
  | Float -> "Double"
  | Bool -> "Bool"
  | Json -> "JSONValue"

let rec ty = function
  | Scalar s -> scalar s
  | Ref name -> Naming.upper_camel name
  | List item -> "[" ^ ty item ^ "]"
  | Nullable item -> ty item ^ "?"

let conformances = "Equatable, Sendable, WireValue, WireWritable"

let field_type field = ty field.ty ^ if field.optional then "?" else ""

let memberwise_init buffer fields =
  let p fmt = Printf.bprintf buffer fmt in
  match fields with
  | [] -> p "\n    public init() {}\n"
  | _ :: _ ->
    p "\n    public init(\n";
    List.iteri
      (fun i field ->
        let name = Naming.lower_camel field.name in
        if i > 0 then p ",\n";
        (* Reserve the wire: argument label for the JSON decoder. *)
        p "        %s%s: %s%s" (if String.equal name "wire" then "_ " else "") name
          (field_type field) (if field.optional then " = nil" else ""))
      fields;
    p "\n    ) {\n";
    List.iter
      (fun field ->
        let name = Naming.lower_camel field.name in
        p "        self.%s = %s\n" name name)
      fields;
    p "    }\n"

let start_writer buffer =
  let p fmt = Printf.bprintf buffer fmt in
  p "\n    public func encode() throws(WireEncodingError) -> Data {\n";
  p "        try WireWriter.encode(self)\n";
  p "    }\n";
  p "\n    func writeWire(to writer: WireWriter) throws(WireEncodingError) -> WireWriter.Node {\n"

let record buffer ~name ~fields =
  let p fmt = Printf.bprintf buffer fmt in
  p "public struct %s: %s {\n" (Naming.upper_camel name) conformances;
  List.iter
    (fun field ->
      p "    public let %s: %s\n" (Naming.lower_camel field.name) (field_type field))
    fields;
  memberwise_init buffer fields;
  p "\n    public init(wire: JSONValue) throws(WireDecodingError) {\n";
  p "        try wire.requireObject()\n";
  List.iter
    (fun field ->
      p "        self.%s = try wire.%s(%s)\n" (Naming.lower_camel field.name)
        (if field.optional then "optional" else "required")
        (Naming.quoted field.json_name))
    fields;
  p "    }\n";
  start_writer buffer;
  (match fields with
   | [] -> p "        try writer.object([])\n"
   | _ :: _ ->
     p "        try writer.object([\n";
     List.iter
       (fun field ->
         let value = "self." ^ Naming.lower_camel field.name in
         (* A required nullable field still supplies a WireWritable when nil. *)
         let present = if field.optional then value else ".some(" ^ value ^ ")" in
         p "            (%s, %s),\n" (Naming.quoted field.json_name) present)
       fields;
     p "        ])\n");
  p "    }\n";
  p "}\n"

let enum buffer ~name ~cases ~openness =
  let p fmt = Printf.bprintf buffer fmt in
  let swift_name = Naming.upper_camel name in
  (match openness with
   | Closed ->
     p "public enum %s: String, %s {\n" swift_name conformances;
     List.iter
       (fun case ->
         p "    case %s = %s\n" (Naming.lower_camel case.case_name) (Naming.quoted case.case_json))
       cases;
     p "\n    public init(wire: JSONValue) throws(WireDecodingError) {\n";
     p "        let name = try String(wire: wire)\n";
     p "        guard let value = Self(rawValue: name), value.rawValue.utf8.elementsEqual(name.utf8) else {\n";
     p "            throw .unknownName(name)\n";
     p "        }\n";
     p "        self = value\n"
   | Open ->
     p "public enum %s: %s {\n" swift_name conformances;
     List.iter (fun case -> p "    case %s\n" (Naming.lower_camel case.case_name)) cases;
     p "    case unrecognized(String)\n";
     p "\n    public init(wire: JSONValue) throws(WireDecodingError) {\n";
     p "        let name = try String(wire: wire)\n";
     p "        switch name {\n";
     List.iter
       (fun case ->
         p "        case _ where name.utf8.elementsEqual(%s.utf8): self = .%s\n" (Naming.quoted case.case_json)
           (Naming.lower_camel case.case_name))
       cases;
     p "        default: self = .unrecognized(name)\n";
     p "        }\n");
  p "    }\n";
  start_writer buffer;
  (match openness with
   | Closed -> p "        try writer.string(rawValue)\n"
   | Open ->
     p "        switch self {\n";
     List.iter
       (fun case ->
         p "        case .%s: try writer.string(%s)\n" (Naming.lower_camel case.case_name)
           (Naming.quoted case.case_json))
       cases;
     p "        case .unrecognized(let name): try writer.string(name)\n";
     p "        }\n");
  p "    }\n";
  p "}\n"

let tagged buffer ~name ~cases ~openness ~indirect =
  let p fmt = Printf.bprintf buffer fmt in
  p "public %senum %s: %s {\n" (if indirect then "indirect " else "") (Naming.upper_camel name)
    conformances;
  List.iter
    (fun case ->
      p "    case %s(%s)\n" (Naming.lower_camel case.tag_name) (Naming.upper_camel case.payload))
    cases;
  (match openness with
   | Open ->
     p "    /// A kind this client does not know yet. Encoding writes its original frame.\n";
     p "    case unrecognized(name: String, raw: JSONValue)\n"
   | Closed -> ());
  p "\n    public init(wire: JSONValue) throws(WireDecodingError) {\n";
  p "        let tag: String = try wire.required(%s)\n" (Naming.quoted type_field_wire_name);
  p "        switch tag {\n";
  List.iter
    (fun case ->
      p "        case _ where tag.utf8.elementsEqual(%s.utf8): self = .%s(try %s(wire: wire))\n" (Naming.quoted case.tag_json)
        (Naming.lower_camel case.tag_name) (Naming.upper_camel case.payload))
    cases;
  (match openness with
   | Open -> p "        default: self = .unrecognized(name: tag, raw: wire)\n"
   | Closed -> p "        default: throw .unknownName(tag)\n");
  p "        }\n";
  p "    }\n";
  start_writer buffer;
  p "        switch self {\n";
  List.iter
    (fun case ->
      p "        case .%s(let payload):\n" (Naming.lower_camel case.tag_name);
      p "            try writer.tagged(%s, key: %s, payload: payload.writeWire(to: writer))\n"
        (Naming.quoted case.tag_json) (Naming.quoted type_field_wire_name))
    cases;
  (match openness with
   | Open -> p "        case .unrecognized(_, let raw): try writer.raw(raw)\n"
   | Closed -> ());
  p "        }\n";
  p "    }\n";
  p "}\n"

(* Swift stores structs and optionals inline. Arrays have separate storage,
   and a tagged sum referenced from a field is emitted as an indirect enum. *)
let check_record_layout defs =
  let records = Native_ir.records defs in
  let rec inline_field = function
    | Ref name when List.mem_assoc name records -> Some name
    | Nullable item -> inline_field item
    | Scalar _ | Ref _ | List _ -> None
  in
  let checked = Hashtbl.create (List.length records) in
  let rec visit path name =
    if Hashtbl.mem checked name then Ok ()
    else if List.mem name path then
      Error
        (Printf.sprintf
           "Swift record storage is recursive (%s). A list or tagged sum can break the cycle."
           (String.concat " -> " (List.rev (name :: path))))
    else
      let fields = List.assoc name records in
      let children = List.filter_map (fun field -> inline_field field.ty) fields in
      let* () = visit_all (name :: path) children in
      Hashtbl.add checked name ();
      Ok ()
  and visit_all path = function
    | [] -> Ok ()
    | name :: rest ->
      let* () = visit path name in
      visit_all path rest
  in
  visit_all [] (List.map fst records)

let emit ~source defs =
  let* () = check_record_layout defs in
  let buffer = Buffer.create 16384 in
  (* A tagged sum used in a field can appear again in one of its payloads.
     Indirect storage lets Swift represent that recursive value layout. *)
  let referenced = Native_ir.referenced defs in
  Printf.bprintf buffer
    "// Generated by tools/atd-native-gen from %s. Do not edit.\n\
     // To regenerate: dune build @check, then dune promote.\n\n\
     import Foundation\n"
    source;
  List.iter
    (fun def ->
      Buffer.add_char buffer '\n';
      match def with
      | Record { name; fields } -> record buffer ~name ~fields
      | Enum { name; cases; openness } -> enum buffer ~name ~cases ~openness
      | Tagged { name; cases; openness } ->
        tagged buffer ~name ~cases ~openness ~indirect:(List.mem name referenced))
    defs;
  Ok (Buffer.contents buffer)
