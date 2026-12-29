(** Two invariants of the published operator surface.

    The descriptions and input schemas this suite also pinned were literals
    read off the same published values before the declarations moved into
    [config/tools/*.toml] -- one producer against a snapshot of itself, so the
    only thing it could report was that someone edited a sentence. Those cases
    are gone; every case that stays reads the published value. *)

open Alcotest

let has_schema name schemas =
  List.exists (fun (s : Masc_domain.tool_schema) -> String.equal s.name name) schemas
;;

(* The masc_config category enum is a literal in the TOML. This is what fails
   when a category is added to it or to Env_config_snapshot only. *)
let test_config_category_enum_matches_its_owner () =
  let published =
    let open Yojson.Safe.Util in
    match
      Tool_schemas_operator_surface.config.input_schema
      |> member "properties"
      |> member "category"
      |> member "enum"
    with
    | `List values -> List.map to_string values
    | other ->
      Alcotest.failf "masc_config category has no enum: %s" (Yojson.Safe.to_string other)
  in
  check
    (list string)
    "the published enum matches Env_config_snapshot.valid_config_category_strings"
    Env_config_snapshot.valid_config_category_strings
    published
;;

(* pause_status is Operator_only: reached through control_schema, never
   through the list a Keeper model reads. *)
let test_control_operations_stay_off_the_published_list () =
  List.iter
    (fun name ->
       check
         bool
         (name ^ " absent from the published misc schemas")
         false
         (has_schema name Tool_schemas_misc.schemas))
    [ "masc_pause_status" ]
;;

let () =
  run
    "operator_surface_toml_parity"
    [ ( "invariants_the_codegen_suite_carried"
      , [ test_case
            "the config category enum matches its owner"
            `Quick
            test_config_category_enum_matches_its_owner
        ; test_case
            "control operations stay off the published list"
            `Quick
            test_control_operations_stay_off_the_published_list
        ] )
    ]
;;
