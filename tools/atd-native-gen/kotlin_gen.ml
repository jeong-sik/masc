(* Writes Native_ir as Kotlin types for kotlinx.serialization JSON.

   - Record: a @Serializable data class; each property carries its wire
     name in @SerialName. Optional fields are nullable with default null,
     so an absent key reads as null and a default value is omitted.
     ATD nullable fields have no default and write an explicit null.
   - Closed enum: an enum class with @SerialName entries. An unknown name
     fails to decode.
   - Open enum: a sealed interface with one data object per name plus
     Unrecognized(wireName); <Name>Serializer reads and writes the name.
   - Tagged sum: a sealed interface with one wrapper per kind.
     <Name>Serializer reads and writes a flat object with a "type" tag.
     When open, an unknown kind round-trips as Unrecognized(name, raw).

   Payloads are decoded with WireJson, which ignores unknown keys: every
   payload carries "type", and a newer server may add fields. *)

open Native_ir

let scalar = function
  | String -> "String"
  | Int -> "Long"
  | Float -> "Double"
  | Bool -> "Boolean"
  | Json -> "@Serializable(with = WireJsonElementSerializer::class) JsonElement"

let rec ty = function
  | Scalar s -> scalar s
  | Ref name -> Naming.upper_camel name
  | List item -> "List<" ^ ty item ^ ">"
  | Nullable item -> ty item ^ "?"

(* A package is dot-separated lowercase names that are not Kotlin
   keywords. *)
let valid_package package =
  let segment name =
    name <> ""
    && (match name.[0] with
        | 'a' .. 'z' -> true
        | _ -> false)
    && String.for_all
         (function
           | 'a' .. 'z' | '0' .. '9' | '_' -> true
           | _ -> false)
         name
    && not (List.mem name kotlin_keywords)
  in
  List.for_all segment (String.split_on_char '.' package)

let kotlinx name = "kotlinx.serialization." ^ name

let rec contains_json = function
  | Scalar Json -> true
  | Scalar (String | Int | Float | Bool) | Ref _ -> false
  | List item | Nullable item -> contains_json item

let record_uses_json = function
  | Record { fields; _ } -> List.exists (fun field -> contains_json field.ty) fields
  | Enum _ | Tagged _ -> false

let is_open_tagged = function
  | Tagged { openness = Open; _ } -> true
  | Record _ | Enum _ | Tagged { openness = Closed; _ } -> false

let imports ~json_fields ~raw_numbers defs =
  let of_def = function
    | Record { fields = []; _ } -> [ "Serializable" ]
    | Record _ -> [ "Serializable"; "SerialName" ]
    | Enum { openness = Closed; _ } -> [ "Serializable"; "SerialName" ]
    | Enum { openness = Open; _ } ->
      [ "Serializable"; "KSerializer"; "descriptors.PrimitiveKind"
      ; "descriptors.PrimitiveSerialDescriptor"; "descriptors.SerialDescriptor"
      ; "encoding.Decoder"; "encoding.Encoder" ]
    | Tagged _ ->
      [ "Serializable"; "KSerializer"; "SerializationException"; "descriptors.SerialDescriptor"
      ; "descriptors.buildClassSerialDescriptor"; "encoding.Decoder"; "encoding.Encoder"; "json.Json"
      ; "json.JsonDecoder"; "json.JsonEncoder"; "json.JsonObject"; "json.JsonPrimitive"; "json.jsonObject" ]
  in
  let names = List.concat_map of_def defs in
  let names =
    if json_fields then
      [ "KSerializer"; "descriptors.SerialDescriptor"; "encoding.Decoder"; "encoding.Encoder" ] @ names
    else names
  in
  let names =
    if raw_numbers then
      [ "ExperimentalSerializationApi"; "json.JsonArray"; "json.JsonElement"; "json.JsonObject"
      ; "json.JsonPrimitive"; "json.JsonUnquotedLiteral" ] @ names
    else names
  in
  List.sort_uniq compare (List.map kotlinx names)

let record buffer ~name ~fields =
  let p fmt = Printf.bprintf buffer fmt in
  match fields with
  | [] -> p "@Serializable\ndata object %s\n" (Naming.upper_camel name)
  | _ :: _ ->
    p "@Serializable\ndata class %s(\n" (Naming.upper_camel name);
    List.iter
      (fun field ->
        p "    @SerialName(%s) val %s: %s%s,\n" (Naming.quoted field.json_name)
          (Naming.lower_camel field.name) (ty field.ty)
          (if field.optional then "? = null" else ""))
      fields;
    p ")\n"

let enum buffer ~package ~name ~cases ~openness =
  let p fmt = Printf.bprintf buffer fmt in
  let kotlin_name = Naming.upper_camel name in
  match openness with
  | Closed ->
    p "@Serializable\nenum class %s {\n" kotlin_name;
    List.iter
      (fun case -> p "    @SerialName(%s) %s,\n" (Naming.quoted case.case_json) (Naming.upper_camel case.case_name))
      cases;
    p "}\n"
  | Open ->
    p "@Serializable(with = %sSerializer::class)\nsealed interface %s {\n" kotlin_name kotlin_name;
    p "    val wireName: String\n";
    List.iter
      (fun case ->
        p "\n    data object %s : %s {\n" (Naming.upper_camel case.case_name) kotlin_name;
        p "        override val wireName: String = %s\n" (Naming.quoted case.case_json);
        p "    }\n")
      cases;
    p "\n    /** A name this client does not know yet. Decoding never puts a known\n";
    p "        name here. */\n";
    p "    data class Unrecognized(override val wireName: String) : %s\n" kotlin_name;
    p "}\n\n";
    p "object %sSerializer : KSerializer<%s> {\n" kotlin_name kotlin_name;
    p "    override val descriptor: SerialDescriptor =\n";
    p "        PrimitiveSerialDescriptor(\"%s.%s\", PrimitiveKind.STRING)\n\n" package kotlin_name;
    p "    override fun deserialize(decoder: Decoder): %s =\n" kotlin_name;
    p "        when (val name = decoder.decodeString()) {\n";
    List.iter
      (fun case ->
        p "            %s -> %s.%s\n" (Naming.quoted case.case_json) kotlin_name
          (Naming.upper_camel case.case_name))
      cases;
    p "            else -> %s.Unrecognized(name)\n" kotlin_name;
    p "        }\n\n";
    p "    override fun serialize(encoder: Encoder, value: %s) {\n" kotlin_name;
    p "        encoder.encodeString(value.wireName)\n";
    p "    }\n";
    p "}\n"

let tagged buffer ~package ~name ~cases ~openness =
  let p fmt = Printf.bprintf buffer fmt in
  let kotlin_name = Naming.upper_camel name in
  p "@Serializable(with = %sSerializer::class)\n" kotlin_name;
  p "sealed interface %s {\n" kotlin_name;
  List.iter
    (fun case ->
      p "    data class %s(val value: %s.%s) : %s\n" (Naming.upper_camel case.tag_name) package
        (Naming.upper_camel case.payload) kotlin_name)
    cases;
  (match openness with
   | Open ->
     p "\n    /** A kind this client does not know yet. Encoding writes its original frame. */\n";
     p "    data class Unrecognized(val name: String, val raw: JsonElement) : %s\n" kotlin_name
   | Closed -> ());
  p "}\n\n";
  p "object %sSerializer : KSerializer<%s> {\n" kotlin_name kotlin_name;
  p "    override val descriptor: SerialDescriptor = buildClassSerialDescriptor(\"%s.%s\")\n\n"
    package kotlin_name;
  p "    override fun deserialize(decoder: Decoder): %s {\n" kotlin_name;
  p "        val input = decoder as? JsonDecoder\n";
  p "            ?: throw SerializationException(\"%s decodes from JSON only\")\n" kotlin_name;
  p "        val element = input.decodeJsonElement()\n";
  p "        val tag = ((element as? JsonObject)?.get(%s) as? JsonPrimitive)\n"
    (Naming.quoted type_field_wire_name);
  p "            ?.takeIf { it.isString }?.content\n";
  p "            ?: throw SerializationException(\"%s needs a string \\\"%s\\\"\")\n" kotlin_name type_field_wire_name;
  p "        return when (tag) {\n";
  List.iter
    (fun case ->
      p "            %s -> %s.%s(WireJson.decodeFromJsonElement(%s.serializer(), element))\n"
        (Naming.quoted case.tag_json) kotlin_name (Naming.upper_camel case.tag_name)
        (Naming.upper_camel case.payload))
    cases;
  (match openness with
   | Open -> p "            else -> %s.Unrecognized(tag, element)\n" kotlin_name
   | Closed -> p "            else -> throw SerializationException(\"unknown type $tag\")\n");
  p "        }\n";
  p "    }\n\n";
  p "    override fun serialize(encoder: Encoder, value: %s) {\n" kotlin_name;
  p "        val output = encoder as? JsonEncoder\n";
  p "            ?: throw SerializationException(\"%s encodes to JSON only\")\n" kotlin_name;
  p "        val element = when (value) {\n";
  List.iter
    (fun case ->
      p "            is %s.%s -> taggedPayload(\n" kotlin_name (Naming.upper_camel case.tag_name);
      p "                %s, WireJson.encodeToJsonElement(%s.serializer(), value.value).jsonObject,\n"
        (Naming.quoted case.tag_json) (Naming.upper_camel case.payload);
      p "            )\n")
    cases;
  (match openness with
   | Open -> p "            is %s.Unrecognized -> value.raw.withRawNumberTokens()\n" kotlin_name
   | Closed -> ());
  p "        }\n";
  p "        output.encodeJsonElement(element)\n";
  p "    }\n";
  p "}\n"

let raw_json_helpers buffer ~json_fields =
  let p fmt = Printf.bprintf buffer fmt in
  p "\n// kotlinx.serialization normally converts unquoted numbers through Long or Double.\n";
  p "// Use raw literals for JSON number tokens so opaque values keep their precision.\n";
  p "private val jsonNumber = Regex(\"\"\"-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?\"\"\")\n\n";
  p "@OptIn(ExperimentalSerializationApi::class)\n";
  p "private fun JsonElement.withRawNumberTokens(): JsonElement = when (this) {\n";
  p "    is JsonArray -> JsonArray(map { it.withRawNumberTokens() })\n";
  p "    is JsonObject -> JsonObject(mapValues { (_, value) -> value.withRawNumberTokens() })\n";
  p "    is JsonPrimitive -> if (!isString && jsonNumber.matches(content)) JsonUnquotedLiteral(content) else this\n";
  p "}\n";
  if json_fields then (
    p "\nprivate object WireJsonElementSerializer : KSerializer<JsonElement> {\n";
    p "    private val delegate = JsonElement.serializer()\n";
    p "    override val descriptor: SerialDescriptor = delegate.descriptor\n\n";
    p "    override fun deserialize(decoder: Decoder): JsonElement = delegate.deserialize(decoder)\n\n";
    p "    override fun serialize(encoder: Encoder, value: JsonElement) {\n";
    p "        delegate.serialize(encoder, value.withRawNumberTokens())\n";
    p "    }\n";
    p "}\n")

let emit ~source ~package defs =
  let buffer = Buffer.create 16384 in
  let p fmt = Printf.bprintf buffer fmt in
  let json_fields = List.exists record_uses_json defs in
  let raw_numbers = json_fields || List.exists is_open_tagged defs in
  p "// Generated by tools/atd-native-gen from %s. Do not edit.\n" source;
  p "// To regenerate: dune build @check, then dune promote.\n\n";
  p "package %s\n\n" package;
  List.iter (fun import -> p "import %s\n" import) (imports ~json_fields ~raw_numbers defs);
  if List.exists (function Tagged _ -> true | Record _ | Enum _ -> false) defs
  then (
    p "\n/** The Json for wire values. Unknown keys are ignored: every tagged\n";
    p "    payload carries %s, and a newer server may add fields. */\n"
      (Naming.quoted type_field_wire_name);
    p "val WireJson: Json = Json { ignoreUnknownKeys = true }\n\n";
    p "private fun taggedPayload(name: String, fields: JsonObject): JsonObject =\n";
    p "    JsonObject(mapOf(%s to JsonPrimitive(name)) + fields)\n" (Naming.quoted type_field_wire_name));
  if raw_numbers then raw_json_helpers buffer ~json_fields;
  List.iter
    (fun def ->
      Buffer.add_char buffer '\n';
      match def with
      | Record { name; fields } -> record buffer ~name ~fields
      | Enum { name; cases; openness } -> enum buffer ~package ~name ~cases ~openness
      | Tagged { name; cases; openness } -> tagged buffer ~package ~name ~cases ~openness)
    defs;
  Buffer.contents buffer
