(** Reads the fragment an object spreads as one field of its record.

    A GraphQL answer has the fragment's fields beside the object's own. This
    adapter gives the whole object to the field named ["..."] as well, so the
    fragment's record is read from there. *)

include Atdgen_runtime.Json_adapter.S
