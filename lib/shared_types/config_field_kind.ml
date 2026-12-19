type t =
  | Boolean
  | Integer of {
      min_inclusive : int option;
      max_inclusive : int option;
      unit : Number_unit.t option;
    }
  | Float of {
      min_inclusive : float option;
      min_exclusive : float option;
      max_inclusive : float option;
      max_exclusive : float option;
      unit : Number_unit.t option;
    }
  | Line
  | Text
  | Enum of { first : string; rest : string list }
  | Runtime_target of { first : string; rest : string list }
  | String_list
  | Structured
  | Secret

let enum_of_choices = function
  | first :: rest -> Some (Enum { first; rest })
  | [] -> None

let runtime_target_of_choices = function
  | first :: rest -> Some (Runtime_target { first; rest })
  | [] -> None

let enum_of_choices_or_invalid surface choices =
  match enum_of_choices choices with
  | Some kind -> kind
  | None ->
    invalid_arg
      (Printf.sprintf
         "Config_field_kind.enum_of_choices_or_invalid: empty choices for %s"
         surface)

let int_bound = function
  | Some i -> `Int i
  | None -> `Null

let float_bound = function
  | Some f -> `Float f
  | None -> `Null

let unit_member = function
  | Some unit -> [ ("unit", `String (Number_unit.to_wire unit)) ]
  | None -> []

let wire_members = function
  | Boolean -> [ ("type", `String "boolean") ]
  | Integer { min_inclusive; max_inclusive; unit } ->
      [
        ("type", `String "integer");
        ( "range",
          `Assoc
            [
              ("kind", `String "integer");
              ("min_inclusive", int_bound min_inclusive);
              ("max_inclusive", int_bound max_inclusive);
            ] );
      ]
      @ unit_member unit
  | Float { min_inclusive; min_exclusive; max_inclusive; max_exclusive; unit } ->
      [
        ("type", `String "float");
        ( "range",
          `Assoc
            [
              ("kind", `String "float");
              ("min_inclusive", float_bound min_inclusive);
              ("min_exclusive", float_bound min_exclusive);
              ("max_inclusive", float_bound max_inclusive);
              ("max_exclusive", float_bound max_exclusive);
            ] );
      ]
      @ unit_member unit
  | Line -> [ ("type", `String "string") ]
  | Text -> [ ("type", `String "text") ]
  | Enum { first; rest } ->
      [
        ("type", `String "enum");
        ("enum_values", `List (List.map (fun s -> `String s) (first :: rest)));
      ]
  | Runtime_target { first; rest } ->
      [
        ("type", `String "runtime_target");
        ("enum_values", `List (List.map (fun s -> `String s) (first :: rest)));
      ]
  | String_list -> [ ("type", `String "string_list") ]
  | Structured -> [ ("type", `String "structured") ]
  | Secret -> [ ("type", `String "secret") ]
