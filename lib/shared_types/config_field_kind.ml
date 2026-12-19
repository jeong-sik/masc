type bound =
  | Inclusive of float
  | Exclusive of float

type t =
  | Boolean
  | Integer of {
      min_inclusive : int option;
      max_inclusive : int option;
      unit : Number_unit.t option;
    }
  | Float of {
      lower : bound option;
      upper : bound option;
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

let inclusive = function
  | Some (Inclusive value) -> Some value
  | Some (Exclusive _) | None -> None

let exclusive = function
  | Some (Exclusive value) -> Some value
  | Some (Inclusive _) | None -> None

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
  | Float { lower; upper; unit } ->
      [
        ("type", `String "float");
        ( "range",
          `Assoc
            [
              ("kind", `String "float");
              ("min_inclusive", float_bound (inclusive lower));
              ("min_exclusive", float_bound (exclusive lower));
              ("max_inclusive", float_bound (inclusive upper));
              ("max_exclusive", float_bound (exclusive upper));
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
