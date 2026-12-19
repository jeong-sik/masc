(** The keeper runtime tools whose declarations moved to
    [config/tools/*.toml], read from the binary-embedded config tree.

    Each value is decoded once at module initialization. A missing file or a
    declaration that does not decode refuses the boot rather than advertising a
    partial runtime surface, so a reader of these values never has to ask
    whether a schema loaded.

    All of them now load from TOML, including the two whose numbers an OCaml
    module owns: keeper_artifact_read's max_bytes bounds belong to
    [Keeper_artifact_read] and keeper_analyze_image's media-type enum to
    [Keeper_vision_tool]. Moving them cut those derivations, and the pin that
    was supposed to arrive with the move did not. keeper_artifact_read then
    drifted: #32748 lowered the bound in OCaml and the file kept advertising
    65536, so a model reading the schema could ask for four times what the
    handler accepts. [test_keeper_runtime_schemas_toml_parity] now pins both
    files against their owner modules, which is what makes the literals safe.

    [test_keeper_runtime_schemas_toml_parity] also pins the order [schemas]
    publishes them in. *)

let schema_of_name = Tool_definition_embedded.schema

let fusion = schema_of_name "masc_fusion"
let fusion_decision = schema_of_name "masc_fusion_decision"
let fusion_status = schema_of_name "masc_fusion_status"
let peer_artifact = schema_of_name "keeper_artifact_transfer"
let artifact_read = schema_of_name "keeper_artifact_read"
let artifact_draft = schema_of_name "keeper_artifact_draft"
let artifact_publish = schema_of_name "keeper_artifact_publish"
let skill_validate = schema_of_name "keeper_skill_validate"
let identity_link = schema_of_name "keeper_identity_link"
let identity_resource = schema_of_name "keeper_identity_resource"
let skill_publish = schema_of_name "keeper_skill_publish"
let skill_update = schema_of_name "keeper_skill_update"
let keeper_analyze_image = schema_of_name "keeper_analyze_image"
let keeper_image_read = schema_of_name "keeper_image_read"
let keeper_generate_image = schema_of_name "keeper_generate_image"
let keeper_music_render = schema_of_name "keeper_music_render"
(* Provider Files tools. *)
let file_upload = schema_of_name "masc_file_upload"
let file_delete = schema_of_name "masc_file_delete"
let file_list = schema_of_name "masc_file_list"

(* The order a model reads these in; [Config.raw_all_tool_schemas] splices
   this list into the catalog. *)
let schemas =
  [ peer_artifact
  ; artifact_read
  ; artifact_draft
  ; artifact_publish
  ; skill_validate
  ; identity_link
  ; identity_resource
  ; skill_publish
  ; skill_update
  ; fusion
  ; fusion_decision
  ; fusion_status
  ; file_upload
  ; file_delete
  ; file_list
  ; keeper_analyze_image
  ; keeper_image_read
  ; keeper_generate_image
  ; keeper_music_render
  ]

