(** Tool_definition_toml — parse one [config/tools/<name>.toml] declaration
    into the [Masc_domain.tool_schema] that MCP clients and keeper surfaces
    publish.

    Decoding is fail-closed: every key and every enumerated value is matched
    against a closed vocabulary, and anything unknown is an [Error] the
    caller turns into a boot failure. There is no partial acceptance — a key
    the runtime does not consume yet is rejected until the PR that consumes
    it also teaches this loader to decode it.

    The emitted [input_schema] JSON preserves the TOML author's key order
    (minus the [name] / [required] meta keys, which shape the [properties] /
    [required] aggregates instead of becoming JSON keys). A definition
    migrated out of an OCaml literal can therefore be proven byte-identical
    to the literal it replaced by comparing [Yojson.Safe.to_string] output.

    Definitions are read once at boot; there is no hot reload. *)

type help =
  { short_description : string option
  ; when_to_use : string option
  ; key_constraints : string list
  ; details_markdown : string option
  ; doc_refs : string list
  ; prompt_hints : string list
  ; examples : string list
  ; alternatives : string list
  }
(** The [\[help\]] table: the operator-authored usage knowledge
    {!Tool_help_registry} serves through [masc_tool_help] and the
    [masc://tool-help] resources. Every field is optional — an absent field
    falls back to the registry's derivation from the schema — but a [\[help\]]
    table that declares nothing is a load error, because config without a
    payload has no consumer. *)

(** Whether a tool's argument schema rides in every request, or is left out
    until the model asks for it by name.

    Declared per tool, not per source. A tool is not deferrable because of
    where it came from — an attached service, a skill, a built-in descriptor —
    but because this particular tool is rarely enough reached for its schema to
    be worth the bytes it costs on every request of the turn. *)
type loading =
  | Always_loaded
      (** The schema rides in every request. This is the default: a tool that
          says nothing about loading is loaded. *)
  | Deferrable
      (** Only the name and a summary ride, in the listing. The schema arrives
          when the model names the tool, and only on a lane that can widen a
          running turn. *)

val loading_to_string : loading -> string

(** What a tool declares about a result whose text repeats an earlier result
    of the same turn (RFC-0510). The request assembly reads it; nothing here
    changes a result. *)
type same_turn_result =
  | Repeat_sent_whole
      (** Every result rides as it is. This is the default: a tool that says
          nothing keeps its repeats. *)
  | Repeat_sent_as_pointer
      (** A result of 2,048 bytes or more whose text is byte-equal to an
          earlier result of the same turn leaves as a short pointer to that
          turn's first one ({!Keeper_same_turn_result_stub}). For tools that
          only read: the model is told the text is the same as before and is
          not sent it again. *)

val same_turn_result_to_string : same_turn_result -> string

(** One decoded tool definition. [schema] is the canonical schema published
    to MCP clients; [keeper_projection], when the file declares a
    [keeper_projection] table, is the deliberately narrower shape handed to
    keeper models (same tool name, own description and params);
    [agent_core_projection], when the file declares an
    [agent_core_projection] table with the same grammar, is the deliberately
    narrower shape [Agent_core_tool_contract] hands to agent-core models;
    [help], when the file declares a [\[help\]] table, is the authored usage
    knowledge. *)
type loaded =
  { schema : Masc_domain.tool_schema
  ; title : string option
    (** From the file's [title] key; [None] when absent. The human-readable
        name MCP clients show for the tool — [None] leaves the consumer its
        mechanical fallback. *)
  ; identity_fields : string list option
    (** From the file's [identity_fields] top-level string array. [None] when
        the key is absent: the file says nothing about caller identity, and a
        consumer that needs the list (the board registry generator) refuses
        the file rather than reading an empty one. *)
  ; keeper_projection : Masc_domain.tool_schema option
  ; agent_core_projection : Masc_domain.tool_schema option
  ; help : help option
  ; loading : loading
    (** From the file's [defer_loading] key; [Always_loaded] when absent. *)
  ; max_concurrency : int option
    (** From the file's [max_concurrency] key; [None] means no declared limit.
        A present value is a positive TOML integer used as execution metadata,
        never part of the provider input JSON Schema. *)
  ; same_turn_result : same_turn_result
    (** From the file's [same_turn_result_stub] key; [Repeat_sent_whole] when
        absent or [false]. *)
  ; operator_remote_description : string option
    (** From the file's [operator_remote_description] key: the sentence the
        operator-remote subset publishes for this tool, when the file
        declares one. [schema.description] stays the local surface's
        sentence; nothing here swaps them, the consumer picks. *)
  ; shell_command : string list option
    (** From the file's [shell_command] key, stored word-split.  The
        sub-command path this tool answers to inside a keeper's shell line;
        absent means no shell form. *)
  ; path_params : string list
    (** The top-level params declared [role = "path"], in file order: the
        string arguments whose value is a file-system path. The runtime
        reports those values as the paths a call touched
        ([Keeper_runtime_contract.action_radius_json]); a key is never taken
        for a path because of how it is spelled (#49742). Empty when the
        file declares none. *)
  }

val load
  :  name:string
  -> contents:string
  -> (loaded, string) result
(** [load ~name ~contents] parses [contents] as one tool definition.

    [name] is the canonical tool name the caller derives from the file path
    (basename minus [.toml]); the file's own [name] key must equal it, so a
    renamed file cannot silently redefine a different tool.

    Accepted top-level keys: [name], [description] (non-empty),
    [title] (non-empty when present), [identity_fields] (string list, [None] when absent),
    [additional_properties] ([true] only),
    [[params]], [keeper_projection]
    (a table of [description] / [additional_properties] / [[params]]),
    [agent_core_projection] (the same table grammar), [defer_loading]
    (bool), [max_concurrency] (positive integer), [same_turn_result_stub] (bool), [operator_remote_description] (non-empty string), and
    [help] (a table of [short_description] / [when_to_use] /
    [details_markdown] strings and [key_constraints] / [doc_refs] /
    [prompt_hints] / [examples] / [alternatives] string lists, at least one
    of which must be present).
    Accepted param keys: [name], [type] (string | integer | number |
    boolean | object | array), [nullable] (bool, adds [null] to the JSON
    Schema type when true), [required] (bool), [role] ("path", on the
    tool's top-level string params only — a projection or nested param
    declaring one is an error; collected into [path_params] and never
    emitted into the schema), [description], [enum]
    (non-empty list of the param's own type, string or integer params only),
    [default] (string, integer or boolean params, of that type),
    [minimum] / [maximum] (integer params take an integer, number params a
    float), [exclusive_minimum] / [exclusive_maximum] (number params only,
    a float), [min_length] / [max_length] / [pattern] (string params only),
    [min_items] / [max_items] / [unique_items] (array params only),
    [additional_properties] / [min_properties] / [max_properties] /
    [params] (object params only) and [items] (array params only).
    Everything else is an [Error] naming the offending key or value.

    [additional_properties] defaults to closed: a declaration that omits it
    emits [additionalProperties: false], so a call that carries a key the
    declaration does not name is refused. [true] admits undeclared keys on
    that one object and does not carry over to another. [false] is an
    [Error] wherever it appears: an object is closed by declaring [params]
    and leaving the flag out. The default applies
    to the top level (also with no [[params]]), to each of [keeper_projection]
    and [agent_core_projection] (a projection does not inherit the top-level
    value), and to a nested object or an array element that declares
    [params]. A nested object or element with no [params] emits nothing unless
    [additional_properties] says so. At the top level and in a projection the
    value must be [true]; a nested object or array element may instead give a
    table naming the type an undeclared key's value must have.

    A parameter may declare [one_of] instead of [type], as a non-empty array
    of schema tables. Each alternative uses the same typed parameter grammar,
    without [name] or [required], or recursively declares [one_of]. The union
    itself accepts only [description] alongside [one_of]; named parameters
    still accept [name] and [required] metadata. Mixing [type] and [one_of] is
    rejected. The emitted JSON Schema uses [oneOf]. This is distinct from the
    top-level [[one_of]] field-presence alternatives.

    Array [items] support string, integer and object elements. Integer
    elements accept integer [minimum] / [maximum] bounds.

    [params] and an object [items] table take the same parameter grammar,
    at any depth: an object parameter declares its own [[params]], one of
    those can be an array whose [items] are objects with [params] again. A
    child's [required = true] is collected into its parent's [required]
    list, where JSON Schema puts it, rather than emitted onto the child.

    One thing the file cannot control is where a sub-table lands in the
    emitted JSON. TOML admits [[params.params]] and [params.items] only
    after every scalar key of their parent, so [items] cannot be written
    before [description]. Object key order is not part of a JSON object's
    meaning (RFC 8259 §4). *)

val validate_embedded
  :  read:(string -> string option)
  -> files:string list
  -> (unit, string) result
(** [validate_embedded ~read ~files] loads every [tools/*.toml] entry of the
    embedded config tree ([Embedded_config.file_list] / [Embedded_config.read],
    passed in so this module stays asset-source agnostic) and returns the
    first definition that fails to decode. Any file under [tools/] that is
    not a [.toml] definition directly under the directory is an error too;
    the tree has no manifest, the tree is the set. Called once from server
    bootstrap, before readiness, so a bad definition refuses the boot
    instead of publishing a partial tool surface. *)
