(* Fusion preset <-> JSON for the dashboard settings endpoints. The write path
   decodes a preset from the same shape [preset_to_yojson] emits; TOML is
   written by Fusion_config_writer. *)

val preset_to_yojson : Fusion_policy.preset -> Yojson.Safe.t

val preset_of_yojson : Yojson.Safe.t -> (Fusion_policy.preset, string) result
(** The inverse of {!preset_to_yojson}. Every key is required and no other key
    is accepted: a client that drops a field or misspells one gets an error
    naming it, not a default. Absent optional numbers are [null]. The result
    is not validated; run {!Fusion_policy.Validated_preset.of_preset}. *)
