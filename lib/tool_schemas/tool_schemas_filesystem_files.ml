(** Name, description and parameters for the four filesystem tools, read from
    the binary-embedded [config/tools] declarations of [Read], [Edit], [Write]
    and [Grep].

    One file declares one tool; [schema_of_name] decodes it through
    [Tool_definition_toml] once at module initialization. A missing file or a
    declaration that does not decode refuses the boot instead of advertising a
    partial filesystem surface.

    The four are closed objects, as every [config/tools] declaration is unless
    it sets [additional_properties = true]. Read's handler reads the declared
    keys only, so an undeclared one would be a silent no-op; the schema refuses
    it. Edit is patch-only: an undeclared 'content' key is refused instead of
    escalating to a whole-file overwrite (masc#31573). Write refuses a key its
    declaration does not name, where the handler would drop it and answer as if
    it had applied. Grep's handler still reads two undeclared keys, op and
    limit; the schema refuses both before the handler runs. *)

let schema_of_name = Tool_definition_embedded.schema

let read_file = schema_of_name "Read"
let edit_file = schema_of_name "Edit"
let write_file = schema_of_name "Write"
let search_files = schema_of_name "Grep"
