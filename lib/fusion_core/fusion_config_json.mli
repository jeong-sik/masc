val preset_of_yojson : Yojson.Safe.t -> (Fusion_policy.preset, string) result
(** Decode a preset for {!Fusion_config_writer}. Every key is required.
    Unknown fields are rejected and absent optional numbers use [null].
    Validate the result with {!Fusion_policy.Validated_preset.of_preset}. *)
