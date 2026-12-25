(** The masc_tasks status enum against [Masc_domain.valid_task_status_strings].

    The descriptions and input schemas this suite also pinned were literals
    read off the same published values before the declarations moved into
    [config/tools/*.toml] -- one producer against a snapshot of itself, so the
    only thing it could report was that someone edited a sentence. Those cases
    are gone; every case that stays reads the published value. *)

open Alcotest

let schema name =
  match
    List.find_opt
      (fun (s : Masc_domain.tool_schema) -> String.equal s.name name)
      Masc.Config.raw_all_tool_schemas
  with
  | Some s -> s
  | None -> failf "%s is absent from the canonical registry" name
;;

let member (json : Yojson.Safe.t) key =
  match json with
  | `Assoc fields -> List.assoc_opt key fields
  | _ -> None
;;

(* masc_tasks refuses a status outside [Masc_domain.valid_task_status_strings],
   so the schema the model is handed names the same list. A TOML literal cannot
   derive from the variant; this case is the derivation, read back through the
   published schema. *)

let test_status_enum_names_every_task_status () =
  let declared =
    match member (schema "masc_tasks").input_schema "properties" with
    | Some (`Assoc props) ->
      (match Option.bind (List.assoc_opt "status" props) (fun spec -> member spec "enum") with
       | Some (`List values) ->
         List.map
           (function
             | `String value -> value
             | other -> failf "status enum holds a non-string: %s" (Yojson.Safe.to_string other))
           values
       | _ -> fail "masc_tasks status carries no enum")
    | _ -> fail "masc_tasks has no properties object"
  in
  check
    (list string)
    "config/tools/masc_tasks.toml status enum vs Masc_domain.valid_task_status_strings"
    Masc_domain.valid_task_status_strings
    declared
;;

let () =
  run
    "task_tool_toml_parity"
    [ ( "structure"
      , [ test_case
            "status enum names every task status"
            `Quick
            test_status_enum_names_every_task_status
        ] )
    ]
;;
