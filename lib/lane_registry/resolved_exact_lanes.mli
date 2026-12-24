(** The Exact lanes that can start work now, and what each calls. *)

val runtime_ids : unit -> ((string * string list) list, string) result
(** Every Exact lane runtime.toml declares and does not switch off, built-in
    and Lane Add-on, in declaration order, with the runtime ids it walks: the
    slots publication admitted, in the one declared order. A lane every slot
    of which was dropped is listed with none. [Error] says why the registry
    cannot be read. The run registries are not read (RFC quotas D12). *)
