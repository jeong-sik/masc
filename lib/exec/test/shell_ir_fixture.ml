let fail msg = raise (Failure msg)

let lit s = Masc_exec.Shell_ir.Lit (s, Masc_exec.Shell_ir.default_meta)

let bin s =
  match Masc_exec.Exec_program.of_string s with
  | Ok bin -> bin
  | Error (`Unknown name) -> fail ("unknown exec program: " ^ name)

(* A command with literal arguments, on this host unless a sandbox is given. *)
let simple ?sandbox ?(redirects = []) executable args =
  let open Masc_exec.Shell_ir in
  { bin = bin executable
  ; args = List.map lit args
  ; env = []
  ; cwd = None
  ; redirects
  ; sandbox = Option.value sandbox ~default:(Masc_exec.Sandbox_target.host ())
  }
