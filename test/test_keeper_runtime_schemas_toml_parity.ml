(** The publication order of [Keeper_runtime_schemas_toml.schemas], and the
    keeper_artifact_read bounds and keeper_analyze_image enum against their owners.

    Two of the four build values from an owner module rather than literals:
    keeper_artifact_read takes its max_bytes bounds and default from
    [Keeper_artifact_read], and analyze_image takes its media-type enum from
    [Keeper_vision_tool]. A TOML literal would cut that derivation, so they
    stay in OCaml until each has a test pinning the file against its owner, the
    way [test_operator_surface_toml_parity] pins the masc_config category enum.

    One value moved rather than being pinned: masc_fusion_status declared an
    empty ["required"], which says nothing an absent one does not -- both
    readers fold them together. Every tool that emitted one was cleaned in the
    same campaign, and this pin carries the cleaned value.

    The descriptions and schemas this suite also pinned were literals read off
    the same published values before the declarations moved into
    [config/tools/*.toml] -- one producer against a snapshot of itself. Those
    cases are gone; what stays reads the published value. *)

open Alcotest


(* name, description, input_schema (keys sorted), in the order
   Keeper_runtime_schemas_toml.schemas publishes. The three provider Files
   tools are #33639; keeper_analyze_image carries the
   runtime_id parameter #34561 added. *)
let expected =
  [ "keeper_artifact_transfer"
  ; "keeper_artifact_read"
  ; "keeper_artifact_draft"
  ; "keeper_artifact_publish"
  ; "keeper_skill_validate"
  ; "keeper_identity_link"
  ; "keeper_identity_resource"
  ; "keeper_skill_publish"
  ; "keeper_skill_update"
  ; "masc_fusion"
  ; "masc_fusion_decision"
  ; "masc_fusion_status"
  ; "masc_file_upload"
  ; "masc_file_delete"
  ; "masc_file_list"
  ; "keeper_analyze_image"
  ; "keeper_image_read"
  ; "keeper_generate_image"
  ; "keeper_music_render"
  ]
;;

let published = Masc.Keeper_runtime_schemas_toml.schemas

let find name =
  match
    List.find_opt (fun (s : Masc_domain.tool_schema) -> String.equal s.name name) published
  with
  | Some schema -> schema
  | None -> failwith (name ^ " is absent from Keeper_runtime_schemas_toml.schemas")
;;

(* The order is what a model reads the tool list in, so a reordering is a
   change to the surface even when every schema still matches. *)
let test_the_published_order_is_unchanged () =
  check
    (list string)
    "Keeper_runtime_schemas_toml.schemas in order"
    expected
    (List.map (fun (s : Masc_domain.tool_schema) -> s.name) published)
;;


(* The pin the migration to TOML was supposed to arrive with. Two of these
   schemas declare numbers an OCaml module owns, and moving them into a file
   cut the derivation without leaving anything to notice a divergence. It
   diverged: #32748 lowered keeper_artifact_read's bound to 16,384 and the
   file kept advertising 65,536, so the schema told a model it could ask for
   four times what the handler accepts. These compare the published
   declaration against the owner rather than against a second literal. *)
let declared schema_name ~field ~key =
  match (find schema_name).input_schema with
  | `Assoc top ->
    (match List.assoc_opt "properties" top with
     | Some (`Assoc properties) ->
       (match List.assoc_opt field properties with
        | Some (`Assoc declaration) -> List.assoc_opt key declaration
        | _ -> None)
     | _ -> None)
  | _ -> None
;;

let declared_int schema_name ~field ~key =
  match declared schema_name ~field ~key with
  | Some (`Int value) -> Some value
  | _ -> None
;;

let test_artifact_read_bounds_match_their_owner () =
  check
    (option int)
    "keeper_artifact_read declares Keeper_artifact_read.maximum_max_bytes"
    (Some Masc.Keeper_artifact_read.maximum_max_bytes)
    (declared_int "keeper_artifact_read" ~field:"max_bytes" ~key:"maximum");
  check
    (option int)
    "keeper_artifact_read declares Keeper_artifact_read.default_max_bytes"
    (Some Masc.Keeper_artifact_read.default_max_bytes)
    (declared_int "keeper_artifact_read" ~field:"max_bytes" ~key:"default")
;;

(* The search bounds have the same shape of problem as the page bounds: the
   handler refuses what the schema should have told the model. *)
let test_artifact_search_bounds_match_their_owner () =
  let module Search = Masc.Keeper_artifact_search in
  List.iter
    (fun (label, expected, field, key) ->
       check
         (option int)
         (Printf.sprintf "keeper_artifact_read %s" label)
         (Some expected)
         (declared_int "keeper_artifact_read" ~field ~key))
    [ "max_matches minimum", Search.minimum_max_matches, "max_matches", "minimum"
    ; "max_matches maximum", Search.maximum_max_matches, "max_matches", "maximum"
    ; "max_matches default", Search.default_max_matches, "max_matches", "default"
    ; "contains maxLength", Search.maximum_needle_bytes, "contains", "maxLength"
    ; ( "filter maxLength"
      , Masc.Keeper_artifact_filter.maximum_filter_bytes
      , "filter"
      , "maxLength" )
    ]
;;

let test_analyze_image_enum_matches_its_owner () =
  let declared_types =
    match declared "keeper_analyze_image" ~field:"media_type" ~key:"enum" with
    | Some (`List items) ->
      List.filter_map (function `String value -> Some value | _ -> None) items
    | _ -> []
  in
  check
    (list string)
    "keeper_analyze_image declares Keeper_vision_tool.supported_image_media_types"
    Masc.Keeper_vision_tool.supported_image_media_types
    declared_types
;;

(* keeper_music_render's outputs enum is the names its handler reads. *)
let test_music_render_outputs_match_their_owner () =
  let declared_outputs =
    match declared "keeper_music_render" ~field:"outputs" ~key:"items" with
    | Some (`Assoc items) ->
      (match List.assoc_opt "enum" items with
       | Some (`List names) ->
         List.filter_map (function `String name -> Some name | _ -> None) names
       | _ -> [])
    | _ -> []
  in
  check
    (list string)
    "keeper_music_render declares Keeper_music_render.all_outputs"
    (List.map Masc.Keeper_music_render.output_name Masc.Keeper_music_render.all_outputs)
    declared_outputs
;;

let () =
  run
    "keeper_runtime_schemas_toml_parity"
    [ ( "order"
      , [ test_case "published order" `Quick test_the_published_order_is_unchanged
        ] )
    ; ( "owner_derivation"
      , [ test_case
            "keeper_artifact_read bounds match their owner"
            `Quick
            test_artifact_read_bounds_match_their_owner
        ; test_case
            "keeper_artifact_read search bounds match their owner"
            `Quick
            test_artifact_search_bounds_match_their_owner
        ; test_case
            "keeper_analyze_image enum matches its owner"
            `Quick
            test_analyze_image_enum_matches_its_owner
        ; test_case
            "keeper_music_render outputs match their owner"
            `Quick
            test_music_render_outputs_match_their_owner
        ] )
    ]
;;
