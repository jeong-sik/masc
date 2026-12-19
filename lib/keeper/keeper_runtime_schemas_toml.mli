(** The keeper runtime tool declarations that moved to [config/tools/*.toml].

    Decoded once at module initialization. A missing file or a declaration that
    does not decode refuses the boot rather than advertising a partial runtime
    surface. The three tools still in OCaml are explained in
    the implementation. *)

val fusion : Masc_domain.tool_schema
val fusion_decision : Masc_domain.tool_schema
val fusion_status : Masc_domain.tool_schema
val peer_artifact : Masc_domain.tool_schema
val artifact_read : Masc_domain.tool_schema
val artifact_draft : Masc_domain.tool_schema
val artifact_publish : Masc_domain.tool_schema
val skill_validate : Masc_domain.tool_schema
val identity_link : Masc_domain.tool_schema
val identity_resource : Masc_domain.tool_schema
val skill_publish : Masc_domain.tool_schema
val skill_update : Masc_domain.tool_schema
val keeper_analyze_image : Masc_domain.tool_schema
val keeper_image_read : Masc_domain.tool_schema
val keeper_generate_image : Masc_domain.tool_schema
val keeper_music_render : Masc_domain.tool_schema

(* Provider Files tools. *)
val file_upload : Masc_domain.tool_schema
val file_delete : Masc_domain.tool_schema
val file_list : Masc_domain.tool_schema

val schemas : Masc_domain.tool_schema list
(** Canonical Keeper runtime declarations, in model-facing catalog order. *)
