(* A number of an account, a model or a step is declared once in Runtime_number_key:
   the parsers read it by that name, and the settings screen shows the kind
   declared there. These tests hold the two sides to one declaration. *)

module Key = Runtime_number_key
module Kind = Shared_types.Config_field_kind

let table_name : Key.table -> string = function
  | Provider -> "[providers.p]"
  | Provider_usage_read -> "[providers.p.usage-read]"
  | Provider_shared_dispatch -> "[providers.p.shared-dispatch]"
  | Service_model -> "[runtime.services.p.models.m]"
  | Service_model_capabilities -> "[runtime.services.p.models.m.capabilities]"
  | Step -> "a step"
;;

let test_every_number_reads_back_by_its_name () =
  List.iter
    (fun number ->
       List.iter
         (fun table ->
            match Key.in_table table (Key.name number) with
            | Some found when Key.equal found number -> ()
            | Some _ | None ->
              Alcotest.failf "%s in %s does not read back" (Key.name number) (table_name table))
         (Key.tables number))
    Key.all
;;

(* A runtime.toml that parses, with [key = value] written into [table]. The
   account speaks Ollama, whose steps take repeat-penalty and
   repeat-last-n; a usage read needs an HTTP key provider, and a shared
   dispatcher needs an admission account. *)
let document number (table : Key.table) value =
  let key = Key.name number in
  let line = key ^ " = " ^ value in
  let at wanted = if Key.equal_table wanted table then [ line ] else [] in
  let provider =
    match table with
    | Provider_usage_read ->
      [ {|protocol = "openai-compatible-http"|}
      ; {|endpoint = "https://127.0.0.1/v1"|}
      ; "[providers.p.credentials]"
      ; {|type = "env"|}
      ; {|key = "MASC_NUMBER_KEY_TEST_KEY"|}
      ; "[providers.p.usage-read]"
      ; {|shape = "kimi-coding-usages"|}
      ; {|url = "https://127.0.0.1/coding/v1/usages"|}
      ; line
      ]
    | Provider_shared_dispatch ->
      [ {|protocol = "ollama-http"|}
      ; {|endpoint = "http://localhost:11434"|}
      ; {|admission-account = "team"|}
      ; "[providers.p.shared-dispatch]"
      ; {|origin = "https://coordinator.invalid"|}
      ; {|authority-id = "019b0000-0000-7000-8000-000000000001"|}
      ; {|service-token-file = "/private/worker/credential"|}
      ; {|state-dir = "/private/worker/state"|}
      ; line
      ]
    | Provider | Service_model | Service_model_capabilities | Step ->
      [ {|protocol = "ollama-http"|}; {|endpoint = "http://localhost:11434"|} ] @ at Provider
  in
  String.concat
    "\n"
    ([ "[providers.p]" ]
     (* A run limit orders the queue of an account that declares max-concurrent. *)
     @ (if Key.equal number Max_concurrent then [] else [ "max-concurrent = 1" ])
     @ provider
     @ [ "[runtime.services.p.models.m]"; "tools-support = true" ]
     @ (if Key.equal number Max_context && Key.equal_table table Service_model
        then []
        else [ "max-context = 8192" ])
     @ at Service_model
     @ [ "[runtime.services.p.models.m.capabilities]"
       ; "supports-top-k = true"
       ; "supports-min-p = true"
       ]
     @ at Service_model_capabilities
     @ [ "[runtime]"
       ; {|default = "main"|}
       ; "[runtime.orders.main]"
       ; Printf.sprintf
           "steps = [{ %s }]"
           (String.concat ", " ([ {|service = "p"|}; {|model = "m"|} ] @ at Step))
       ; ""
       ])
;;

(* Where the parser names a refused value. *)
let refusal_paths (table : Key.table) key =
  match table with
  | Provider -> [ "providers.p." ^ key ]
  | Provider_usage_read -> [ "providers.p.usage-read." ^ key ]
  (* The dispatcher names its key for a wrong literal and the whole table for
     a value its settings refuse. *)
  | Provider_shared_dispatch ->
    [ "providers.p.shared-dispatch." ^ key; "providers.p.shared-dispatch" ]
  | Service_model -> [ "runtime.services.p.models.m." ^ key ]
  | Service_model_capabilities -> [ "runtime.services.p.models.m.capabilities." ^ key ]
  | Step -> [ "runtime.orders.main.steps.1." ^ key ]
;;

let takes_effect number table value =
  let key = Key.name number in
  match Runtime_toml.parse_string (document number table value) with
  | Ok (config : Runtime_schema.config) ->
    (match table with
     (* max-output-tokens, the one number a capabilities table holds, is
        ignored with a warning when it is not positive. *)
     | Service_model_capabilities ->
       List.exists
         (fun (service : Runtime_schema.service) ->
            List.exists
              (fun (model : Runtime_schema.service_model) ->
                 Option.is_some
                   (Option.bind
                      model.spec.capabilities
                      (fun (capabilities : Runtime_schema.model_capabilities) ->
                         capabilities.max_output_tokens)))
              service.models)
         config.orders.services
     | Provider | Provider_usage_read | Provider_shared_dispatch | Service_model | Step -> true)
  | Error errors ->
    if
      List.exists
        (fun (error : Runtime_toml.parse_error) ->
           List.mem error.path (refusal_paths table key))
        errors
    then false
    else
      Alcotest.failf
        "%s = %s in %s fails somewhere else: %s"
        key
        value
        (table_name table)
        (String.concat
           "; "
           (List.map
              (fun (error : Runtime_toml.parse_error) -> error.path ^ ": " ^ error.message)
              errors))
;;

(* Each bound the kind declares, with a value on it and a value past it. A
   number with no lower bound is checked at one ordinary value, and one with
   no upper bound at a large one: a parser that holds the number tighter than
   its declaration fails here, where the settings screen would offer a value
   the runtime refuses. *)
let edges number =
  let float_literal = Printf.sprintf "%.1f" in
  let step = 0.5 in
  let large = 1_000_000 in
  match Key.kind number with
  | Kind.Integer { min_inclusive; max_inclusive; unit = _ } ->
    (match min_inclusive with
     | Some lowest -> [ string_of_int lowest, true; string_of_int (lowest - 1), false ]
     | None -> [ "1", true ])
    @ (match max_inclusive with
       | Some highest -> [ string_of_int highest, true; string_of_int (highest + 1), false ]
       | None -> [ string_of_int large, true ])
  | Kind.Float { lower; upper; unit = _ } ->
    (match lower with
     | Some (Kind.Inclusive lowest) ->
       [ float_literal lowest, true; float_literal (lowest -. step), false ]
     | Some (Kind.Exclusive above) ->
       [ float_literal above, false; float_literal (above +. step), true ]
     | None -> [ "1.0", true ])
    @ (match upper with
       | Some (Kind.Inclusive highest) ->
         [ float_literal highest, true; float_literal (highest +. step), false ]
       | Some (Kind.Exclusive below) ->
         [ float_literal below, false; float_literal (below -. step), true ]
       | None -> [ float_literal (float_of_int large), true ])
  | Kind.Boolean
  | Kind.Line
  | Kind.Text
  | Kind.Enum _
  | Kind.Runtime_target _
  | Kind.String_list
  | Kind.Structured
  | Kind.Secret ->
    Alcotest.failf "%s is declared as something other than a number" (Key.name number)
;;

let test_the_parser_holds_each_number_to_its_declared_bounds () =
  List.iter
    (fun number ->
       List.iter
         (fun table ->
            List.iter
              (fun (value, expected) ->
                 Alcotest.(check bool)
                   (Printf.sprintf "%s = %s in %s" (Key.name number) value (table_name table))
                   expected
                   (takes_effect number table value))
              (edges number))
         (Key.tables number))
    Key.all
;;

(* The whole value the literal check writes: the smallest one the lower bound
   lets in, or 1 when there is none. [None] when the upper bound shuts that
   value out, as (0, 1) does. *)
let lowest_whole number =
  match Key.kind number with
  | Kind.Integer { min_inclusive; max_inclusive; unit = _ } ->
    let lowest = Option.value min_inclusive ~default:1 in
    (match max_inclusive with
     | Some highest when lowest > highest -> None
     | Some _ | None -> Some lowest)
  | Kind.Float { lower; upper; unit = _ } ->
    let lowest =
      match lower with
      | Some (Kind.Inclusive bound) -> int_of_float (Float.ceil bound)
      | Some (Kind.Exclusive above) -> int_of_float (Float.floor above) + 1
      | None -> 1
    in
    let inside =
      match upper with
      | Some (Kind.Inclusive highest) -> float_of_int lowest <= highest
      | Some (Kind.Exclusive below) -> float_of_int lowest < below
      | None -> true
    in
    if inside then Some lowest else None
  | Kind.Boolean
  | Kind.Line
  | Kind.Text
  | Kind.Enum _
  | Kind.Runtime_target _
  | Kind.String_list
  | Kind.Structured
  | Kind.Secret ->
    Alcotest.failf "%s is declared as something other than a number" (Key.name number)
;;

(* The same value written as 8 and as 8.0: the parser takes the literal the
   declaration names and refuses the other, or reads both alike. The settings
   screen uses the declaration to tell a value the runtime refuses. A range
   with no whole value in it has no such pair to write. *)
let test_the_parser_takes_the_declared_literal () =
  List.iter
    (fun number ->
       (match Key.literal number, Key.kind number with
        | Key.Whole_literal, Kind.Integer _
        | (Key.Fractional_literal | Key.Either_literal), Kind.Float _ -> ()
        | (Key.Whole_literal | Key.Fractional_literal | Key.Either_literal), _ ->
          Alcotest.failf "%s: its literal and its kind disagree" (Key.name number));
       Option.iter
         (fun n ->
            let as_integer = string_of_int n in
            let as_float = Printf.sprintf "%d.0" n in
            List.iter
              (fun table ->
                 let label value =
                   Printf.sprintf "%s = %s in %s" (Key.name number) value (table_name table)
                 in
                 let integer = takes_effect number table as_integer in
                 let float = takes_effect number table as_float in
                 match Key.literal number with
                 | Key.Whole_literal ->
                   Alcotest.(check bool) (label as_integer) true integer;
                   Alcotest.(check bool) (label as_float) false float
                 | Key.Fractional_literal ->
                   Alcotest.(check bool) (label as_integer) false integer;
                   Alcotest.(check bool) (label as_float) true float
                 | Key.Either_literal ->
                   Alcotest.(check bool) (label as_integer) float integer)
              (Key.tables number))
         (lowest_whole number))
    Key.all
;;

(* A price feeds the cost of every turn, so one with no size is refused too.
   The declaration cannot say "finite"; the bound test never writes one.
   otoml reads TOML [nan] as a NaN, so the finite check sees it. *)
let test_a_price_is_a_finite_number () =
  List.iter
    (fun number ->
       List.iter
         (fun value ->
            Alcotest.(check bool)
              (Printf.sprintf "%s = %s" (Key.name number) value)
              false
              (takes_effect number Key.Service_model value))
         [ "inf"; "-inf"; "nan" ])
    [ Key.Price_input; Key.Price_output ]
;;

let () =
  Alcotest.run
    "runtime number keys"
    [ ( "declaration"
      , [ Alcotest.test_case
            "every number reads back by its name"
            `Quick
            test_every_number_reads_back_by_its_name
        ; Alcotest.test_case
            "the parser holds each number to its declared bounds"
            `Quick
            test_the_parser_holds_each_number_to_its_declared_bounds
        ; Alcotest.test_case
            "a price is a finite number"
            `Quick
            test_a_price_is_a_finite_number
        ; Alcotest.test_case
            "the parser takes the declared literal"
            `Quick
            test_the_parser_takes_the_declared_literal
        ] )
    ]
;;
