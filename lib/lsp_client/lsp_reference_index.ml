(** See [lsp_reference_index.mli]. *)

type presence =
  | Present
  | Missing of
      { build_command : string
      ; searched : string
      }
