
(** Tool_spec — Unified tool specification with compile-time safety.

    Required fields (name, description, module_tag, input_schema) are mandatory
    labeled arguments. Optional fields use fail-closed defaults.

    {b Usage:}
    {[
      let spec = Tool_spec.create
        ~name:"masc_wiki_search"
        ~description:"Search wiki pages"
        ~module_tag:Mod_wiki
        ~input_schema:(...)
        ~is_read_only:true
        ~is_idempotent:true
        ()
      let () = Tool_spec.register spec
    ]} *)

(** {1 Types} *)

(** How a tool's handler is bound to the dispatch registry. *)
type handler_binding = Tool_dispatch.handler_binding =
  | Registered of Tool_dispatch.handler
  | Tag_dispatch

type t = {
  name : string;
  description : string;
  input_schema : Yojson.Safe.t;
  module_tag : Tool_dispatch.module_tag;
  handler_binding : handler_binding;
  is_read_only : bool;
  mcp_context_required : bool;
  is_idempotent : bool;
  visibility : Tool_catalog.visibility;
  reason : string option;
  allow_direct_call_when_hidden : bool;
  title : string option;
}

(** {1 Builder} *)

val create :
  name:string ->
  description:string ->
  module_tag:Tool_dispatch.module_tag ->
  input_schema:Yojson.Safe.t ->
  handler_binding:handler_binding ->
  ?is_read_only:bool ->
  ?mcp_context_required:bool ->
  ?is_idempotent:bool ->
  ?visibility:Tool_catalog.visibility ->
  ?reason:string ->
  ?allow_direct_call_when_hidden:bool ->
  ?title:string ->
  unit -> t
(** Build a tool spec. The first five arguments are required (compile error
    if omitted). All optional arguments default to fail-closed values:
    booleans to [false], options to [None], visibility to [Default]. *)

val of_catalog :
  name:string ->
  description:string ->
  module_tag:Tool_dispatch.module_tag ->
  input_schema:Yojson.Safe.t ->
  handler_binding:handler_binding ->
  t
(** A spec whose read-only, idempotent and MCP-context flags are those of the
    tool's {!Tool_catalog} row.

    @raise Invalid_argument if the row leaves one of them out. *)

(** {1 Registration} *)

val register : t -> unit
(** Atomically publish the route and its runtime metadata while retaining
    the catalog-owned permission.

    @raise Invalid_argument if [name] is empty. *)

val register_all : t list -> unit
(** Bulk-register multiple specs. *)

(** {1 Conversion} *)

val to_tool_schema : t -> Masc_domain.tool_schema
(** Convert to [Masc_domain.tool_schema] for interop with existing schema-based APIs. *)
