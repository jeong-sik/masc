(* Native_ir takes the Keeper chat wire as it is, and refuses every shape
   and annotation the emitters do not write (RFC-native-keeper-chat-clients
   D2) instead of writing something close to it. *)

open Atd_native

(* Loaded as atd-native-gen loads a file: inherit not yet expanded. *)
let load_string text = Atd.Util.load_string ~pos_fname:"case.atd" text
let wire () = Atd.Util.load_file "../../lib/keeper_chat_wire/keeper_chat_wire.atd"

let find_def name defs =
  List.find_opt
    (fun (def : Native_ir.def) ->
      match def with
      | Record { name = n; _ } | Enum { name = n; _ } | Tagged { name = n; _ } -> String.equal n name)
    defs

(* Cases per sum and fields per record in the ATD, inherit expanded. *)
let ast_sizes (atd : Atd.Ast.module_) =
  let type_defs = Atd.Inherit.expand_module_body atd.imports atd.type_defs in
  List.filter_map
    (fun (def : Atd.Ast.type_def) ->
      let (TN path) = def.name in
      let name = String.concat "." path in
      match def.value with
      | Sum (_, variants, _) -> Some (name, List.length variants)
      | Record (_, fields, _) -> Some (name, List.length fields)
      | Name _ | Tuple _ | List _ | Option _ | Nullable _ | Shared _ | Wrap _ | Tvar _ -> None)
    type_defs

let ir_size : Native_ir.def -> int = function
  | Record { fields; _ } -> List.length fields
  | Enum { cases; _ } -> List.length cases
  | Tagged { cases; _ } -> List.length cases

let test_wire_is_taken () =
  let atd = wire () in
  match Native_ir.of_module atd with
  | Error message -> Alcotest.fail message
  | Ok defs ->
    (* These bases are only inherited. Every emitted record and sum includes
       all of its fields or cases after inheritance is expanded. *)
    let inherited_only = [ "frame_base"; "tool_occurrence"; "attachment_fields" ] in
    List.iter
      (fun (name, size) ->
        match find_def name defs, List.mem name inherited_only with
        | Some def, false -> Alcotest.(check int) ("every case and field of " ^ name) size (ir_size def)
        | None, true -> ()
        | None, false -> Alcotest.failf "%s is missing" name
        | Some _, true -> Alcotest.failf "%s is only inherited but written" name)
      (ast_sizes atd);
    (match find_def "frame" defs with
     | Some (Tagged { openness = Open; _ }) -> ()
     | Some (Record _ | Enum _ | Tagged { openness = Closed; _ }) | None ->
       Alcotest.fail "frame is not an open tagged sum");
    (match find_def "custom_name" defs with
     | Some (Enum { openness = Open; _ }) -> ()
     | Some (Record _ | Tagged _ | Enum { openness = Closed; _ }) | None ->
       Alcotest.fail "custom_name is not an open enum");
    (match find_def "role" defs with
     | Some (Enum { openness = Closed; _ }) -> ()
     | Some (Record _ | Tagged _ | Enum { openness = Open; _ }) | None ->
       Alcotest.fail "role is not a closed enum")

let type_field = {|<json adapter.ocaml="Atdgen_runtime.Json_adapter.Type_field">|}

(* (case, ATD text, a phrase of the reason) *)
let refusals =
  [ "payload without the type-field adapter", "type r = { x : int }\ntype t = [ A of r ]", "needs <json adapter.ocaml"
  ; "another adapter", {|type r = { x : int }
type t = [ A of r ] <json adapter.ocaml="My.Adapter">|}, "adapter My.Adapter"
  ; "another language's annotation", {|type t = { x <python name="y"> : int }|}, "<python name>"
  ; "an unknown json annotation", {|type t = { x : int } <json keep_nulls>|}, "<json keep_nulls>"
  ; "nullable nested directly inside nullable", "type t = { x : int nullable nullable }", "single JSON null"
  ; "optional field with a nullable value", "type t = { ?x : int nullable option }", "keep_nulls"
  ; "a wire name that needs escaping", {|type t = { x <json name="x-y"> : int }|}, "wire name"
  ; "a payload that is not named", "type r = { x : int }\ntype t = [ A of r list ] " ^ type_field, "named record"
  ; "a payload that is not a record", "type e = [ A | B ]\ntype t = [ X of e ] " ^ type_field, "not a record"
  ; "a default field", "type t = { ~x : int }", "default field"
  ; "an abstract type that is not json", "type t = abstract", "record or a sum"
  ; "a parametric type", "type 'a t = { x : 'a }", "parametric"
  ; "a field that becomes a Swift keyword", "type t = { default : int }", "a Swift keyword"
  ; "a case that becomes a Swift keyword", "type t = [ Default | B ]", "a Swift keyword"
  ; "inherited fields with one wire key",
    {|type base = { x <json name="same"> : int }
type child = { inherit base; y <json name="same"> : int }|},
    "wire field of child"
  ; "enum cases with one wire value",
    {|type t = [ A <json name="same"> | B <json name="same"> ] <native open>|},
    "wire case of t"
  ; "tagged cases with one discriminator",
    {|type left = { x : int }
type right = { y : int }
type t = [ A <json name="same"> of left | B <json name="same"> of right ] |} ^ type_field,
    "wire tag of t"
  ; "inherited payload field using the discriminator",
    {|type base = { kind <json name="type"> : string }
type payload = { inherit base; value : int }
type t = [ Event of payload ] |} ^ type_field,
    "uses the reserved wire tag"
  ; "two fields that become one name", "type t = { run_id : int; run__id : int }", "both become runId"
  ; "a field named after the Swift writer", "type t = { encode : int }", "Swift encode()"
  ; "two types that become one name", "type a_b = { x : int }\ntype a__b = { x : int }", "both become AB"
  ; "a type the generated Swift names", "type double = { x : int }", "already names"
  ; "a type that shadows the Swift standard library", "type swift = { x : int }", "generated Swift"
  ; "an open case named unrecognized", "type t = [ A | Unrecognized ] <native open>", "<native open> adds"
  ; "a field that becomes a Kotlin keyword", "type t = { val : int }", "a Kotlin keyword"
  ; "a type the generated Kotlin names", "type wire_json = { x : int }", "generated Kotlin"
  ; "a type that becomes a Kotlin helper's name", "type x = [ A | B ] <native open>\ntype x_serializer = { y : int }", "both become XSerializer"
  ; "a type that becomes a Kotlin tagged serializer's name",
    "type x = [ A of r ] " ^ type_field ^ "\ntype r = { y : int }\ntype x_serializer = { y : int }",
    "both become XSerializer"
  ]

let names defs = List.map Native_ir.def_name defs

let test_inherit_only_is_not_written () =
  match Native_ir.of_module (load_string "type base = { x : int }\ntype t = { inherit base; y : int }") with
  | Error message -> Alcotest.fail message
  | Ok defs ->
    Alcotest.(check (list string)) "only t is written" [ "t" ] (names defs);
    (match find_def "t" defs with
     | Some def -> Alcotest.(check int) "t has the inherited field" 2 (ir_size def)
     | None -> Alcotest.fail "t is missing")

let test_inherited_and_referenced_is_written () =
  let text = "type base = { x : int }\ntype t = { inherit base; y : int }\ntype u = { b : base }" in
  match Native_ir.of_module (load_string text) with
  | Error message -> Alcotest.fail message
  | Ok defs -> Alcotest.(check (list string)) "base is written" [ "base"; "t"; "u" ] (names defs)

let test_nullable_and_optional_are_distinct () =
  let atd =
    load_string
      ({|type base = { value : string }
type payload = { inherit base }
type intent = [ Send of payload ] |} ^ type_field ^
       {|
type request = {
  target <json name="targetId"> : string nullable;
  ?hint : string option;
  intents : intent nullable list;
  body : base nullable;
}|})
  in
  match Native_ir.of_module atd with
  | Error message -> Alcotest.fail message
  | Ok defs ->
    let fields =
      match find_def "request" defs with
      | Some (Record { fields; _ }) ->
        List.map (fun (field : Native_ir.field) -> field.json_name, field.ty, field.optional) fields
      | Some (Enum _ | Tagged _) | None -> Alcotest.fail "request is not a record"
    in
    let expected : (string * Native_ir.ty * bool) list =
      [ "targetId", Nullable (Scalar String), false
      ; "hint", Scalar String, true
      ; "intents", List (Nullable (Ref "intent")), false
      ; "body", Nullable (Ref "base"), false
      ]
    in
    Alcotest.(check bool) "nullable values and optional fields keep their wire distinction" true
      (fields = expected);
    Alcotest.(check (list string)) "base is still referenced through nullable"
      [ "base"; "payload"; "intent"; "request" ] (names defs)

(* The [masc.] prefix of CUSTOM names: the dot stays in the wire name and
   the case keeps the ATD constructor's name. *)
let test_dotted_wire_name_is_taken () =
  match Native_ir.of_module (load_string {|type t = [ Keeper_x <json name="masc.KEEPER_X"> | B ]|}) with
  | Error message -> Alcotest.fail message
  | Ok defs ->
    (match find_def "t" defs with
     | Some (Enum { cases = { case_name; case_json } :: _; _ }) ->
       Alcotest.(check string) "wire name" "masc.KEEPER_X" case_json;
       Alcotest.(check string) "case name" "Keeper_x" case_name
     | Some (Enum { cases = []; _ } | Record _ | Tagged _) | None -> Alcotest.fail "t is not an enum with cases")

let test_kotlin_package () =
  List.iter
    (fun (package, valid) ->
      Alcotest.(check bool) package valid (Kotlin_gen.valid_package package))
    [ "masc.wire.generated", true; "Masc.wire", false; "masc.in.wire", false; "masc..wire", false
    ; "masc.wire-gen", false ]

let contains ~phrase text =
  let n = String.length phrase in
  let rec at i = i + n <= String.length text && (String.sub text i n = phrase || at (i + 1)) in
  at 0

let refusal_case (name, text, phrase) =
  Alcotest.test_case name `Quick (fun () ->
    match Native_ir.of_module (load_string text) with
    | Ok _ -> Alcotest.fail "taken; it must be refused"
    | Error message ->
      if not (contains ~phrase message)
      then Alcotest.failf "refused for another reason: %s" message)

let emit_swift text =
  match Native_ir.of_module (load_string text) with
  | Error message -> Alcotest.fail message
  | Ok defs -> Swift_gen.emit ~source:"case.atd" defs

let test_swift_inline_recursive_layout () =
  let check text cycle =
    match emit_swift text with
    | Ok _ -> Alcotest.fail "Swift generated a recursive stored value"
    | Error message ->
      if not (contains ~phrase:("Swift record storage is recursive (" ^ cycle ^ ")") message)
      then Alcotest.failf "refused for another reason: %s" message
  in
  check "type node = { next : node nullable }" "node -> node";
  check
    "type one = { next : two nullable }\ntype two = { ?prev : one option }"
    "one -> two -> one"

let test_swift_indirect_recursive_layout () =
  let atd =
    {|type node = { children : node list; parent : parent nullable }
type parent = [ Value of node ] |} ^ type_field
  in
  match emit_swift atd with
  | Error message -> Alcotest.fail message
  | Ok output ->
    Alcotest.(check bool) "tagged field breaks the cycle" true
      (contains ~phrase:"public indirect enum Parent" output)

(* Only <native open> types get a list, each in the ATD's order and with
   the wire names, dotted ones included. *)
let test_ocaml_open_names () =
  let text =
    {|type a = [ X <json name="x.X"> | Y ] <ocaml repr="classic"> <native open>
type b = [ Z ] <ocaml repr="classic">
type r = { f : int; a : a; b : b }
type t = [ K <json name="K"> of r ] <ocaml repr="classic"> |}
    ^ type_field ^ {| <native open>
|}
  in
  match Native_ir.of_module (load_string text) with
  | Error message -> Alcotest.fail message
  | Ok defs ->
    Alcotest.(check string) "lists"
      {|(* Generated by tools/atd-native-gen from case.atd. Do not edit. *)

(* The wire names of a this build knows. *)
let a = [
  "x.X";
  "Y";
]

(* The wire names of t this build knows. *)
let t = [
  "K";
]
|}
      (Ocaml_gen.emit ~source:"case.atd" defs)

let () =
  Alcotest.run "atd-native-gen"
    [ "wire", [ Alcotest.test_case "keeper_chat_wire.atd is taken" `Quick test_wire_is_taken ]
    ; "refused", List.map refusal_case refusals
    ; "names", [ Alcotest.test_case "a dotted wire name is taken" `Quick test_dotted_wire_name_is_taken ]
    ; "nullable", [ Alcotest.test_case "explicit null and omission are distinct" `Quick
                      test_nullable_and_optional_are_distinct ]
    ; "swift layout",
      [ Alcotest.test_case "inline record cycles are refused" `Quick test_swift_inline_recursive_layout
      ; Alcotest.test_case "indirect record cycles are written" `Quick test_swift_indirect_recursive_layout
      ]
    ; ( "inherit"
      , [ Alcotest.test_case "inherit-only is not written" `Quick test_inherit_only_is_not_written
        ; Alcotest.test_case "inherited and referenced is written" `Quick
            test_inherited_and_referenced_is_written
        ] )
    ; "kotlin", [ Alcotest.test_case "package names" `Quick test_kotlin_package ]
    ; "ocaml", [ Alcotest.test_case "open wire names" `Quick test_ocaml_open_names ]
    ]
